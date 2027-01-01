import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gm;
import 'package:latlong2/latlong.dart' hide Path;
import '../services/backend.dart';
import '../services/live_merge.dart';
import '../services/nearby_donors.dart';
import '../theme/app_colors.dart';
import '../theme/app_text_styles.dart';
import '../theme/app_theme.dart';
import '../widgets/blood_group_droplet.dart';
import '../widgets/filter_chip_row.dart';
import '../widgets/map_markers.dart';
import '../widgets/map_tiles.dart';
import '../widgets/no_place_found.dart';
import '../widgets/pressable.dart';
import '../widgets/rb_ui.dart';
import '../widgets/settings_snack_bar.dart';
import '../widgets/state_card.dart';
import 'create_request_screen.dart';
import 'donor_details_screen.dart';
import '../widgets/rb_icon.dart';

/// [ready]: the map shows, whether or not the phone may tell where it is.
enum _MapState { checking, prompt, ready }

/// A donor id and its public listing from Firestore.
typedef _Doc = ({String id, Map<String, dynamic> data});

/// Find tab root — a real tiled map with every marker projected from the
/// donor's own real `lat`/`lng` in `donors_public` (Phase 3, per the final
/// artifact's "Find — tab root · real map" section: "no marker has a
/// hard-coded position, and no donor location is fabricated").
///
/// MAP: flutter_map with the provider configured in services/geo_config.dart
/// (shared with the location picker via widgets/map_tiles.dart). Donor pins
/// use the ~1 km-rounded public coordinates by design; the searching user's
/// own dot is their real GPS fix, or the area they registered with while the
/// phone's location is off. Donors are loaded with NearbyDonors (a
/// bounded geohash query), never a whole-collection scan.
class FindDonorsScreen extends StatefulWidget {
  /// False when embedded as the Find tab root — there is no route to pop
  /// back to, so the leading back affordance is omitted rather than left
  /// wired to a `Navigator.pop` that would close the tab shell itself.
  final bool showBackButton;

  const FindDonorsScreen({super.key, this.showBackButton = true});

  @override
  State<FindDonorsScreen> createState() => _FindDonorsScreenState();
}

class _FindDonorsScreenState extends State<FindDonorsScreen> {
  final TextEditingController _searchController = TextEditingController();
  final MapController _mapController = MapController();
  gm.GoogleMapController? _gmap;
  final DraggableScrollableController _sheetController = DraggableScrollableController();
  static const _sheetSnaps = [0.16, 0.42, 0.85];

  /// The middle of the search: this phone, the registered area or a searched place.
  ({double lat, double lng})? _centre;

  /// The phone has told us where it is.
  bool _located = false;
  _MapState _mapState = _MapState.checking;
  double _sheetExtent = _sheetSnaps[1];
  bool _recentering = false;

  List<Map<String, dynamic>> _suggestions = [];
  String? _searchedLabel;
  bool _searching = false;
  bool _nothingFound = false;
  Timer? _debounce;

  String _bloodGroupFilter = 'All';
  String? _highlightedDonorId;
  int _retryToken = 0;

  /// Bounded donor query around the current search centre (see
  /// NearbyDonors). Rebuilt only when the centre moves to another ~5 km
  /// cell or the user retries — not on every setState, which used to
  /// re-subscribe a whole-collection listener on each rebuild.
  NearbyDonors? _nearby;
  String? _nearbyKey;

  Stream<List<_Doc>> get _donorStream {
    final p = _centre;
    if (p == null) return Stream.value(const []);
    final key = '${NearbyDonors.cellOf(p.lat, p.lng)}#$_retryToken';
    if (key != _nearbyKey) {
      _nearby?.dispose();
      _nearby = NearbyDonors(p.lat, p.lng);
      _nearbyKey = key;
    }
    return _nearby!.stream.map((docs) => [for (final d in docs) (id: d.id, data: d.data())]);
  }

  static const _bloodGroups = ['All', 'A+', 'A-', 'B+', 'B-', 'O+', 'O-', 'AB+', 'AB-'];

  /// Donors whose ID the team checked come first, then nearest first.
  static int _idCheckedThenNearest(Map<String, dynamic> a, Map<String, dynamic> b) {
    final va = a['isVerified'] as bool;
    final vb = b['isVerified'] as bool;
    if (va != vb) return va ? -1 : 1;
    final da = a['distanceKm'] as double?;
    final db = b['distanceKm'] as double?;
    if (da == null && db == null) return 0;
    if (da == null) return 1;
    if (db == null) return -1;
    return da.compareTo(db);
  }

