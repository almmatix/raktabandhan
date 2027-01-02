import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import '../services/backend.dart';
import '../theme/app_colors.dart';
import '../theme/app_text_styles.dart';
import '../widgets/blood_group_droplet.dart';
import '../widgets/loading_button.dart';
import '../widgets/no_place_found.dart';
import 'matching_screen.dart';
import 'location_picker_screen.dart';
import 'phone_code_screen.dart';
import '../widgets/pressable.dart';
import '../widgets/rb_icon.dart';
import '../widgets/rb_ui.dart';
import '../widgets/settings_snack_bar.dart';

enum _LocationState { idle, checking, denied, error }

/// Approved "Direction B" single-screen guided flow (Create Request
/// Options.dc.html — the 3-step wizard shown there is explicitly marked
/// REJECTED). Exactly one question is "live" (expanded, red-ring marker) at
/// a time; answering it collapses it to a green-check summary row and
/// reveals the next. All three answers stay visible and editable in place —
/// tapping a collapsed row re-expands it.
///
/// Deliberate deviation from the reference screenshots: the design's
/// canonical shot shows blood group already answered ("defaults from the
/// profile"), but a requester's own donor blood group is not necessarily
/// who the blood is needed for — auto-filling it would fabricate data, so
/// blood group has no default and is always the first live question here.
class CreateRequestScreen extends StatefulWidget {
  /// Answers to start from, by their names on a request: an earlier request
  /// to ask again, or the blood group and place chosen in Find.
  final Map<String, dynamic> like;

  const CreateRequestScreen({super.key, this.like = const {}});

  @override
  State<CreateRequestScreen> createState() => _CreateRequestScreenState();
}

class _CreateRequestScreenState extends State<CreateRequestScreen> {
  static const _bloodGroups = ['A+', 'A-', 'B+', 'B-', 'O+', 'O-', 'AB+', 'AB-'];
  static const _urgencyOptions = [
    (id: 'normal', label: 'Normal', desc: 'Within a day or two', bars: 1),
    (id: 'urgent', label: 'Urgent', desc: 'Needed within hours', bars: 2),
    (id: 'critical', label: 'Critical', desc: 'Life-threatening — notify fastest', bars: 3),
  ];

  late String? _bloodGroup = widget.like['blood_group'] as String?;
  late int _units = ((widget.like['units_needed'] as num?)?.toInt() ?? 1).clamp(1, kMaxUnits);
  late String? _urgency = widget.like['urgency'] as String?;
  bool _locationEditing = false;
  late final _locationController = TextEditingController(text: _selectedLat == null ? null : widget.like['location_label'] as String?);
  late double? _selectedLat = (widget.like['lat'] as num?)?.toDouble();
  late double? _selectedLng = (widget.like['lng'] as num?)?.toDouble();
  List<Map<String, dynamic>> _suggestions = [];
  bool _searching = false;
  bool _nothingFound = false;
  final _placeBox = GlobalKey();
  Timer? _debounce;
  _LocationState _locationState = _LocationState.idle;

  bool _isSubmitting = false;

  /// One id for this form, so a retry after "No connection" can't raise a
  /// second request (see Backend.createRequest).
  String? _requestId;

  @override
  void initState() {
    super.initState();
    // Approved flow pre-fills location from GPS when available — start the
    // lookup immediately so it's usually resolved by the time the location
    // question is reached, without blocking the group/urgency questions.
    if (_selectedLat == null) _useCurrentLocation(silent: true);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _locationController.dispose();
    super.dispose();
  }

