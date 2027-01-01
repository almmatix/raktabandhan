import 'dart:async';

import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';

import '../services/backend.dart';
import '../services/indian_mobile.dart';
import 'location_permission_screen.dart';
import 'location_picker_screen.dart';
import '../theme/app_colors.dart';
import '../theme/app_text_styles.dart';
import '../widgets/blood_group_droplet.dart';
import 'turn_on_alerts_screen.dart';
import 'verifying_screen.dart';
import '../widgets/no_place_found.dart';
import '../widgets/pressable.dart';
import '../widgets/rb_icon.dart';
import '../widgets/rb_ui.dart';
import '../widgets/settings_snack_bar.dart';
import '../widgets/username_field.dart';
import '../services/usernames.dart';

class RegistrationScreen extends StatefulWidget {
  /// Pre-fills the mobile field when known; the email sign-in flow leaves
  /// it empty for the donor to type.
  final String phoneNumber;

  const RegistrationScreen({super.key, this.phoneNumber = ''});

  @override
  State<RegistrationScreen> createState() => _RegistrationScreenState();
}

class _RegistrationScreenState extends State<RegistrationScreen> {
  final TextEditingController _nameController = TextEditingController();
  final _usernameController = TextEditingController();
  final TextEditingController _whatsappController = TextEditingController();
  final TextEditingController _locationController = TextEditingController();

  String? _selectedBloodGroup;

  String? _nameError;
  String? _usernameError;
  String? _whatsappError;
  String? _bloodGroupError;
  bool _isSubmitting = false;
  final _nameBox = GlobalKey(), _usernameBox = GlobalKey(), _phoneBox = GlobalKey(), _placeBox = GlobalKey();

  List<Map<String, dynamic>> _addressSuggestions = [];
  double? _selectedLat;
  double? _selectedLng;
  bool _searchingAddress = false;
  bool _nothingFound = false;
  bool _locatingCurrent = false;
  Timer? _addressDebounce;

  final List<String> _bloodGroups = [
    'A+',
    'A-',
    'B+',
    'B-',
    'O+',
    'O-',
    'AB+',
    'AB-',
  ];