  @override
  void initState() {
    super.initState();
    _checkPermission();
    _sheetController.addListener(_onSheetMoved);
  }

  /// The map only hears where the sheet comes to rest: drawing it again on
  /// every frame of a drag made the drag stutter.
  void _onSheetMoved() {
    final size = _sheetController.size;
    if (size != _sheetExtent && _sheetSnaps.any((s) => (s - size).abs() < 0.001)) setState(() => _sheetExtent = size);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    _sheetController.dispose();
    _nearby?.dispose();
    super.dispose();
  }

  Future<void> _checkPermission() async {
    final permission = await Geolocator.checkPermission();
    if (!mounted) return;
    // Refused for good: the phone won't ask again, so neither does this screen.
    if (permission == LocationPermission.denied) return setState(() => _mapState = _MapState.prompt);
    _open(gps: permission != LocationPermission.deniedForever);
  }

  /// Shows the map. Without the phone's location it opens on the area this
  /// person registered with, and searching by place works as always.
  Future<void> _open({required bool gps}) async {
    setState(() => _mapState = _MapState.ready);
    final here = gps ? await Backend.instance.preciseLocation() : null;
    final centre = here == null ? await Backend.instance.homePoint() : (lat: here.latitude, lng: here.longitude);
    if (!mounted || _searchedLabel != null) return; // they chose a place meanwhile
    final first = _centre == null;
    setState(() {
      _centre = centre;
      _located = here != null;
    });
    if (!first) _moveMap(centre.lat, centre.lng, null);
    _notLocated = here == null && gps;
    _sayWhenSeen();
  }