  void _onLocationChanged(String value) {
    _selectedLat = null;
    _selectedLng = null;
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
      final results = await Backend.instance.searchAddress(value);
      if (!mounted || value != _locationController.text) return; // they typed on, or chose a place
      setState(() {
        _suggestions = results;
        _nothingFound = results.isEmpty;
        _searching = false;
      });
      // The answers come below the box, which sits right above the keyboard.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final box = _placeBox.currentContext;
        if (box != null) Scrollable.ensureVisible(box, duration: Duration(milliseconds: MediaQuery.disableAnimationsOf(box) ? 0 : 200), curve: Curves.easeOut);
      });
    });
  }

  void _clearPlace() {
    _locationController.clear();
    _onLocationChanged('');
  }

  void _pickAddress(Map<String, dynamic> suggestion) {
    _debounce?.cancel();
    setState(() {
      _searching = false;
      _locationController.text = suggestion['label'] as String;
      _selectedLat = suggestion['lat'] as double;
      _selectedLng = suggestion['lng'] as double;
      _suggestions = [];
      _locationState = _LocationState.idle;
      _locationEditing = false;
    });
  }

  Future<void> _useCurrentLocation({bool silent = false}) async {
    final before = _locationController.text;
    if (!silent) setState(() => _locationState = _LocationState.checking);
    try {
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        if (silent) return; // don't force a permission prompt on silent auto-init
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) {
        if (!mounted) return;
        setState(() => _locationState = _LocationState.denied);
        // After a second refusal the phone no longer asks: only its settings help.
        if (permission == LocationPermission.deniedForever && !silent) {
          ScaffoldMessenger.of(context).showSnackBar(openSettingsSnackBar('Location is off for Rakta Bandhan. Search for the place, pin it on the map, or allow location in settings.'));
        }
        return;
      }
      final position = await Backend.instance.preciseLocation();
      if (position == null) {
        if (mounted && !silent) setState(() => _locationState = _LocationState.error);
        return;
      }
      // Android's "approximate location" can be a kilometre off: good enough
      // to open the map there, not to send a donor to a bed.
      if (position.accuracy > 500) {
        if (!mounted || silent) return;
        setState(() => _locationState = _LocationState.idle);
        return await _pinOnMap(near: position);
      }
      final label = await Backend.instance.reverseGeocode(position.latitude, position.longitude);
      if (!mounted) return;
      if (_locationController.text != before) {
        // They chose or typed a place while the GPS was looking: theirs counts.
        if (!silent) setState(() => _locationState = _LocationState.idle);
        return;
      }
      setState(() {
        _selectedLat = position.latitude;
        _selectedLng = position.longitude;
        _locationController.text = label ?? kCurrentLocation;
        _locationState = _LocationState.idle;
        _locationEditing = false;
        _suggestions = [];
      });
    } on LocationServiceDisabledException {
      if (mounted && !silent) setState(() => _locationState = _LocationState.error);
    } catch (_) {
      if (mounted && !silent) setState(() => _locationState = _LocationState.error);
    }
  }

  /// Exact hospital/bed location — donors navigate here, so the pin matters
  /// more than the address text.
  Future<void> _pinOnMap({Position? near}) async {
    _debounce?.cancel();
    final picked = await LocationPickerScreen.open(
      context,
      title: 'Where is the blood needed?',
      confirmLabel: 'Use this location',
      initialLat: _selectedLat ?? near?.latitude,
      initialLng: _selectedLng ?? near?.longitude,
      initialSearch: _selectedLat == null && near == null ? _locationController.text.trim() : '',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _selectedLat = picked.lat;
      _selectedLng = picked.lng;
      _locationController.text = picked.label;
      _suggestions = [];
      _locationState = _LocationState.idle;
      _locationEditing = false;
    });
  }

  bool get _locationResolved => _selectedLat != null && _selectedLng != null;
  bool get _canSubmit => _bloodGroup != null && _urgency != null && _locationController.text.trim().isNotEmpty;

  Future<void> _handleSubmit() async {
    if (!_canSubmit || _isSubmitting) return;
    // Typed words are not a place yet: donors are found by distance and drive
    // there, so it has to be one from the search or the map.
    if (!_locationResolved) return _pinOnMap();
    setState(() => _isSubmitting = true);
    if (!await ensurePhoneConfirmed(context)) {
      if (mounted) setState(() => _isSubmitting = false);
      return;
    }
    try {
      final requestId = await Backend.instance.createRequest(
        bloodGroup: _bloodGroup!,
        unitsNeeded: _units,
        urgency: _urgency!,
        lat: _selectedLat!,
        lng: _selectedLng!,
        locationLabel: _locationController.text.trim(),
        requestId: _requestId ??= Backend.instance.newRequestId(),
      );
      if (!mounted) return;
      HapticFeedback.mediumImpact();
      // Replace the form: once sent, going back must lead home, not to a
      // filled-in form that could be submitted a second time.
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (context) => MatchingScreen(requestId: requestId, bloodGroup: _bloodGroup!, urgency: _urgency!),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      HapticFeedback.heavyImpact();
      setState(() => _isSubmitting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Backend.actionError(e, 'Could not send request. Please try again.'))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final groupAnswered = _bloodGroup != null;
    final urgencyAnswered = _urgency != null;
    // "Whole request visible throughout" (Create Request Options.dc.html's
    // own stated trade-off for this approved direction) — every question
    // stays on screen; only the current one gets the red-ring emphasis.
    final urgencyIsLive = groupAnswered && !urgencyAnswered;
    final locationIsLive = groupAnswered && urgencyAnswered && !_locationResolved;

    return Scaffold(
      backgroundColor: AppColors.warmPageBackground,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          tooltip: 'Back',
          icon: const RbIcon(RbGlyph.back, color: AppColors.textPrimaryWarm),
          onPressed: () => Navigator.pop(context),
        ),
        title: const Text('New request', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AppColors.textPrimaryWarm)),
        centerTitle: false,
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(28, 4, 28, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Who needs blood?',
                      style: AppTextStyles.display(fontSize: 27, color: AppColors.textPrimaryWarm, height: 1.18),
                    ),

                    // ---- Q1: blood group ----
                    _questionDivider(),
                    if (!groupAnswered)
                      _questionSection(
                        label: 'Blood group',
                        live: true,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _bloodGroupGrid(),
                            const SizedBox(height: 14),
                            _unitsStepper(),
                          ],
                        ),
                      )
                    else
                      _answeredRow(
                        label: 'Blood group',
                        onTap: () => setState(() => _bloodGroup = null),
                        leading: BloodGroupDroplet(label: _bloodGroup!, size: 34, filled: true, color: AppColors.primary, textColor: AppColors.onEmber, fontSize: 13, serif: true),
                        value: '$_units unit${_units == 1 ? '' : 's'}${_units == kMaxUnits ? ', the most per request' : ''}',
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _stepperButton(RbGlyph.minus, 'One unit less', () => setState(() => _units = _units > 1 ? _units - 1 : 1)),
                            _stepperButton(RbGlyph.plus, 'One unit more', () => setState(() => _units = _units < kMaxUnits ? _units + 1 : kMaxUnits)),
                          ],
                        ),
                      ),

                    // ---- Q2: urgency — always visible ("whole request
                    // visible throughout"), red ring only once it's the
                    // active question.
                    _questionDivider(),
                    if (!urgencyAnswered)
                      _questionSection(
                        label: 'How urgent',
                        live: urgencyIsLive,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final option in _urgencyOptions) ...[
                              _urgencyRow(option),
                              if (option != _urgencyOptions.last) const SizedBox(height: 9),
                            ],
                          ],
                        ),
                      )
                    else
                      _answeredRow(
                        label: 'How urgent',
                        onTap: () => setState(() => _urgency = null),
                        value: '${_urgencyOptions.firstWhere((u) => u.id == _urgency).label} · ${_urgencyOptions.firstWhere((u) => u.id == _urgency).desc}',
                      ),

                    if (_urgency == 'critical') ...[
                      const SizedBox(height: 14),
                      _criticalConsentNote(),
                    ],

                    // ---- Q3: location — same always-visible treatment.
                    _questionDivider(),
                    _locationSection(live: locationIsLive),
                  ],
                ),
              ),
            ),
            // While they type a place, the room above the keyboard is for the answers.
            if (MediaQuery.viewInsetsOf(context).bottom == 0)
              Padding(
              padding: const EdgeInsets.fromLTRB(28, 0, 28, 20),
              child: Column(
                children: [
                  LoadingButton(label: 'Alert nearby donors', isLoading: _isSubmitting, onPressed: _canSubmit ? _handleSubmit : null),
                  const SizedBox(height: 9),
                  Text(
                    _canSubmit ? 'Alerts nearby compatible donors' : 'Answer every question to continue',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Rakta Bandhan connects people. It is not a blood bank or an emergency service. In an emergency, call 108 or 112.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 11, color: AppColors.textSecondary, height: 1.4),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------- Sections

  Widget _questionDivider() => Container(height: 1, color: AppColors.dividerWarm, margin: const EdgeInsets.symmetric(vertical: 20));

  /// A question that stays visible whether or not it's the active one — the
  /// red ring and red micro-label mark the single live question; a question
  /// waiting its turn renders identically but in the quiet neutral tone.
  Widget _questionSection({required String label, required bool live, required Widget child}) {
    final accent = live ? AppColors.primary : AppColors.borderStrong;
    final labelColor = live ? AppColors.primary : AppColors.textSecondary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(width: 18, height: 18, decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: accent, width: 1.5))),
            const SizedBox(width: 11),
            Text(label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, letterSpacing: 0.1, color: labelColor)),
          ],
        ),
        const SizedBox(height: 12),
        child,
      ],
    );
  }

  Widget _answeredRow({required String label, required VoidCallback onTap, Widget? leading, required String value, Widget? trailing}) {
    return Pressable(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48), // a full finger high
        child: Row(
          children: [
            Container(
              width: 18,
              height: 18,
              decoration: const BoxDecoration(color: AppColors.warmGreenText, shape: BoxShape.circle),
              alignment: Alignment.center,
              child: const RbIcon(RbGlyph.check, size: 11, color: Colors.white),
            ),
            const SizedBox(width: 11),
            if (leading != null) ...[leading, const SizedBox(width: 12)],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, letterSpacing: 0.1, color: AppColors.textSecondary)),
                  const SizedBox(height: 2),
                  Text(value, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: AppColors.textPrimaryWarm)),
                ],
              ),
            ),
            trailing ?? const RbIcon(RbGlyph.chevron, size: 15, color: AppColors.textSecondary),
          ],
        ),
      ),
    );
  }

  /// Informational only: phone numbers are never shown to anyone (see
  /// phone_privacy.dart), whatever the urgency.
  Widget _criticalConsentNote() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(color: AppColors.red100, borderRadius: BorderRadius.circular(12)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const RbIcon(RbGlyph.alertCircle, size: 15, color: AppColors.red700),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Your number stays private', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.red700)),
                const SizedBox(height: 2),
                Text(
                  'Even for critical requests. The donor who accepts reaches you through in-app messages and calls.',
                  style: TextStyle(fontSize: 11.5, color: AppColors.red800, height: 1.4),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _unitsStepper() {
    return Row(
      children: [
        const Text('Units (up to $kMaxUnits)', style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
        const Spacer(),
        _stepperButton(RbGlyph.minus, 'One unit less', () => setState(() => _units = _units > 1 ? _units - 1 : 1)),
        ConstrainedBox(constraints: const BoxConstraints(minWidth: 30), child: Text('$_units', textAlign: TextAlign.center, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.textPrimaryWarm))),
        _stepperButton(RbGlyph.plus, 'One unit more', () => setState(() => _units = _units < kMaxUnits ? _units + 1 : kMaxUnits)),
      ],
    );
  }

  Widget _stepperButton(RbGlyph icon, String label, VoidCallback onTap) {
    return Pressable(
      semanticLabel: label,
      onTap: onTap,
      // Drawn at 30, easy to hit at 48.
      child: Padding(
        padding: const EdgeInsets.all(9),
        child: Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(color: Colors.white, border: Border.all(color: AppColors.dividerWarm), borderRadius: BorderRadius.circular(10)),
          alignment: Alignment.center,
          child: RbIcon(icon, size: 13, color: AppColors.textPrimaryWarm),
        ),
      ),
    );
  }

  Widget _bloodGroupGrid() {
    return GridView.count(
      crossAxisCount: 4,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 8,
      crossAxisSpacing: 8,
      childAspectRatio: 0.82,
      children: [
        for (final group in _bloodGroups)
          Pressable(
            onTap: () => setState(() => _bloodGroup = group),
            child: Center(
              child: BloodGroupDroplet(label: group, size: 40, filled: true, color: AppColors.dividerWarm, textColor: AppColors.textSecondary, fontSize: 12),
            ),
          ),
      ],
    );
  }

  Widget _urgencyRow(({String id, String label, String desc, int bars}) option) {
    final accent = option.id == 'critical' ? AppColors.brandRed : (option.id == 'urgent' ? AppColors.orange : AppColors.borderStrong);
    return Pressable(
      onTap: () => setState(() => _urgency = option.id),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
        decoration: BoxDecoration(border: Border.all(color: AppColors.dividerWarm), borderRadius: BorderRadius.circular(15)),
        child: Row(
          children: [
            Container(width: 19, height: 19, decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: AppColors.borderStrong, width: 1.5))),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(option.label, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.textPrimaryWarm)),
                  Text(option.desc, style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary)),
                ],
              ),
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var bar = 0; bar < 3; bar++) ...[
                  if (bar > 0) const SizedBox(width: 2),
                  Container(
                    width: 4,
                    height: 6.0 + bar * 4.5,
                    decoration: BoxDecoration(
                      color: bar < option.bars ? accent : AppColors.dividerWarm,
                      borderRadius: BorderRadius.circular(1),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _locationSection({required bool live}) {
    if (_locationResolved && !_locationEditing) {
      return _answeredRow(
        label: 'Where',
        onTap: () => setState(() => _locationEditing = true),
        leading: const RbIcon(RbGlyph.pin, size: 17, color: AppColors.textSecondary),
        value: _locationController.text,
      );
    }

    return _questionSection(
      label: 'Where',
      live: live,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_locationState == _LocationState.checking) ...[
            const Row(
              children: [
                SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                SizedBox(width: 8),
                Flexible(child: Text('Checking location access…', style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary))),
              ],
            ),
            const SizedBox(height: 12),
          ],
          if (_locationState == _LocationState.denied) ...[
            const Text(
              "We can't read your location, so tell us where the blood is needed — donors are matched by distance from here.",
              style: TextStyle(fontSize: 13.5, color: AppColors.textSecondary, height: 1.6),
            ),
            const SizedBox(height: 12),
          ],
          if (_locationState == _LocationState.error) ...[
            Container(
              padding: const EdgeInsets.only(left: 14),
              decoration: const BoxDecoration(border: Border(left: BorderSide(color: AppColors.primary, width: 2))),
              child: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text("Couldn't find your location", style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: AppColors.textPrimaryWarm)),
                  SizedBox(height: 4),
                  Text('Your connection may have dropped. Try again, or enter the location yourself.', style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary, height: 1.5)),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(onPressed: () => _useCurrentLocation(), child: const Text('Try again')),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(foregroundColor: AppColors.textPrimaryWarm, side: const BorderSide(color: AppColors.dividerWarm)),
                    onPressed: () => setState(() {}),
                    child: const Text('Enter manually'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
          ],
          Container(
            key: _placeBox,
            decoration: BoxDecoration(border: Border.all(color: AppColors.dividerWarm), borderRadius: BorderRadius.circular(15), color: Colors.white),
            padding: const EdgeInsets.only(left: 14),
            child: Row(
              children: [
                const RbIcon(RbGlyph.pin, size: 16, color: AppColors.textSecondary),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _locationController,
                    onChanged: _onLocationChanged,
                    decoration: const InputDecoration(
                      hintText: 'Hospital, area or landmark',
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(vertical: 14),
                    ),
                  ),
                ),
                if (_searching)
                  const Padding(padding: EdgeInsets.all(16), child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)))
                else if (_locationController.text.isNotEmpty)
                  IconButton(tooltip: 'Clear', icon: const RbIcon(RbGlyph.close, size: 18, color: AppColors.textSecondary), onPressed: _clearPlace)
                else
                  const SizedBox(width: 14),
              ],
            ),
          ),
          if (_nothingFound && !_locationResolved) const NoPlaceFound(),
          if (_suggestions.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 6),
              decoration: BoxDecoration(color: Colors.white, border: Border.all(color: AppColors.dividerWarm), borderRadius: BorderRadius.circular(14)),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final suggestion in _suggestions)
                    ListTile(
                      dense: true,
                      leading: const RbIcon(RbGlyph.pin, size: 16, color: AppColors.textSecondary),
                      title: Text(suggestion['label'] as String, style: const TextStyle(fontSize: 12.5), maxLines: 2, overflow: TextOverflow.ellipsis),
                      onTap: () => _pickAddress(suggestion),
                    ),
                ],
              ),
            ),
          Wrap(
            spacing: 16,
            children: [
              if (_locationState != _LocationState.error)
                RbLink(
                  _locationState == _LocationState.denied ? 'Turn on location instead' : 'Use current location',
                  icon: RbGlyph.locate,
                  onTap: _useCurrentLocation,
                ),
              RbLink('Pin exact spot on map', icon: RbGlyph.pin, onTap: _pinOnMap),
            ],
          ),
        ],
      ),
    );
  }
}