  @override
  void initState() {
    super.initState();
    _whatsappController.text = widget.phoneNumber;
    _usernameController.addListener(() {
      if (_usernameError != null) setState(() => _usernameError = null);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _locate(silent: true));
  }

  /// Explains first (LocationPermissionScreen) when the phone hasn't asked
  /// yet, so the system dialog never appears unannounced; then fills in the
  /// area from GPS.
  Future<void> _locate({bool silent = false}) async {
    LocationPermission permission;
    try {
      permission = await Geolocator.checkPermission();
    } catch (_) {
      return; // no location plugin (widget tests)
    }
    if (!mounted) return;
    // Android says "denied" here also after a refusal for good.
    var granted = permission != LocationPermission.denied && permission != LocationPermission.deniedForever;
    if (permission == LocationPermission.denied) {
      granted = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => const LocationPermissionScreen())) == true;
      if (!mounted) return;
    }
    if (!granted) {
      if (!silent) {
        ScaffoldMessenger.of(context).showSnackBar(openSettingsSnackBar('Location is off for Rakta Bandhan. Search for your area, pin it on the map, or allow location in settings.'));
      }
      return;
    }
    await _useCurrentLocation(silent: silent);
  }

  /// Same "detect and pre-fill" pattern as create_request_screen.dart —
  /// Uber/Rapido-style: the field opens with your actual current address
  /// already in it, editable/replaceable via search.
  Future<void> _useCurrentLocation({bool silent = false}) async {
    final before = _locationController.text;
    if (!silent) setState(() => _locatingCurrent = true);
    try {
      // Real GPS only — a donor's registered area decides which requests
      // reach them, so a guessed city here would silently break matching.
      final position = await Backend.instance.preciseLocation();
      if (position == null) {
        if (!mounted) return;
        setState(() => _locatingCurrent = false);
        if (!silent) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Couldn’t get your GPS location. Search for your area or pin it on the map.'),
          ));
        }
        return;
      }
      final label = await Backend.instance.reverseGeocode(
        position.latitude,
        position.longitude,
      );
      if (!mounted) return;
      if (_locationController.text != before) {
        // They chose or typed a place while the GPS was looking: theirs counts.
        setState(() => _locatingCurrent = false);
        return;
      }
      setState(() {
        _selectedLat = position.latitude;
        _selectedLng = position.longitude;
        _locationController.text = label ?? 'Current location';
        _locatingCurrent = false;
        _addressSuggestions = [];
      });
    } catch (_) {
      if (mounted) setState(() => _locatingCurrent = false);
    }
  }

  Future<void> _pinOnMap() async {
    _addressDebounce?.cancel();
    final picked = await LocationPickerScreen.open(
      context,
      title: 'Where do you usually live or work?',
      confirmLabel: 'Use this area',
      initialLat: _selectedLat,
      initialLng: _selectedLng,
      initialSearch: _selectedLat == null ? _locationController.text.trim() : '',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _selectedLat = picked.lat;
      _selectedLng = picked.lng;
      _locationController.text = picked.label;
      _addressSuggestions = [];
    });
  }

  @override
  void dispose() {
    _addressDebounce?.cancel();
    _nameController.dispose();
    _usernameController.dispose();
    _whatsappController.dispose();
    _locationController.dispose();
    super.dispose();
  }

  void _onLocationChanged(String value) {
    _selectedLat = null;
    _selectedLng = null;
    _addressDebounce?.cancel();
    setState(() => _nothingFound = false);
    if (value.trim().length < 3) {
      setState(() {
        _addressSuggestions = [];
        _searchingAddress = false;
      });
      return;
    }
    _addressDebounce = Timer(const Duration(milliseconds: 400), () async {
      setState(() => _searchingAddress = true);
      final results = await Backend.instance.searchAddress(value);
      if (!mounted || value != _locationController.text) return; // they typed on, or chose a place
      setState(() {
        _addressSuggestions = results;
        _nothingFound = results.isEmpty;
        _searchingAddress = false;
      });
      // The answers come below the box, which sits right above the keyboard.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final box = _placeBox.currentContext;
        if (box != null) Scrollable.ensureVisible(box, duration: Duration(milliseconds: MediaQuery.disableAnimationsOf(box) ? 0 : 200), curve: Curves.easeOut);
      });
    });
  }

  void _pickAddress(Map<String, dynamic> suggestion) {
    _addressDebounce?.cancel();
    FocusScope.of(context).unfocus();
    setState(() {
      _searchingAddress = false;
      _locationController.text = suggestion['label'] as String;
      _selectedLat = suggestion['lat'] as double;
      _selectedLng = suggestion['lng'] as double;
      _addressSuggestions = [];
    });
  }

  Future<void> _handleRegister() async {
    final name = _nameController.text.trim();
    final username = _usernameController.text.trim();
    final whatsapp = _whatsappController.text.trim();

    setState(() {
      _nameError = validateName(name);
      _usernameError = validateUsername(username);
      _whatsappError = whatsapp.isEmpty
          ? 'Mobile number is required'
          : !RegExp(r'^[6-9]\d{9}$').hasMatch(whatsapp)
              ? 'Enter a valid 10-digit Indian mobile number'
              : null;
      _bloodGroupError = _selectedBloodGroup == null
          ? 'Please select a blood group'
          : null;
    });

    // The button is at the bottom, the mistake may be far above it. (The blood
    // group is right above the button.)
    final wrong = _nameError != null ? _nameBox : _usernameError != null ? _usernameBox : _whatsappError != null ? _phoneBox : null;
    if (wrong != null) {
      Scrollable.ensureVisible(wrong.currentContext!, alignment: 0.1, duration: Duration(milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 250), curve: Curves.easeOut);
    }
    if (wrong != null || _bloodGroupError != null) return;

    setState(() => _isSubmitting = true);
    try {
      // Typed words are not a place yet: only the GPS, a search result or the
      // map says which requests are near this donor.
      // Not allowed yet: the map asks, and two questions in a row are one too many.
      if (_selectedLat == null && _locationController.text.trim().isEmpty) {
        final permission = await Geolocator.checkPermission().catchError((_) => LocationPermission.denied);
        if (permission != LocationPermission.denied && permission != LocationPermission.deniedForever) await _useCurrentLocation(silent: true);
      }
      if (!mounted) return;
      if (_selectedLat == null || _selectedLng == null) {
        setState(() => _isSubmitting = false);
        return await _pinOnMap();
      }
      await Backend.instance.registerDonor(
        name: name,
        username: username,
        phone: whatsapp,
        bloodGroup: _selectedBloodGroup!,
        lat: _selectedLat!,
        lng: _selectedLng!,
        locationLabel: _locationController.text.trim(),
      );
      if (!mounted) return;
      setState(() => _isSubmitting = false);
      // The number is kept as typed; nothing checks it (see Backend, Sign-in).
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (context) => const TurnOnAlertsScreen(next: VerifyingScreen())),
        (route) => false,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSubmitting = false);
      // Only the error code goes to the debug log; the person sees words.
      debugPrint('registration failed: ${e is FirebaseException ? '${e.plugin}/${e.code}' : e.runtimeType}');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e is FirebaseException && (e.code == 'unavailable' || e.code == 'deadline-exceeded')
                ? 'We couldn’t reach Rakta Bandhan. Check your connection and try again.'
                : Backend.authErrorMessage(e),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.warmPageBackground,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          tooltip: 'Back',
          icon: const RbIcon(
            RbGlyph.back,
            color: AppColors.textPrimaryWarm,
          ),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(
            horizontal: 20.0,
            vertical: 8.0,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header
              Text(
                'Complete registration',
                textAlign: TextAlign.center,
                style: AppTextStyles.display(
                  fontSize: 22,
                  color: AppColors.textPrimaryWarm,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Provide details to complete your profile.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 32),

              // Name Field
              RbField(
                key: _nameBox,
                'Full name',
                TextField(
                  controller: _nameController,
                  style: Theme.of(context).textTheme.bodyLarge,
                  inputFormatters: [LengthLimitingTextInputFormatter(kMaxNameLength)],
                  onChanged: (_) => setState(() => _nameError = null), // the username ideas follow the name
                  decoration: const InputDecoration(
                    hintText: 'Enter your name',
                  ),
                ),
              ),
              if (_nameError != null) ...[
                const SizedBox(height: 6),
                Text(
                  _nameError!,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: AppColors.primary),
                ),
              ],
              const SizedBox(height: 24),

              // Mobile number field
              UsernameField(key: _usernameBox, controller: _usernameController),
              // Once something is typed the field itself says what is wrong.
              if (_usernameError != null && _usernameController.text.trim().isEmpty) Text(_usernameError!, style: const TextStyle(color: AppColors.primary)),
              Wrap(spacing: 8, children: [for (final suggestion in suggestUsernames(_nameController.text))
                ActionChip(label: Text('@$suggestion'), onPressed: () => _usernameController.text = suggestion),
              ]),
              const SizedBox(height: 24),
              RbField(
                key: _phoneBox,
                'Mobile number',
                TextField(
                  controller: _whatsappController,
                  keyboardType: TextInputType.phone,
                  style: Theme.of(context).textTheme.bodyLarge,
                  inputFormatters: const [IndianMobileFormatter()],
                  onChanged: (_) {
                    if (_whatsappError != null) {
                      setState(() => _whatsappError = null);
                    }
                  },
                  decoration: const InputDecoration(
                    hintText: '10-digit mobile number',
                    prefixText: '+91  ',
                    helperText: 'Never shown to other users.',
                  ),
                ),
              ),
              if (_whatsappError != null) ...[
                const SizedBox(height: 6),
                Text(
                  _whatsappError!,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: AppColors.primary),
                ),
              ],
              const SizedBox(height: 24),

              // Location Field
              RbField(
                key: _placeBox,
                'Location',
                TextField(
                  controller: _locationController,
                  style: Theme.of(context).textTheme.bodyLarge,
                  onChanged: _onLocationChanged,
                  decoration: InputDecoration(
                    hintText: 'Search city or area',
                    suffixIcon: (_searchingAddress || _locatingCurrent)
                        ? const Padding(
                            padding: EdgeInsets.all(14),
                            child: SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : _locationController.text.isEmpty
                            ? const RbIcon(RbGlyph.pin)
                            : IconButton(
                                tooltip: 'Clear',
                                icon: const RbIcon(RbGlyph.close, size: 18, color: AppColors.textSecondary),
                                onPressed: () {
                                  _locationController.clear();
                                  _onLocationChanged('');
                                },
                              ),
                  ),
                ),
              ),
              if (_nothingFound && _selectedLat == null) const NoPlaceFound(),
              if (_addressSuggestions.isNotEmpty)
                Container(
                  margin: const EdgeInsets.only(top: 6),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    border: Border.all(color: AppColors.cardBorderWarm),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final suggestion in _addressSuggestions)
                        ListTile(
                          dense: true,
                          leading: const RbIcon(
                            RbGlyph.pin,
                            size: 16,
                            color: AppColors.textSecondary,
                          ),
                          title: Text(
                            suggestion['label'] as String,
                            style: Theme.of(context).textTheme.bodySmall,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => _pickAddress(suggestion),
                        ),
                    ],
                  ),
                )
              else
                Wrap(
                  spacing: 14,
                  children: [
                    RbLink(
                      _selectedLat != null ? 'Location pinned · use current location again' : 'Use current location',
                      icon: RbGlyph.locate,
                      onTap: _locatingCurrent ? null : _locate,
                    ),
                    RbLink('Pin on map', icon: RbGlyph.pin, onTap: _pinOnMap),
                  ],
                ),
              const SizedBox(height: 8),

              // Blood Group Grid
              const Text(
                'Blood group',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimaryWarm,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Choose the group from your donor card or lab report. The hospital will test it again.',
                style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary, height: 1.4),
              ),
              const SizedBox(height: 10),

              // Blood group grid — droplet token, matching Create Request.
              GridView.count(
                crossAxisCount: 4,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 0.82,
                children: [
                  for (final group in _bloodGroups)
                    Semantics(
                      selected: _selectedBloodGroup == group,
                      child: Pressable(
                        onTap: () => setState(() {
                          _selectedBloodGroup = group;
                          _bloodGroupError = null;
                        }),
                        child: Center(
                          child: BloodGroupDroplet(
                            label: group,
                            size: 40,
                            filled: true,
                            color: _selectedBloodGroup == group
                                ? AppColors.primary
                                : AppColors.dividerWarm,
                            textColor: _selectedBloodGroup == group
                                ? AppColors.onEmber
                                : AppColors.textSecondary,
                            fontSize: 12,
                            serif: _selectedBloodGroup == group,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              if (_bloodGroupError != null) ...[
                const SizedBox(height: 8),
                Text(
                  _bloodGroupError!,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: AppColors.primary),
                ),
              ],
              const SizedBox(height: 40),

              // Complete Button
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _isSubmitting ? null : _handleRegister,
                  child: _isSubmitting
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.whiteTextOnPrimary,
                          ),
                        )
                      : const Text('Complete registration'),
                ),
              ),
              const SizedBox(height: 20),
            ],
          ),
        ),
      ),
    );
  }
}