  /// This tab is made when the app starts: what it has to say waits until they
  /// look at it, else it stands on the Request tab.
  bool _notLocated = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sayWhenSeen();
  }

  void _sayWhenSeen() {
    final seen = Visibility.of(context);
    if (!seen || !_notLocated) return;
    _notLocated = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _sayNotLocated();
    });
  }

  /// Distances are read from the middle of the map, so say when that isn't them.
  Future<void> _sayNotLocated() async {
    const text = 'Couldn’t get your location, so this shows the area you registered with. You can also search for a place.';
    // Android says "denied" here also after a refusal for good.
    final refused = const [LocationPermission.denied, LocationPermission.deniedForever].contains(await Geolocator.checkPermission());
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(refused ? openSettingsSnackBar(text) : const SnackBar(duration: Duration(seconds: 5), content: Text(text)));
  }

  /// Google Maps-style recenter: re-fetches a fresh GPS fix (not the last
  /// cached one, which may be a search result the donor picked) and pans
  /// the map back to it.
  Future<void> _recenter() async {
    if (_recentering) return;
    setState(() => _recentering = true);
    try {
      final p = await Backend.instance.preciseLocation();
      if (!mounted) return;
      if (p == null) return await _sayNotLocated();
      setState(() {
        _centre = (lat: p.latitude, lng: p.longitude);
        _located = true;
        _searchController.clear();
        _searchedLabel = null;
      });
      _moveMap(p.latitude, p.longitude, 15);
    } finally {
      if (mounted) setState(() => _recentering = false);
    }
  }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    setState(() => _nothingFound = false);
    if (value.trim().length < 3) {
      setState(() {
        _suggestions = [];
        _searching = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 400), () async {
      setState(() => _searching = true);
      final results = await Backend.instance.searchAddress(value, near: _centre);
      if (!mounted || value != _searchController.text) return; // they typed on, or chose a place
      setState(() {
        _suggestions = results;
        _nothingFound = results.isEmpty;
        _searching = false;
      });
    });
  }

  void _pickLocation(Map<String, dynamic> suggestion) {
    _debounce?.cancel();
    FocusScope.of(context).unfocus(); // the keyboard would hide the donors
    final lat = suggestion['lat'] as double;
    final lng = suggestion['lng'] as double;
    final first = _centre == null; // no map yet: it opens there
    setState(() {
      _searchController.text = suggestion['label'] as String;
      _searchedLabel = suggestion['label'] as String;
      _centre = (lat: lat, lng: lng);
      _suggestions = [];
      _searching = false;
    });
    if (!first) _moveMap(lat, lng, null);
  }

  /// Moves whichever map engine is on screen; a null [zoom] keeps the
  /// current zoom level.
  void _moveMap(double lat, double lng, double? zoom) {
    if (useGoogleMaps) {
      final target = gm.LatLng(lat, lng);
      _gmap?.animateCamera(zoom == null ? gm.CameraUpdate.newLatLng(target) : gm.CameraUpdate.newLatLngZoom(target, zoom));
    } else {
      _mapController.move(LatLng(lat, lng), zoom ?? _mapController.camera.zoom);
    }
  }

  /// Native Google map with painted donor pins (DonorMarkerIcons); a pin
  /// with no icon ready yet shows Google's default red marker for a frame.
  Widget _googleMap(List<Map<String, dynamic>> mappable) {
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final markers = <gm.Marker>{};
    for (var i = 0; i < mappable.length; i++) {
      final d = mappable[i];
      final group = d['bloodGroup'] as String;
      final primary = i == 0;
      final highlighted = _highlightedDonorId == d['id'];
      final icon = DonorMarkerIcons.peek(group, primary: primary, highlighted: highlighted);
      if (icon == null) {
        DonorMarkerIcons.warm(group, primary: primary, highlighted: highlighted, pixelRatio: ratio).then((_) {
          if (mounted) setState(() {});
        });
      }
      markers.add(gm.Marker(
        markerId: gm.MarkerId(d['id'] as String),
        position: gm.LatLng(d['lat'] as double, d['lng'] as double),
        icon: icon ?? gm.BitmapDescriptor.defaultMarkerWithHue(gm.BitmapDescriptor.hueRed),
        anchor: const Offset(0.5, 1),
        zIndexInt: highlighted ? 2 : (primary ? 1 : 0),
        onTap: () => setState(() => _highlightedDonorId = d['id'] as String),
      ));
    }
    return gm.GoogleMap(
      initialCameraPosition: gm.CameraPosition(target: gm.LatLng(_centre!.lat, _centre!.lng), zoom: 13),
      onMapCreated: (c) {
        _gmap = c;
        _moveMap(_centre!.lat, _centre!.lng, null); // it may have changed meanwhile
      },
      myLocationEnabled: _located,
      myLocationButtonEnabled: false,
      zoomControlsEnabled: false,
      mapToolbarEnabled: false,
      compassEnabled: false,
      rotateGesturesEnabled: false,
      tiltGesturesEnabled: false,
      // Keep Google's logo clear of the donor sheet.
      padding: EdgeInsets.only(bottom: MediaQuery.sizeOf(context).height * _sheetExtent),
      markers: markers,
    );
  }

  void _clearSearch() {
    setState(() {
      _searchController.clear();
      _searchedLabel = null;
      _suggestions = [];
      _nothingFound = false;
    });
    _open(gps: _located);
  }

  /// Opens the request form: units, urgency and place are the asker's to say.
  void _ask(String? bloodGroup) => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => CreateRequestScreen(like: {
            'blood_group': bloodGroup,
            if (_searchedLabel != null) ...{'location_label': _searchedLabel, 'lat': _centre?.lat, 'lng': _centre?.lng},
          }),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.mapBase,
      body: Stack(
        children: [
          if (_mapState == _MapState.ready && _centre != null)
            // No key: a new one would throw the map away, and with it the place
            // they moved it to. _moveMap takes it to another centre.
            StreamBuilder<List<_Doc>>(
              stream: _donorStream,
              builder: (context, snapshot) {
                final myUid = Backend.instance.currentUser?.uid;
                final donors = (snapshot.data ?? const [])
                    .where((d) => d.id != myUid)
                    .map((d) => orNull(() => _donorCardData(d)))
                    .nonNulls
                    .where((d) => _bloodGroupFilter == 'All' || d['bloodGroup'] == _bloodGroupFilter)
                    .toList()
                  ..sort(_idCheckedThenNearest);
                final mappable = donors.where((d) => d['lat'] != null && d['lng'] != null).toList();

                if (useGoogleMaps) return _googleMap(mappable);
                return FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(
                    initialCenter: LatLng(_centre!.lat, _centre!.lng),
                    initialZoom: 13,
                    interactionOptions: const InteractionOptions(flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
                  ),
                  children: [
                    ...appMapBase(),
                    // Above the resting sheet: the map's licence wants it seen.
                    FractionallySizedBox(alignment: Alignment.topCenter, heightFactor: 1 - _sheetExtent, child: appMapAttribution()),
                    MarkerLayer(
                      markers: [
                        Marker(
                          point: LatLng(_centre!.lat, _centre!.lng),
                          width: 26,
                          height: 26,
                          child: Container(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: AppColors.primary,
                              border: Border.all(color: Colors.white, width: 3),
                              boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.2), blurRadius: 6, offset: const Offset(0, 2))],
                            ),
                          ),
                        ),
                        for (var i = 0; i < mappable.length; i++)
                          Marker(
                            point: LatLng(mappable[i]['lat'] as double, mappable[i]['lng'] as double),
                            width: i == 0 ? 56 : 44,
                            height: i == 0 ? 70 : 58,
                            // The marker's pointer tail — not its disc — is
                            // the true location; anchor the bottom of the
                            // widget (the tail's tip) to the coordinate, not
                            // the top, or every pin reads as offset south of
                            // the donor's real position.
                            alignment: Alignment.bottomCenter,
                            child: _buildMapPin(mappable[i], primary: i == 0),
                          ),
                      ],
                    ),
                  ],
                );
              },
            ),

          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Flexible(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (widget.showBackButton) ...[
                          _backButton(),
                          const SizedBox(width: 8),
                        ],
                        Expanded(child: _searchBar()),
                      ],
                    ),
                  ),
                  FilterChipRow(
                    activeBg: AppColors.textPrimaryWarm,
                    chips: [
                      for (final group in _bloodGroups)
                        FilterChipItem(label: group, active: _bloodGroupFilter == group, onTap: () => setState(() => _bloodGroupFilter = group)),
                    ],
                  ),
                ],
              ),
            ),
          ),

          if (_mapState == _MapState.checking) const _MapLoadingOverlay(message: 'Checking location access…'),
          if (_mapState == _MapState.prompt)
            _MapOverlay(
              secondaryLabel: 'Search by place instead',
              onSecondary: () => _open(gps: false),
              child: StateCard.permission(
                title: 'Allow location access',
                message: 'We use your location to find compatible donors and requests nearby.',
                actionLabel: 'Allow',
                onAction: () => _open(gps: true), // the phone asks
              ),
            ),
          if (_mapState == _MapState.ready && _centre == null) const _MapLoadingOverlay(message: 'Finding donors near you…'),

          if (_mapState == _MapState.ready && _centre != null) ...[
            // Just above the sheet, whatever the height left by the keyboard.
            ListenableBuilder(
              listenable: _sheetController,
              builder: (context, button) => Offstage(
                // With the list pulled up there is no map left, and the button lay on the search box.
                offstage: _suggestions.isNotEmpty || (_sheetController.isAttached ? _sheetController.size : _sheetExtent) > .7,
                child: FractionallySizedBox(
                  alignment: Alignment.topCenter,
                  heightFactor: 1 - (_sheetController.isAttached ? _sheetController.size : _sheetExtent),
                  child: button,
                ),
              ),
              child: Align(
                alignment: Alignment.bottomRight,
                child: Padding(padding: const EdgeInsets.all(16), child: _myLocationButton()),
              ),
            ),
            Offstage(offstage: _suggestions.isNotEmpty, child: _donorSheet()),
          ],
        ],
      ),
    );
  }

  /// The floating recenter control every map app trains users to expect
  /// (Google Maps' bottom-right "my location" button) — tracks the sheet's
  /// drag extent so it never sits underneath it.
  Widget _myLocationButton() {
    return Pressable(
      semanticLabel: 'Go to my location',
      onTap: _recenter,
      child: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: Colors.white,
          shape: BoxShape.circle,
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.18), blurRadius: 10, offset: const Offset(0, 3))],
        ),
        alignment: Alignment.center,
        child: _recentering
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.primary))
            : const RbIcon(RbGlyph.locate, size: 20, color: AppColors.primary),
      ),
    );
  }

  /// The final artifact's "draggable sheet" — a real [DraggableScrollableSheet]
  /// rather than a fixed-height panel, so it behaves the way the design note
  /// ("the sheet actually drags") describes.
  Widget _donorSheet() {
    return DraggableScrollableSheet(
      controller: _sheetController,
      initialChildSize: _sheetSnaps[1],
      minChildSize: _sheetSnaps.first,
      maxChildSize: _sheetSnaps.last,
      snap: true,
      snapSizes: _sheetSnaps,
      builder: (context, scrollController) {
        return Container(
          decoration: BoxDecoration(
            color: AppColors.warmGround,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
            boxShadow: const [BoxShadow(color: AppColors.shadowDark, blurRadius: 24, offset: Offset(0, -4))],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  margin: const EdgeInsets.symmetric(vertical: 9),
                  decoration: BoxDecoration(color: AppColors.warmBorder, borderRadius: BorderRadius.circular(2)),
                ),
              ),
              Expanded(
                child: StreamBuilder<List<_Doc>>(
                  key: ValueKey('list$_nearbyKey'),
                  stream: _donorStream,
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return ListView(
                        controller: scrollController,
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                        children: [
                          RbStatePanel.error(
                            title: "Couldn't load donors",
                            message: 'Check your connection and try again.',
                            onRetry: () => setState(() => _retryToken++),
                          ),
                        ],
                      );
                    }
                    if (!snapshot.hasData) {
                      return ListView(
                        controller: scrollController,
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                        children: [_sheetHeader(null), for (var i = 0; i < 3; i++) const _DonorSkeleton()],
                      );
                    }
                    final myUid = Backend.instance.currentUser?.uid;
                    final donors = snapshot.data!
                        .where((d) => d.id != myUid)
                        .map((d) => orNull(() => _donorCardData(d)))
                    .nonNulls
                        .where((d) => _bloodGroupFilter == 'All' || d['bloodGroup'] == _bloodGroupFilter)
                        .toList()
                      ..sort(_idCheckedThenNearest);

                    return ListView(
                      controller: scrollController,
                      padding: EdgeInsets.fromLTRB(20, 4, 20, 16 + MediaQuery.of(context).padding.bottom),
                      children: [
                        _sheetHeader(donors.length),
                        if (donors.isEmpty)
                          RbStatePanel(
                            icon: RbGlyph.community,
                            title: _bloodGroupFilter == 'All' ? 'No available donors here yet' : 'No $_bloodGroupFilter donors nearby',
                            message: 'Only donors near this place who have switched on availability appear. A blood request also reaches donors farther away.',
                            actionLabel: 'Request blood',
                            actionIcon: RbGlyph.droplet,
                            onAction: () => _ask(_bloodGroupFilter == 'All' ? null : _bloodGroupFilter),
                          )
                        else
                          for (final donor in donors) ...[
                            _buildDonorCard(donor),
                            const SizedBox(height: 10),
                          ],
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Title row of the sheet: what's listed, how many, and in what order.
  Widget _sheetHeader(int? count) {
    final where = _searchedLabel != null ? 'near ${Backend.shortPlace(_searchedLabel)}' : (_located ? 'near you' : 'in your area');
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_bloodGroupFilter == 'All' ? 'Donors $where' : '$_bloodGroupFilter donors $where',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTextStyles.display(fontSize: 20, color: AppColors.ink)),
                const SizedBox(height: 2),
                const Text('Available now · ID checked first, then nearest', style: TextStyle(fontSize: 12.5, color: AppColors.ink2)),
              ],
            ),
          ),
          if (count != null && count > 0) ...[
            const SizedBox(width: 10),
            RbChip('$count', icon: RbGlyph.community, tone: RbTone.success),
          ],
        ],
      ),
    );
  }

  Widget _backButton() {
    return Pressable(
      semanticLabel: 'Back',
      onTap: () => Navigator.pop(context),
      child: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: Colors.white,
          shape: BoxShape.circle,
          border: Border.all(color: AppColors.cardBorderWarm),
          boxShadow: [BoxShadow(color: AppColors.shadowCard, blurRadius: 10, offset: const Offset(0, 3))],
        ),
        child: const RbIcon(RbGlyph.back, size: 18, color: AppColors.textPrimaryWarm),
      ),
    );
  }

  Widget _searchBar() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(AppTheme.controlRadius),
        border: Border.all(color: AppColors.cardBorderWarm),
        boxShadow: [BoxShadow(color: AppColors.shadowCard, blurRadius: 12, offset: const Offset(0, 4))],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _searchController,
            onChanged: _onSearchChanged,
            style: const TextStyle(fontSize: 14),
            decoration: InputDecoration(
              hintText: 'Search location',
              prefixIcon: const RbIcon(RbGlyph.search, size: 19, color: AppColors.textSecondary),
              suffixIcon: _searching
                  ? const Padding(padding: EdgeInsets.all(14), child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)))
                  : (_searchedLabel != null
                      ? IconButton(
                    tooltip: 'Close',icon: const RbIcon(RbGlyph.close, size: 18, color: AppColors.textSecondary), onPressed: _clearSearch)
                      : null),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              filled: false,
              isCollapsed: true,
              contentPadding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
            ),
          ),
          if (_nothingFound) const Align(alignment: Alignment.centerLeft, child: NoPlaceFound()),
          if (_suggestions.isNotEmpty) ...[
            const Divider(height: 1),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                children: [
                  for (final suggestion in _suggestions)
                    ListTile(
                      dense: true,
                      leading: const RbIcon(RbGlyph.pin, size: 16, color: AppColors.textSecondary),
                      title: Text(suggestion['label'] as String, style: const TextStyle(fontSize: 12.5), maxLines: 2, overflow: TextOverflow.ellipsis),
                      onTap: () => _pickLocation(suggestion),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Avatar-disc marker per the final artifact ("Markers are the identity
  /// disc"): the donor's initials disc carries a group droplet badge and a
  /// small pointer tail. The nearest donor renders solid/larger; the rest
  /// sit tinted and smaller — the same emphasis falloff as the ring field.
  Widget _buildMapPin(Map<String, dynamic> donor, {required bool primary}) {
    final isHighlighted = _highlightedDonorId == donor['id'];
    final size = primary ? 56.0 : 44.0;
    final isAvailable = donor['isAvailable'] as bool;

    return GestureDetector(
      onTap: () => setState(() => _highlightedDonorId = donor['id'] as String),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: primary ? AppColors.primary : AppColors.primaryLightTint,
                  border: Border.all(color: Colors.white, width: isHighlighted ? 3 : 2.5),
                  boxShadow: [BoxShadow(color: AppColors.shadowHero, blurRadius: 10, offset: const Offset(0, 4))],
                ),
                alignment: Alignment.center,
                child: Text(
                  donor['initials'] as String,
                  style: TextStyle(color: primary ? AppColors.whiteTextOnPrimary : AppColors.primary, fontSize: primary ? 15 : 12, fontWeight: FontWeight.w600),
                ),
              ),
              Positioned(
                right: -6,
                top: -6,
                child: BloodGroupDroplet(label: donor['bloodGroup'] as String, size: primary ? 24 : 20, filled: true, color: AppColors.primary, textColor: AppColors.onEmber, fontSize: 8),
              ),
              if (!primary)
                Positioned(
                  right: -1,
                  bottom: -1,
                  child: Container(
                    width: 11,
                    height: 11,
                    decoration: BoxDecoration(
                      color: isAvailable ? AppColors.warmGreenText : AppColors.textMuted,
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 2),
                    ),
                  ),
                ),
            ],
          ),
          CustomPaint(size: const Size(14, 7), painter: _MarkerTailPainter(color: Colors.white)),
        ],
      ),
    );
  }

  /// Blood group leads (it's what the requester scans for), then the
  /// person, then distance and their neighbourhood. Tapping selects the
  /// donor (and its map pin) and reveals the two actions.
  Widget _buildDonorCard(Map<String, dynamic> donor) {
    final bool isAvailable = donor['isAvailable'] as bool;
    final bool isVerified = donor['isVerified'] as bool;
    final isHighlighted = _highlightedDonorId == donor['id'];
    final distanceKmValue = donor['distanceKm'] as double?;
    final area = donor['area'] as String;
    final bloodGroup = donor['bloodGroup'] as String;

    void openProfile() => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => DonorDetailsScreen(
              donorId: donor['id'] as String,
              name: donor['name'] as String,
              initials: donor['initials'] as String,
              bloodGroup: bloodGroup,
              isVerified: isVerified,
              distanceKm: distanceKmValue,
              isAvailable: isAvailable,
            ),
          ),
        );

    return Pressable(
      onTap: () => setState(() => _highlightedDonorId = isHighlighted ? null : donor['id'] as String),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: isHighlighted ? AppColors.brandRed : AppColors.warmBorder, width: isHighlighted ? 1.5 : 1),
          boxShadow: isHighlighted ? const [BoxShadow(color: AppColors.shadowCard, blurRadius: 16, offset: Offset(0, 6))] : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                BloodGroupDroplet(label: bloodGroup, size: 40, fontSize: 12.5, serif: true),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(child: Text(donor['name'] as String, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTextStyles.display(fontSize: 17, color: AppColors.ink))),
                          if (isVerified) ...[
                            const SizedBox(width: 6),
                            const RbIcon(RbGlyph.verified, size: 16, color: AppColors.successText, semanticLabel: 'ID checked'),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        [
                          distanceKmValue == null ? 'Distance unknown' : '${kmText(distanceKmValue)} away',
                          if (area.isNotEmpty) area,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, color: AppColors.ink2),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(width: 7, height: 7, decoration: BoxDecoration(shape: BoxShape.circle, color: isAvailable ? AppColors.successText : AppColors.mutedInk)),
                        const SizedBox(width: 5),
                        Text(isAvailable ? 'Available' : 'Away', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: isAvailable ? AppColors.successText : AppColors.ink2)),
                      ],
                    ),
                    const SizedBox(height: 6),
                    AnimatedRotation(
                      turns: isHighlighted ? 0.25 : 0,
                      duration: const Duration(milliseconds: 180),
                      child: const RbIcon(RbGlyph.chevron, size: 16, color: AppColors.chevronMuted),
                    ),
                  ],
                ),
              ],
            ),
            if (isHighlighted) ...[
              const SizedBox(height: 12),
              ElevatedButton.icon(
                onPressed: () => _ask(bloodGroup),
                icon: const RbIcon(RbGlyph.droplet, size: 15),
                label: Text('Ask nearby donors for $bloodGroup'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(onPressed: openProfile, child: const Text('View profile')),
            ],
          ],
        ),
      ),
    );
  }

  Map<String, dynamic> _donorCardData(_Doc doc) {
    final data = doc.data;
    // Other donors see a first name only (older listings may hold a full name).
    final fullName = (data['name'] as String? ?? '').trim();
    final name = fullName.isEmpty ? 'Donor' : firstWordOf(fullName);
    final initials = name.trim().isEmpty ? '?' : initialsOf(name.trim());
    final lat = (data['lat'] as num?)?.toDouble();
    final lng = (data['lng'] as num?)?.toDouble();
    final centre = _centre;
    final km = (centre != null && lat != null && lng != null) ? distanceKm(centre.lat, centre.lng, lat, lng) : null;

    return {
      'id': doc.id,
      'name': name,
      'initials': initials,
      'bloodGroup': data['blood_group'] as String? ?? '',
      'isVerified': data['is_verified'] as bool? ?? false,
      'isAvailable': data['is_available'] as bool? ?? false,
      'lat': lat,
      'lng': lng,
      'distanceKm': km,
      'area': data['area'] as String? ?? '',
    };
  }
}

class _MapLoadingOverlay extends StatelessWidget {
  final String message;

  const _MapLoadingOverlay({required this.message});

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: Container(
        color: AppColors.warmPageBackground.withValues(alpha: 0.9),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(strokeWidth: 3, color: AppColors.primary),
              const SizedBox(height: 12),
              Text(message, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: AppColors.textSecondary)),
            ],
          ),
        ),
      ),
    );
  }
}

class _MapOverlay extends StatelessWidget {
  final Widget child;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  const _MapOverlay({required this.child, this.secondaryLabel, this.onSecondary});

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: Container(
        color: AppColors.warmPageBackground.withValues(alpha: 0.98),
        padding: const EdgeInsets.symmetric(horizontal: 30),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              child,
              if (secondaryLabel != null) ...[
                const SizedBox(height: 4),
                TextButton(onPressed: onSecondary, child: Text(secondaryLabel!)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Small downward-pointing tail beneath an avatar-disc map marker.
class _MarkerTailPainter extends CustomPainter {
  final Color color;
  const _MarkerTailPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(size.width / 2 - 7, 0)
      ..lineTo(size.width / 2 + 7, 0)
      ..lineTo(size.width / 2, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _MarkerTailPainter oldDelegate) => oldDelegate.color != color;
}

/// Placeholder donor row while the nearby query runs.
class _DonorSkeleton extends StatelessWidget {
  const _DonorSkeleton();

  @override
  Widget build(BuildContext context) {
    Widget bar(double w, double h) => Container(width: w, height: h, decoration: BoxDecoration(color: AppColors.sand, borderRadius: BorderRadius.circular(6)));
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.warmBorder)),
      child: Row(
        children: [
          const BloodGroupDroplet(label: '', size: 40, color: AppColors.sand),
          const SizedBox(width: 14),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [bar(130, 12), const SizedBox(height: 8), bar(90, 9)]),
        ],
      ),
    );
  }
}
