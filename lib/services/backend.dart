import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart' show debugPrint, kDebugMode, kIsWeb;
import 'package:flutter/painting.dart' show decodeImageFromList;
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:shared_preferences/shared_preferences.dart';

import '../firebase_options.dart';
import '../legal/legal_config.dart';
import 'emergency_contact_service.dart';
import 'geo_config.dart';
import 'live_merge.dart';
import 'edge.dart';
import 'photos.dart';
import 'usernames.dart';
import 'support_service.dart';

/// Connects this isolate to Firebase: the app itself, or one of the two that
/// run while it is closed (a push, a tap on the native ringing page).
Future<void> initFirebase() async {
  if (Firebase.apps.isNotEmpty) return;
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  // Local end-to-end testing against the Firebase emulators (debug only):
  //   flutter run --dart-define=USE_EMULATORS=true
  if (kDebugMode && const bool.fromEnvironment('USE_EMULATORS')) {
    await Backend.connectToEmulators(const String.fromEnvironment('EMULATOR_HOST', defaultValue: '10.0.2.2'));
  } else {
    unawaited(_activateAppCheck());
  }
}

Future<void> _activateAppCheck() async {
  const siteKey = String.fromEnvironment('RECAPTCHA_SITE_KEY');
  if (kIsWeb && siteKey.isEmpty) return;
  try {
    await FirebaseAppCheck.instance.activate(
      androidProvider: kDebugMode ? AndroidProvider.debug : AndroidProvider.playIntegrity,
      appleProvider: kDebugMode ? AppleProvider.debug : AppleProvider.deviceCheck,
      webProvider: kIsWeb ? ReCaptchaV3Provider(siteKey) : null,
    );
  } catch (_) {
    debugPrint('App Check activation unavailable; startup continues.');
  }
}

/// Recipient blood group -> donor groups that can give to it.
const bloodCompatibility = <String, List<String>>{
  'A+': ['A+', 'A-', 'O+', 'O-'],
  'A-': ['A-', 'O-'],
  'B+': ['B+', 'B-', 'O+', 'O-'],
  'B-': ['B-', 'O-'],
  'AB+': ['A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-'],
  'AB-': ['A-', 'B-', 'AB-', 'O-'],
  'O+': ['O+', 'O-'],
  'O-': ['O-'],
};

const donorCooldownDays = 90;

/// The most units one request can ask for. The rules refuse more (firestore.rules, createRequest).
const kMaxUnits = 2;

/// Whole days until a rest ends, for "90 days to go". Counted in hours, so a
/// server clock a little ahead of this phone doesn't make it 91.
int restDaysLeft(DateTime until, {DateTime? now}) {
  final left = until.difference(now ?? DateTime.now());
  return left.isNegative ? 0 : max(1, (left.inHours / 24).ceil());
}

/// Where a map opens before (or without) a GPS fix: Chennai Central. Display
/// only — never stored as anyone's location (see Backend.isFallback).
const kDefaultCity = (lat: 13.0827, lng: 80.2707);

/// Region the Cloud Functions are deployed to — must equal REGION in
/// functions/src/app.ts.
const kFunctionsRegion = 'asia-south1';
const requestExpiryHours = 6;

/// How far a request's alert reaches, by urgency — the same radii the
/// nearby-donor push uses (functions/src). Donor feeds keep only requests
/// within this distance, so a donor sees exactly what they'd be pushed for.
double alertRadiusKm(String? urgency) => switch (urgency) {
      'critical' => 40,
      'urgent' => 25,
      _ => 15,
    };

/// The widest [alertRadiusKm]: what donor feeds fetch before filtering.
const kMaxAlertRadiusKm = 40.0;

/// Kept on the phone, one person's own: authors whose posts they hid, and
/// requests they reported.
const kHiddenAuthorsKey = 'rb_hidden_story_authors';
const kReportedRequestsKey = 'reported_requests';

/// Stories one person may share in 24 hours. The feed shows the newest 50, so
/// without a limit one person could fill it. Kept by the server
/// (`onStoryCreated`); a test compares the two.
const kStoriesPerDay = 5;

/// How long raising a request, accepting, releasing or confirming may take
/// before the app says it's offline and gives the button back.
const kActionTimeout = Duration(seconds: 10);

/// What the server holds, within [kActionTimeout]. A plain get() waits about
/// a minute on a line that is dead while the phone still shows a signal, and
/// without internet the phone's memory can give half of it as if it were all.
extension FreshDocument on DocumentReference<Map<String, dynamic>> {
  Future<DocumentSnapshot<Map<String, dynamic>>> fresh() => get(const GetOptions(source: Source.server)).timeout(kActionTimeout);
}

extension FreshQuery on Query<Map<String, dynamic>> {
  Future<QuerySnapshot<Map<String, dynamic>>> fresh() => get(const GetOptions(source: Source.server)).timeout(kActionTimeout);
}
/// Also when only the answer got lost: then it did go through, and the pages,
/// which follow the server, show it once the phone is online.
const kNoConnectionMessage = 'No connection. Once you’re online, check if it went through. If not, try again.';

/// What a place is called until its address is known (see Backend._named).
const kCurrentLocation = 'Current location';
const kPinnedLocation = 'Pinned location';

/// The rules refuse a request or an accept under a name over 100 characters.
const kMaxNameLength = 60;

/// What is wrong with a name as typed, or null. "..." and "12345" are no names:
/// other people read this one on a request.
String? validateName(String name) => name.trim().isEmpty
    ? 'Name is required'
    : !RegExp(r'\p{L}', unicode: true).hasMatch(name)
        ? 'Enter your name in letters'
        : null;

/// First word of a name — all that `donors_public` and other donors see.
String firstWordOf(String name) => name.trim().split(RegExp(r'\s+')).first;

/// One line explaining a request the Cloud Functions closed, completed or
/// reopened on their own (`cancel_reason`, `auto_completed`,
/// `auto_released_at`) or the donor gave back (`released_at`; `released_by`
/// when it was neither of these), or null when
/// there is nothing to explain.
String? requestOutcomeNote(Map<String, dynamic> r, {required bool forRequester}) {
  final status = r['status'];
  final cancelReason = r['cancel_reason'];
  if (status == 'cancelled' && cancelReason == 'limit' && forRequester) {
    return 'This request was not sent: you can have 2 active requests at a time, and raise 5 in 24 hours.';
  }
  if (status == 'cancelled' && (cancelReason == 'banned' || cancelReason == 'admin')) return 'This request was closed by the Rakta Bandhan team.';
  if (status == 'fulfilled' && r['auto_completed'] != null) return 'Completed automatically after 48 hours with one confirmation.';
  if (status == 'open' && r['released_at'] != null && forRequester) {
    if (r['released_by'] == 'requester') return 'Your request is open to other donors again.'; // they blocked the donor
    if (r['released_by'] == 'team') return 'Your donor can no longer help. Your request is open to nearby donors again.';
    // The server writes both times at once; a donor who backs out writes only released_at.
    return r['auto_released_at'] == r['released_at']
        ? 'Your donor didn’t confirm in 24 hours, so we reopened your request.'
        : 'Your donor can’t make it. Your request is open to nearby donors again.';
  }
  return null;
}

const _base32 = '0123456789bcdefghjkmnpqrstuvwxyz';

/// Standard interleaved-bits geohash encoder. Stored on donor/request docs;
/// `_geohashCellsAround`/`_geohashRangeStream` below use it for real range
/// queries (Geoflutterfire-style) in the proximity-search paths. The
/// blanket "browse everything" streams (`openRequestsStream`,
/// `availableDonorsStream`) still filter/sort by Haversine distance
/// client-side instead — narrowing those to a radius is a visibility
/// decision (would a request/donor outside the radius go unseen?), not
/// just a performance one, so it's left alone here.
String encodeGeohash(double lat, double lng, {int precision = 9}) {
  double latMin = -90, latMax = 90, lngMin = -180, lngMax = 180;
  final buffer = StringBuffer();
  var isEven = true;
  var bit = 0;
  var ch = 0;

  while (buffer.length < precision) {
    if (isEven) {
      final mid = (lngMin + lngMax) / 2;
      if (lng >= mid) {
        ch |= (1 << (4 - bit));
        lngMin = mid;
      } else {
        lngMax = mid;
      }
    } else {
      final mid = (latMin + latMax) / 2;
      if (lat >= mid) {
        ch |= (1 << (4 - bit));
        latMin = mid;
      } else {
        latMax = mid;
      }
    }
    isEven = !isEven;
    if (bit < 4) {
      bit++;
    } else {
      buffer.write(_base32[ch]);
      bit = 0;
      ch = 0;
    }
  }
  return buffer.toString();
}

/// Up to two initials for an avatar: the first letter or digit of the
/// first two words, ignoring punctuation — "Priya (test)" → "PT", not "P(".
String initialsOf(String name) {
  final words = name
      .trim()
      .split(RegExp(r'\s+'))
      .map((w) => w.replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), ''))
      .where((w) => w.isNotEmpty);
  final initials = words.take(2).map((w) => String.fromCharCode(w.runes.first).toUpperCase()).join();
  return initials.isEmpty ? '?' : initials;
}

/// "under 1 km", "2.4 km", "12 km".
String kmText(double km) => km < 1 ? 'under 1 km' : '${km < 10 ? km.toStringAsFixed(1) : km.round()} km';

double distanceKm(double lat1, double lng1, double lat2, double lng2) {
  const earthRadiusKm = 6371.0;
  final dLat = (lat2 - lat1) * pi / 180;
  final dLng = (lng2 - lng1) * pi / 180;
  final a = sin(dLat / 2) * sin(dLat / 2) +
      cos(lat1 * pi / 180) * cos(lat2 * pi / 180) * sin(dLng / 2) * sin(dLng / 2);
  return earthRadiusKm * 2 * atan2(sqrt(a), sqrt(1 - a));
}

/// Reverses [encodeGeohash]'s bit-interleaving loop to recover the cell's
/// lat/lng bounding box — same alphabet, same isEven-starts-on-lng order,
/// so a hash this decodes is always one this file itself encoded.
(double, double, double, double) _decodeGeohashBounds(String hash) {
  double latMin = -90, latMax = 90, lngMin = -180, lngMax = 180;
  var isEven = true;
  for (final char in hash.split('')) {
    final idx = _base32.indexOf(char);
    for (var mask = 16; mask != 0; mask >>= 1) {
      if (isEven) {
        final mid = (lngMin + lngMax) / 2;
        if (idx & mask != 0) {
          lngMin = mid;
        } else {
          lngMax = mid;
        }
      } else {
        final mid = (latMin + latMax) / 2;
        if (idx & mask != 0) {
          latMin = mid;
        } else {
          latMax = mid;
        }
      }
      isEven = !isEven;
    }
  }
  return (latMin, latMax, lngMin, lngMax);
}

/// The coarsest (most selective) geohash precision whose cell still spans
/// at least [radiusKm] in both directions at [lat] — picking the finest
/// precision that still comfortably contains the search radius keeps the
/// 3x3 neighbor grid below from missing anything a plain single-cell query
/// would (the classic geohash-query edge case: the search point sitting
/// near a cell boundary).
int _precisionForRadius(double lat, double radiusKm) {
  for (var precision = 9; precision >= 1; precision--) {
    final (latMin, latMax, lngMin, lngMax) = _decodeGeohashBounds(encodeGeohash(lat, 0, precision: precision));
    final latKm = (latMax - latMin) * 111.32;
    final lngKm = (lngMax - lngMin) * 111.32 * cos(lat * pi / 180).abs();
    if (latKm >= radiusKm && lngKm >= radiusKm) return precision;
  }
  return 1;
}

/// The center cell covering ([lat], [lng]) at [precision] plus its 8
/// neighbors — the standard 3x3 grid a Firestore geohash range query scans
/// (each cell becomes one `[cell, cell + '~']` prefix range in
/// [_geohashRangeStream]). The true radius cutoff still happens
/// client-side afterwards; this grid only bounds which documents Firestore
/// has to return in the first place.
List<String> _geohashCellsAround(double lat, double lng, int precision) {
  final center = encodeGeohash(lat, lng, precision: precision);
  final (latMin, latMax, lngMin, lngMax) = _decodeGeohashBounds(center);
  final latStep = latMax - latMin;
  final lngStep = lngMax - lngMin;
  final cells = <String>{center};
  for (final dLat in [-1, 0, 1]) {
    for (final dLng in [-1, 0, 1]) {
      if (dLat == 0 && dLng == 0) continue;
      final nLat = (lat + dLat * latStep).clamp(-90.0, 90.0);
      final nLng = ((lng + dLng * lngStep + 180) % 360 + 360) % 360 - 180;
      cells.add(encodeGeohash(nLat, nLng, precision: precision));
    }
  }
  return cells.toList();
}

/// Something the rules would refuse, caught before it is sent. The message
/// is safe to show as is.
class InvalidRequestException implements Exception {
  final String message;
  const InvalidRequestException(this.message);
  @override
  String toString() => message;
}

/// Thrown when a donor tries to accept a request someone else already claimed.
class RequestAlreadyClaimedException implements Exception {
  const RequestAlreadyClaimedException();
  @override
  String toString() => 'Someone else already accepted this request.';
}

/// Thrown when a donor still inside their post-donation cooldown tries to
/// accept a request.
class DonorOnCooldownException implements Exception {
  const DonorOnCooldownException();
  @override
  String toString() => 'You donated recently. You can accept requests again once your 90-day rest period ends.';
}

/// Thrown when a donor tries to accept a second request while already
/// matched on another one, [requestId].
class DonorAlreadyMatchedException implements Exception {
  final String requestId;
  const DonorAlreadyMatchedException(this.requestId);
  @override
  String toString() => 'You already have an active match. Finish or cancel it first.';
}

/// Firebase data layer for Rakta Bandhan.
///
/// Matching, accept-locking, admin verification/ban and the 90-day cooldown
/// are all done here, client-side, in Firestore transactions, and
/// backend/firestore.rules keeps them honest. The Cloud Functions
/// (functions/) send pushes and tidy up afterwards.
class Backend {
  Backend._();
  static final Backend instance = Backend._();

  final _auth = FirebaseAuth.instance;
  final _db = FirebaseFirestore.instance;
  final _analytics = FirebaseAnalytics.instance;
  final _edge = EdgeClient();

  /// Best-effort — a broken/offline Analytics call must never break the
  /// funnel step it's reporting on.
  void _logEvent(String name, [Map<String, Object>? parameters]) {
    _analytics.logEvent(name: name, parameters: parameters).catchError((_) {});
  }

  User? get currentUser => _auth.currentUser;
  Stream<User?> get authState => _auth.authStateChanges();
  String get _uid => _auth.currentUser!.uid;

  // ------------------------------------------------------------ Sign-in
  //
  // Passwordless: a 6-digit code goes to the user's email (requestLoginCode)
  // and verifyLoginCode trades it for a Firebase custom token
  // (functions/src/login.ts). The mobile number is collected at registration
  // and never checked, so nothing in the app may call it "verified".

  FirebaseFunctions get _functions => FirebaseFunctions.instanceFor(region: kFunctionsRegion);

  /// The code functions: a person is waiting. When the internet goes while an
  /// older connection is still open, only this limit ends the wait (else 60 s).
  HttpsCallable _codeFunction(String name) =>
      _functions.httpsCallable(name, options: HttpsCallableOptions(timeout: const Duration(seconds: 30)));

  /// Sends a sign-in code to [email]. Returns how many seconds to wait
  /// before offering "Resend".
  Future<int> requestLoginCode(String email) async {
    final result = await _codeFunction('requestLoginCode').call<Map<String, dynamic>>({
      'channel': 'email',
      'email': email.trim(),
    });
    _logEvent('login_code_requested', {'channel': 'email'});
    return (result.data['resendAfterS'] as num?)?.toInt() ?? 30;
  }

  /// Checks the code and signs in. Throws [FirebaseFunctionsException]
  /// with a human message on a wrong / expired code.
  Future<User> verifyLoginCode(String email, String code) async {
    final result = await _codeFunction('verifyLoginCode').call<Map<String, dynamic>>({
      'email': email.trim(),
      'code': code.trim(),
    });
    leaving = false;
    final cred = await _auth.signInWithCustomToken(result.data['token'] as String);
    _logEvent('login', {'method': 'email_code'});
    return cred.user!;
  }

  /// This app is ending the sign-in itself, so there is nothing to explain
  /// (LiveEventsHost says why when it ends any other way).
  bool leaving = false;

  Future<void> signOut() async {
    leaving = true;
    try {
      // What only this phone knows about them isn't for the next person here.
      final prefs = await SharedPreferences.getInstance();
      for (final key in const [...EmergencyContactService.keys, kHiddenAuthorsKey, kReportedRequestsKey]) {
        await prefs.remove(key);
      }
    } catch (_) {}
    await _auth.signOut();
  }

  /// Signs out and returns true if the server no longer has this sign-in: it
  /// was deleted on another phone or by an admin. The saved session looks
  /// fine for up to an hour after that.
  Future<bool> signInGone() async {
    try {
      await _auth.currentUser?.reload();
      return false;
    } on FirebaseAuthException catch (e) {
      if (!const ['user-not-found', 'user-disabled', 'user-token-expired'].contains(e.code)) return false;
      await signOut();
      return true;
    }
  }

  /// Last step of account deletion: the sign-in account itself. A function
  /// removes it, because the user has no password to re-enter for Firebase's
  /// recent-login rule.
  Future<void> deleteMyAuthAccount() async {
    await _functions.httpsCallable('deleteMyAuthAccount').call<Map<String, dynamic>>();
  }

  /// Phone confirmation by WhatsApp: is it switched on, and is it needed
  /// before raising or accepting a request? (`config/features`)
  Future<({bool available, bool required})> phoneCheck() async {
    final f = (await _db.doc('config/features').get()).data() ?? const {};
    return (available: f['whatsapp_enabled'] == true, required: f['phone_required'] == true);
  }

  /// The number on this profile was confirmed with a code. Changing the
  /// number undoes it; only the server writes `phone_verified_for`.
  static bool phoneConfirmed(Map<String, dynamic>? donor) =>
      donor?['phone'] is String && donor!['phone'] != '' && donor['phone_verified_for'] == donor['phone'];

  /// Sends a code on WhatsApp to the number on this profile. Returns the
  /// seconds to wait before "Resend", or null when it is already confirmed.
  Future<int?> requestPhoneCode() async {
    final result = await _codeFunction('requestPhoneCode').call<Map<String, dynamic>>();
    if (result.data['alreadyConfirmed'] == true) return null;
    return (result.data['resendAfterS'] as num?)?.toInt() ?? 30;
  }

  Future<void> verifyPhoneCode(String code) =>
      _codeFunction('verifyPhoneCode').call<Map<String, dynamic>>({'code': code.trim()});

  /// Human wording for sign-in errors. The sign-in functions already send
  /// a readable message; anything else gets a generic one. Never echoes a
  /// raw exception.
  /// The server never answered. An offline transaction on Android can also end
  /// as 'unknown'.
  static bool noAnswer(Object e) =>
      e is TimeoutException || (e is FirebaseException && const {'unavailable', 'deadline-exceeded', 'unknown', 'network-request-failed'}.contains(e.code));

  static String authErrorMessage(Object e) {
    if (e is FirebaseFunctionsException) {
      final message = e.message ?? '';
      if (e.code == 'internal' || e.code == 'unknown' || message.isEmpty) {
        return 'Something went wrong. Check your connection and try again.';
      }
      if (e.code == 'unavailable' && message.toLowerCase() == 'unavailable') {
        return 'No internet connection. Check your network and try again.';
      }
      return message;
    }
    if (e is! FirebaseAuthException && noAnswer(e)) return kNoConnectionMessage;
    final code = e is FirebaseAuthException ? e.code : '';
    return switch (code) {
      'invalid-email' => 'That email address doesn’t look right.',
      'email-already-in-use' => 'An account already exists for this email. Sign in instead.',
      'weak-password' => 'Choose a stronger password — at least 8 characters.',
      'user-not-found' || 'wrong-password' || 'invalid-credential' => 'Incorrect email or password.',
      'user-disabled' => kSuspendedNote,
      'too-many-requests' => 'Too many attempts. Wait a few minutes and try again.',
      'network-request-failed' => 'No internet connection. Check your network and try again.',
      'requires-recent-login' => 'Please sign in again to continue.',
      'operation-not-allowed' => 'Email sign-in isn’t switched on for this project yet. Contact support.',
      _ => 'Something went wrong. Please try again.',
    };
  }

  /// Debug builds with `--dart-define=USE_EMULATORS=true` talk to the local
  /// Firebase emulators instead of the live project (from an Android
  /// emulator the host is 10.0.2.2). Called once from main().
  static Future<void> connectToEmulators(String host) async {
    await FirebaseAuth.instance.useAuthEmulator(host, 9099);
    FirebaseFirestore.instance.useFirestoreEmulator(host, 8080);
    FirebaseFunctions.instanceFor(region: kFunctionsRegion).useFunctionsEmulator(host, 5001);
  }

  /// ~1.1 km precision. donors_public is readable by every signed-in user,
  /// and the consent screen promises donors are shown "approximately" —
  /// exact coordinates only ever live on the private donors/{uid} doc.
  static double _coarse(double degrees) => (degrees * 100).roundToDouble() / 100;

  Future<DocumentSnapshot<Map<String, dynamic>>> myDonorDoc() =>
      _db.collection('donors').doc(_uid).get();

  Stream<DocumentSnapshot<Map<String, dynamic>>> myDonorDocStream() =>
      _db.collection('donors').doc(_uid).snapshots();

  /// Live data of one request (null once it no longer exists). A phone that is
  /// offline and has never seen it gets an error until it is back online: it
  /// can't say that the request is gone.
  Stream<Map<String, dynamic>?> requestStream(String id) => _db.collection('requests').doc(id).snapshots().map((s) {
        if (!s.exists && s.metadata.isFromCache) throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
        return s.data();
      });

  Future<bool> hasProfile() async => (await myDonorDoc()).exists;

  /// New donors start unverified and unbanned — `is_verified` is
  /// admin-only from here on (see backend/firestore.rules), matching the
  /// admin dashboard's verification queue. [locationLabel] is the free-text
  /// address the donor searched/picked at registration, shown back to
  /// admins in the console (donor docs otherwise only have raw lat/lng).
  Future<void> registerDonor({
    required String name,
    required String username,
    required String phone,
    required String bloodGroup,
    required double lat,
    required double lng,
    String? locationLabel,
  }) async {
    final invalid = validateUsername(username);
    if (invalid != null) throw FirebaseFunctionsException(code: 'invalid-argument', message: invalid);
    final geohash = encodeGeohash(lat, lng);
    final now = FieldValue.serverTimestamp();
    // Neighbourhood-level name ("Adyar, Chennai") for the public listing —
    // looked up from the already-coarsened point, so it can never be more
    // precise than the ~1 km the listing promises.
    final area = await reverseGeocodeArea(_coarse(lat), _coarse(lng)) ?? '';

    // Availability and the claim are checked atomically. Rules bind both
    // profile mirrors to this claim through getAfter().
    final label = await _named(locationLabel ?? '', lat, lng);
    await act((tx) async {
      final claim = _db.collection('usernames').doc(username);
      final profile = _db.collection('donors').doc(_uid);
      final mine = await tx.get(profile);
      // The first try did arrive, and only the answer got lost.
      if (mine.exists && mine.data()?['username'] == username) return;
      if (mine.exists) throw FirebaseFunctionsException(code: 'already-exists', message: 'Your profile already exists.');
      if ((await tx.get(claim)).exists) throw FirebaseFunctionsException(code: 'already-exists', message: 'That username is taken. Choose another.');
      tx.set(claim, {'uid': _uid, 'created_at': now});
      tx.set(_db.collection('donors').doc(_uid), {
        'name': name,
        'name_lower': name.trim().toLowerCase(),
        'username': username,
        'username_changed_at': now,
        'phone': phone,
        'email': _auth.currentUser?.email ?? '',
        'blood_group': bloodGroup,
        'location_label': label,
        'geohash': geohash,
        'lat': lat,
        'lng': lng,
        'is_available': true,
        'is_verified': false,
        'is_banned': false,
        'active_request_id': null,
        'terms_version': kLegalVersion,
        'terms_accepted_at': now,
        'created_at': now,
      });
      tx.set(_db.collection('donors_public').doc(_uid), {
        'name': firstWordOf(name),
        'username': username,
        'blood_group': bloodGroup,
        'geohash': encodeGeohash(_coarse(lat), _coarse(lng), precision: 6),
        'lat': _coarse(lat),
        'lng': _coarse(lng),
        'area': area,
        'is_available': true,
        'is_verified': false,
        'updated_at': now,
      });
    });
    _logEvent('donor_registered', {'blood_group': bloodGroup});
  }

  Future<bool> usernameAvailable(String username) async =>
      validateUsername(username) == null && !(await _db.collection('usernames').doc(username).get()).exists;

  Future<void> changeUsername(String username) async {
    final invalid = validateUsername(username);
    if (invalid != null) throw FirebaseFunctionsException(code: 'invalid-argument', message: invalid);
    await act((tx) async {
      final profile = _db.collection('donors').doc(_uid);
      final data = (await tx.get(profile)).data();
      if (data == null) throw FirebaseFunctionsException(code: 'failed-precondition', message: 'Register your profile first.');
      final old = data['username'] as String?;
      if (old == username) return;
      final allowed = usernameChangeAllowedAt((data['username_changed_at'] as Timestamp?)?.toDate());
      if (old != null && allowed != null && allowed.isAfter(DateTime.now())) {
        throw FirebaseFunctionsException(code: 'failed-precondition', message: 'You can change your username once every 30 days.');
      }
      final claim = _db.collection('usernames').doc(username);
      if ((await tx.get(claim)).exists) throw FirebaseFunctionsException(code: 'already-exists', message: 'That username is taken. Choose another.');
      tx.set(claim, {'uid': _uid, 'created_at': FieldValue.serverTimestamp()});
      tx.update(profile, {'username': username, 'username_changed_at': FieldValue.serverTimestamp()});
      tx.set(_db.collection('donors_public').doc(_uid), {'username': username}, SetOptions(merge: true));
      if (old != null) tx.delete(_db.collection('usernames').doc(old));
    });
  }

  /// The donor moved: new exact point on the private profile, and the
  /// coarse point + neighbourhood name on the public listing.
  Future<void> updateMyLocation({required double lat, required double lng, required String label}) async {
    final area = await reverseGeocodeArea(_coarse(lat), _coarse(lng)) ?? '';
    final name = await _named(label, lat, lng);
    await act((tx) async {
      tx.update(_db.collection('donors').doc(_uid), {
        'lat': lat,
        'lng': lng,
        'geohash': encodeGeohash(lat, lng),
        'location_label': name,
      });
      tx.update(_db.collection('donors_public').doc(_uid), {
        'lat': _coarse(lat),
        'lng': _coarse(lng),
        'geohash': encodeGeohash(_coarse(lat), _coarse(lng), precision: 6),
        'area': area,
        'updated_at': FieldValue.serverTimestamp(),
      });
    });
  }

  /// True while the donor's post-donation cooldown is running.
  static bool onCooldown(Map<String, dynamic>? donor) {
    final until = (donor?['reactivation_scheduled_at'] as Timestamp?)?.toDate();
    return until != null && until.isAfter(DateTime.now());
  }

  /// Why this donor can't accept another request now, or null. Said on the
  /// request itself, before the health questions.
  static String? cannotAccept({required bool hasMatch, required Map<String, dynamic>? donor}) => hasMatch
      ? 'You already have an active match — finish or cancel it before accepting another request.'
      : onCooldown(donor)
          ? const DonorOnCooldownException().toString()
          : null;

  /// ID photos go to R2. Every read requires the owner's or admin's token;
  /// legacy Firestore ID photos remain a read fallback until removed.
  Future<void> uploadIdProof(XFile file) async {
    final bytes = await photoForUpload(await file.readAsBytes());
    await _edge.request(
      'PUT',
      '/media/id_proofs/$_uid/proof.jpg',
      bytes: bytes,
      contentType: 'image/jpeg',
    );
    await act((tx) async {
      tx.delete(_idProofRef(_uid));
      tx.update(_db.collection('donors').doc(_uid), {
        'has_id_proof': true,
        'id_proof_base64': FieldValue.delete(),
        'id_proof_content_type': FieldValue.delete(),
      });
    });
  }

  DocumentReference<Map<String, dynamic>> _idProofRef(String uid) =>
      _db.collection('donors').doc(uid).collection('private').doc('id_proof');

  /// Owner/admin only (rules). Falls back to the legacy inline field for
  /// donors who uploaded before the image moved to its own document.
  Future<String?> fetchIdProof(String uid) async {
    if (kEdgeUrl.isNotEmpty) {
      try {
        final response = await _edge.request(
          'GET',
          '/media/id_proofs/$uid/proof.jpg',
        );
        return base64Encode(response.bodyBytes);
      } on FirebaseFunctionsException catch (e) {
        if (e.code != 'not-found') rethrow;
      }
    }
    final own = (await _idProofRef(uid).get()).data()?['base64'] as String?;
    if (own != null) return own;
    return (await _db.collection('donors').doc(uid).get())
            .data()?['id_proof_base64']
        as String?;
  }

  /// Before an account goes: this person's photos and community posts. Only
  /// they and administrators may delete the files, so the server can't do it
  /// once the profile is gone. Throws while the photo server is unreachable.
  Future<void> deletePhotosAndPosts(String uid) async {
    final photo = (await _db.collection('donors').doc(uid).get()).data()?['photo_path'] as String?;
    if (kEdgeUrl.isNotEmpty) await _edge.deleteMedia('id_proofs/$uid/proof.jpg');
    // The owner writes this path: never follow it into someone else's folder.
    if (photo != null && photo.startsWith('avatars/$uid/')) await _edge.deleteMedia(photo);
    final posts = await _db.collection('community_stories').where('author_uid', isEqualTo: uid).fresh();
    for (final post in posts.docs) {
      await deleteMyStory(post.id);
    }
    await act((tx) async => tx.delete(_idProofRef(uid)));
  }

  /// Profile photo on R2 under a random name. Its link is stored only on
  /// the private profile; anyone who receives that link can read the photo.
  Future<String> uploadProfilePhoto(XFile photo) async {
    final bytes = await photoForUpload(await photo.readAsBytes());
    final path = 'avatars/$_uid/${newMediaName()}';
    final response = await _edge.request(
      'PUT',
      '/media/$path',
      bytes: bytes,
      contentType: 'image/jpeg',
    );
    final uploaded = jsonDecode(response.body) as Map<String, dynamic>;
    final url = uploaded['url'] as String;
    try {
      await act((tx) async => tx.update(_db.collection('donors').doc(_uid), {
            'photo_url': url,
            'photo_path': path,
            'photo_updated_at': FieldValue.serverTimestamp(),
          }));
    } catch (_) {
      await _edge.deleteMedia(path).catchError((_) {});
      rethrow;
    }
    return url;
  }

  /// Removes the profile photo (file and link).
  Future<void> removeProfilePhoto() async {
    final path = (await myDonorDoc()).data()?['photo_path'] as String?;
    if (path != null) await _edge.deleteMedia(path);
    await act((tx) async => tx.update(_db.collection('donors').doc(_uid), {
          'photo_url': FieldValue.delete(),
          'photo_path': FieldValue.delete(),
          'photo_updated_at': FieldValue.delete(),
        }));
  }

  Future<void> setAvailability(bool available) async {
    // The rules refuse this during the post-donation rest period anyway;
    // checking first gives the UI a clear reason instead of a denied write.
    if (available && onCooldown((await myDonorDoc()).data())) throw const DonorOnCooldownException();
    await act((tx) async {
      tx.update(_db.collection('donors').doc(_uid), {
        'is_available': available,
        // The rest is over. Left in place, its date would switch them on
        // again after they switch themselves off (maybeReactivate).
        if (available) 'reactivation_scheduled_at': FieldValue.delete(),
      });
      tx.update(_db.collection('donors_public').doc(_uid), {
        'is_available': available,
        'updated_at': FieldValue.serverTimestamp(),
      });
    });
  }

  /// The donor ticked every item of the health self-declaration
  /// (HealthDeclarationSheet) — before accepting, or going available for
  /// the first time. Not awaited by callers: offline it lands later.
  Future<void> recordHealthDeclaration() =>
      _db.collection('donors').doc(_uid).update({'health_declared_at': FieldValue.serverTimestamp()});

  /// Opt-in for the ringing urgent-request alert (see UrgentAlertService).
  /// Stored on the private profile so a future Blaze push function can
  /// honour the same preference server-side.
  Future<void> setUrgentAlerts(bool enabled) =>
      act((tx) async => tx.update(_db.collection('donors').doc(_uid), {'urgent_alerts': enabled}));

  /// FCM device token, for the Blaze-era push functions (urgent alerts,
  /// incoming calls, chat). Owner-only doc, so never visible to others.
  Future<void> savePushToken(String token) => _db.collection('donors').doc(_uid).update({
        'fcm_token': token,
        'fcm_token_updated_at': FieldValue.serverTimestamp(),
      });

  /// Client-side stand-in for scheduledReactivation.js — call on profile load.
  Future<void> maybeReactivate() async {
    final snap = await myDonorDoc();
    if (!snap.exists) return;
    final data = snap.data()!;
    if (data['is_available'] == true) return;
    final reactivateAt = data['reactivation_scheduled_at'] as Timestamp?;
    if (reactivateAt == null || reactivateAt.toDate().isAfter(DateTime.now())) return;
    await setAvailability(true);
  }

  /// Whole-collection scan — reads every available donor. Kept for the
  /// admin/preview paths only; user-facing screens use NearbyDonors, whose
  /// cost scales with local density instead of total signups.
  Stream<QuerySnapshot<Map<String, dynamic>>> availableDonorsStream() =>
      _db.collection('donors_public').where('is_available', isEqualTo: true).snapshots();

  /// Real geohash range query (Geoflutterfire-style): scans only the 3x3
  /// grid of cells around ([lat], [lng]) sized to [radiusKm], instead of
  /// every available donor in the collection. Firestore can't OR multiple
  /// range queries together, so this merges up to 9 live per-cell
  /// snapshots streams client-side — still cheap, since each cell only
  /// reads the donors actually inside it. The grid over-covers slightly at
  /// its corners; callers should still apply the real `radiusKm` cutoff via
  /// [distanceKm] before treating a result as "nearby" (see
  /// find_donors_screen.dart).
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> availableDonorsNearbyStream({
    required double lat,
    required double lng,
    double radiusKm = 50,
  }) {
    final precision = _precisionForRadius(lat, radiusKm);
    final cells = _geohashCellsAround(lat, lng, precision);
    return _geohashRangeStream(
      collection: 'donors_public',
      cells: cells,
      extraFilters: (q) => q.where('is_available', isEqualTo: true),
    );
  }

  /// Fans out one live query per geohash cell and combines their latest
  /// results into a single deduped stream (Firestore has no native
  /// multi-range OR query, so this is the client-side merge every
  /// geohash-query library — Geoflutterfire included — does under the hood).
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _geohashRangeStream({
    required String collection,
    required List<String> cells,
    required Query<Map<String, dynamic>> Function(Query<Map<String, dynamic>>) extraFilters,
  }) {
    return mergeCellStreams<QueryDocumentSnapshot<Map<String, dynamic>>>(
      cells: cells,
      idOf: (doc) => doc.id,
      open: (cell) {
        Query<Map<String, dynamic>> q = _db
            .collection(collection)
            .where('geohash', isGreaterThanOrEqualTo: cell)
            .where('geohash', isLessThan: '$cell~');
        return extraFilters(q).answers().map((snap) => snap.docs);
      },
    );
  }

  /// Open requests near a point, newest first — a bounded geohash-cell
  /// query (at most 9 × 60 documents), not every open request in the
  /// country. This is what the donor-facing feeds use: at 1 lakh users a
  /// nationwide listener re-bills every open request to every phone. Needs
  /// the (status, geohash) index.
  ///
  /// A request is kept only within its own [alertRadiusKm] (and within
  /// [radiusKm]), so the feed matches the push a donor would have had.
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> openRequestsNearStream(
    double lat,
    double lng, {
    double radiusKm = kMaxAlertRadiusKm,
  }) {
    final cells = _geohashCellsAround(lat, lng, _precisionForRadius(lat, radiusKm));
    return _geohashRangeStream(
      collection: 'requests',
      cells: cells,
      extraFilters: (q) => q.where('status', isEqualTo: 'open').limit(60),
    ).map((docs) {
      final near = docs.where((d) {
        final r = d.data();
        final rLat = (r['lat'] as num?)?.toDouble();
        final rLng = (r['lng'] as num?)?.toDouble();
        if (rLat == null || rLng == null) return false;
        return distanceKm(lat, lng, rLat, rLng) <= min(radiusKm, alertRadiusKm(r['urgency'] as String?));
      }).toList();
      // A just-created request has no server timestamp yet: newest.
      final pending = DateTime.now().millisecondsSinceEpoch + 60000;
      near.sort((a, b) {
        final ta = (a.data()['created_at'] as Timestamp?)?.millisecondsSinceEpoch ?? pending;
        final tb = (b.data()['created_at'] as Timestamp?)?.millisecondsSinceEpoch ?? pending;
        return tb.compareTo(ta);
      });
      return near;
    });
  }

  /// Every open request, nationwide. Admin/preview use only — user-facing
  /// screens use [openRequestsNearStream].
  Stream<QuerySnapshot<Map<String, dynamic>>> openRequestsStream() => _db
      .collection('requests')
      .where('status', isEqualTo: 'open')
      .orderBy('created_at', descending: true)
      .snapshots();

  Stream<QuerySnapshot<Map<String, dynamic>>> myRequestsStream() => _db
      .collection('requests')
      .where('requester_uid', isEqualTo: _uid)
      .orderBy('created_at', descending: true)
      .answers();

  List<String> compatibleRecipientGroups(String donorBloodGroup) => bloodCompatibility.entries
      .where((e) => e.value.contains(donorBloodGroup))
      .map((e) => e.key)
      .toList();

  /// A fresh id for [createRequest]. A screen keeps one per form so a retry
  /// after a timeout can't raise a second request.
  String newRequestId() => _db.collection('requests').doc().id;

  /// Names identify the people on a request. Phone numbers remain private;
  /// matched users communicate through in-app messages and calls.
  ///
  /// The rules accept exactly these keys, 1 to [kMaxUnits] units, a label of at most
  /// 200 characters and a point inside India; the same limits are checked
  /// here first with a readable message. Sent now or not at all (see [act]).
  Future<String> createRequest({
    required String bloodGroup,
    required int unitsNeeded,
    required String urgency,
    required double lat,
    required double lng,
    required String locationLabel,
    String? requestId,
  }) async {
    if (unitsNeeded < 1 || unitsNeeded > kMaxUnits) throw const InvalidRequestException('One request can ask for 1 or $kMaxUnits units.');
    if (lat < 6 || lat > 38 || lng < 68 || lng > 98) throw const InvalidRequestException('Rakta Bandhan works in India only for now.');
    var label = await _named(locationLabel.trim(), lat, lng);
    // Geocoder addresses can run long; the start is the part that matters.
    if (label.length > 200) label = label.substring(0, 200);
    final ref = _db.collection('requests').doc(requestId);
    try {
      await act((tx) async {
        final requester = (await tx.get(_db.collection('donors').doc(_uid))).data();
        final now = DateTime.now();
        tx.set(ref, {
          'requester_uid': _uid,
          'requester_name': requester?['name'] ?? 'Requester',
          'requester_username': requester?['username'],
          'blood_group': bloodGroup,
          'units_needed': unitsNeeded,
          'urgency': urgency,
          'location_label': label,
          'geohash': encodeGeohash(lat, lng),
          'lat': lat,
          'lng': lng,
          'status': 'open',
          'created_at': FieldValue.serverTimestamp(),
          'expires_at': Timestamp.fromDate(now.add(const Duration(hours: requestExpiryHours))),
          'purge_at': Timestamp.fromDate(now.add(const Duration(days: 365))),
        });
      });
    } on FirebaseException catch (e) {
      // The first try did arrive: the rules don't let a retry write it again.
      if (e.code != 'permission-denied' || !await _exists(ref)) rethrow;
      return ref.id;
    }
    _logEvent('request_created', {'blood_group': bloodGroup, 'urgency': urgency});
    return ref.id;
  }

  /// False too for a document this person may not read, or that never was.
  static Future<bool> _exists(DocumentReference<Map<String, dynamic>> ref) =>
      ref.fresh().then((s) => s.exists, onError: (Object _) => false);

  /// One change, all of it or nothing, within [kActionTimeout].
  /// A transaction never waits in the phone's outbox, where it would go
  /// through hours later; and as the phone repeats a failed one by itself, a
  /// try that starts after the person was told "no connection" stops here.
  Future<T> act<T>(Future<T> Function(Transaction tx) change) {
    final clock = Stopwatch()..start();
    Object? refusal; // what [change] threw; a browser gives back a shapeless copy
    Future<T> attempt() => _db.runTransaction((tx) async {
          refusal = null;
          if (clock.elapsed >= kActionTimeout) throw TimeoutException(null);
          try {
            return await change(tx);
          } catch (e) {
            refusal = e;
            rethrow;
          }
        });
    // The rules also refuse when somebody else was quicker by a moment: a
    // second look finds the right answer.
    return attempt()
        .onError<FirebaseException>((_, _) => attempt(), test: (e) => e.code == 'permission-denied')
        .timeout(kActionTimeout)
        .onError((Object e, stack) => Error.throwWithStackTrace(refusal ?? e, stack));
  }

  /// Report an open request (H5). Same reports inbox as stories and chats.
  Future<void> reportRequest(String requestId, {required String reason}) => SupportService.submit('reports', {
        'reporter_uid': _uid,
        'reason': reason,
        'kind': 'request',
        'request_id': requestId,
        'status': 'new',
        'created_at': FieldValue.serverTimestamp(),
      });

  /// What to tell the person after a failed action: the reason if it is one
  /// they can do something about, else [fallback].
  static String actionError(Object e, String fallback) => switch (e) {
        InvalidRequestException(:final message) => message,
        _ => noAnswer(e) ? kNoConnectionMessage : fallback,
      };

  /// Cancelling twice is fine. Throws [InvalidRequestException] when it is
  /// too late: expired, completed, or already confirmed by one of the two.
  Future<void> cancelRequest(String requestId) => act((tx) async {
        final ref = _db.collection('requests').doc(requestId);
        final request = (await tx.get(ref)).data();
        final status = request?['status'];
        if (status == 'cancelled') return;
        if (status != 'open' && status != 'matched') throw const InvalidRequestException('This request is already closed.');
        if (donationConfirmed(request!)) {
          throw const InvalidRequestException('This donation is already confirmed, so the request can’t be cancelled.');
        }
        tx.update(ref, {'status': 'cancelled', 'cancelled_at': FieldValue.serverTimestamp()});
      });

  /// One of the two has said the donation happened: too late to cancel the
  /// request or give it back.
  static bool donationConfirmed(Map<String, dynamic> request) =>
      request['donor_confirmed_at'] != null || request['requester_confirmed_at'] != null;

  final _expiryTried = <String>{};

  /// Lazy stand-in for the Blaze-only expireOldRequests scheduled function
  /// — call opportunistically wherever a request doc is already being
  /// read (list/detail/tracking screens). A no-op unless it's genuinely
  /// still `open` and past its `expires_at`; safe to call on every doc a
  /// screen renders.
  Future<void> expireIfStale(String requestId, Map<String, dynamic> data) async {
    if (data['status'] != 'open') return;
    final expiresAt = data['expires_at'] as Timestamp?;
    // A minute late, so a clock that is a little fast doesn't waste the try.
    if (expiresAt == null || expiresAt.toDate().add(const Duration(minutes: 1)).isAfter(DateTime.now())) return;
    // Once each: this phone's clock may be far off, and then the server says no.
    if (!_expiryTried.add('$requestId ${expiresAt.seconds}')) return;
    try {
      // A transaction, so a refused one never shows as expired for a moment.
      await act((tx) async => tx.update(_db.collection('requests').doc(requestId), {
            'status': 'expired',
            'expired_at': FieldValue.serverTimestamp(),
          }));
    } catch (_) {
      // Already transitioned by someone else / no longer open — fine.
    }
  }

  /// Donor accepts an open request. A Firestore transaction still
  /// serializes concurrent accepts correctly even without a Cloud
  /// Function — only one donor's write wins; the loser gets
  /// [RequestAlreadyClaimedException]. Accepting twice (a double tap, this
  /// account's other phone, a retry) is one accept.
  /// Also enforces "one active match per donor" transactionally: the
  /// donor's own `active_request_id` is the lock, self-healed here if it
  /// points at a request that's no longer actually active (matched
  /// elsewhere finished/cancelled without this donor's client seeing it).
  Future<void> acceptRequest(String requestId) async {
    try {
      await _accept(requestId);
    } on DonorOnCooldownException {
      // Their last donation may be complete without its rest applied yet.
      completeMyDonationIfConfirmed().ignore();
      rethrow;
    } on FirebaseException catch (e) {
      // Only its two people can read a request that is no longer open.
      final ref = _db.collection('requests').doc(requestId);
      if (e.code != 'permission-denied') rethrow;
      if (!await _exists(ref)) throw const RequestAlreadyClaimedException();
      // Still open, but not for this donor: its requester blocked them.
      throw const InvalidRequestException('You can’t accept this request. Someone else near you may need your help.');
    }
    _logEvent('request_matched', {'request_id': requestId});
  }

  Future<void> _accept(String requestId) => act((tx) async {
      final donorRef = _db.collection('donors').doc(_uid);
      final donorSnap = await tx.get(donorRef);
      if (!donorSnap.exists) throw StateError('No donor profile.');
      final donor = donorSnap.data()!;
      if (onCooldown(donor)) throw const DonorOnCooldownException();

      final activeId = donor['active_request_id'] as String?;
      if (activeId != null && activeId != requestId) {
        final activeSnap = await tx.get(
          _db.collection('requests').doc(activeId),
        );
        final stillActive =
            activeSnap.exists && activeSnap.data()?['status'] == 'matched';
        if (stillActive) throw DonorAlreadyMatchedException(activeId);
        // Completed while this app wasn't looking: its cooldown comes first.
        if (activeSnap.data()?['status'] == 'fulfilled' &&
            activeSnap.data()?['matched_donor_id'] == _uid) {
          throw const DonorOnCooldownException();
        }
      }

      final reqRef = _db.collection('requests').doc(requestId);
      final request = (await tx.get(reqRef)).data();
      if (request?['status'] == 'matched' && request?['matched_donor_id'] == _uid) return;
      if (request?['status'] != 'open') throw const RequestAlreadyClaimedException();
      if (request!['requester_uid'] == _uid) throw const InvalidRequestException('This is your own request.');
      if (!(bloodCompatibility[request['blood_group']]?.contains(donor['blood_group']) ?? false)) {
        throw InvalidRequestException('Your blood group can’t be given to ${request['blood_group']}.');
      }

      tx.update(reqRef, {
        'status': 'matched',
        'matched_donor_id': _uid,
        'matched_donor_name': donor['name'],
        'matched_donor_username': donor['username'],
        'requester_phone': FieldValue.delete(), // Remove legacy values without copying contact details.
        'matched_donor_phone': FieldValue.delete(),
        'matched_at': FieldValue.serverTimestamp(),
        // A request someone else just gave back may still carry their
        // confirmation, block and last message: this match starts without.
        for (final leftover in const ['donor_confirmed_at', 'requester_confirmed_at', 'chat_closed_by', 'chat_closed_at',
            'last_message', 'nudged_donor_at', 'nudged_requester_at'])
          leftover: FieldValue.delete(),
      });
      tx.update(donorRef, {'active_request_id': requestId});
    });

  /// What gives a matched request back to other donors; [by] the 'donor', or
  /// the 'requester' who blocked them (ChatService.block).
  static Map<String, dynamic> backToOthers({required String by}) => {
        'status': 'open',
        'matched_donor_id': null,
        'matched_donor_name': null,
        'matched_donor_username': FieldValue.delete(),
        'requester_phone': FieldValue.delete(),
        'matched_donor_phone': FieldValue.delete(),
        'matched_at': null,
        'released_at': FieldValue.serverTimestamp(),
        'released_by': by,
        'expires_at': Timestamp.fromDate(DateTime.now().add(const Duration(hours: requestExpiryHours))),
      };

  /// The matched donor backs out ("I can't make it"). The request goes
  /// back to `open` with a fresh expiry window so other donors can accept
  /// it, and the donor's lock is freed. Their name/phone come off the doc.
  /// Throws [InvalidRequestException] once either person has confirmed.
  Future<void> releaseMatch(String requestId) async {
    await act((tx) async {
      final reqRef = _db.collection('requests').doc(requestId);
      final reqSnap = await tx.get(reqRef);
      final data = reqSnap.data();
      if (data == null ||
          data['status'] != 'matched' ||
          data['matched_donor_id'] != _uid) {
        return;
      }
      if (donationConfirmed(data)) {
        throw const InvalidRequestException('This donation is already confirmed, so you can’t back out now.');
      }
      tx.update(reqRef, backToOthers(by: 'donor'));
      tx.update(_db.collection('donors').doc(_uid), {
        'active_request_id': null,
      });
    });
    _logEvent('request_released', {'request_id': requestId});
  }

  /// Donation completion is confirmed by BOTH people, and only the second
  /// confirmation completes it (`fulfilled`). Nothing changes for the donor
  /// on a confirmation alone: their 90-day cooldown, availability-off and
  /// donation record are applied once, at completion —
  ///   - here, when the donor's confirmation is the second one;
  ///   - by the `onRequestUpdated` Cloud Function when the requester's is
  ///     (a requester can't write the donor's profile);
  ///   - by [completeMyDonationIfConfirmed] as an in-app fallback.
  /// The donor's `active_request_id` lock is the "apply once" guard: it is
  /// cleared in the same write, and the history record is keyed by the
  /// request id, so no path can double-apply. Returns true if the donation
  /// is now complete. Confirming twice is one confirmation.
  Future<bool> donorConfirmDonation(String requestId) async {
    var closed = false;
    var alreadyConfirmed = false;

    await act((tx) async {
      final reqRef = _db.collection('requests').doc(requestId);
      final req = (await tx.get(reqRef)).data();
      final mine = req?['matched_donor_id'] == _uid;
      alreadyConfirmed = mine && req?['donor_confirmed_at'] != null;
      closed = req?['status'] == 'fulfilled';
      if (alreadyConfirmed) return;
      if (!mine || req?['status'] != 'matched') throw const InvalidRequestException('This request is no longer active.');
      closed = req!['requester_confirmed_at'] != null;
      final donor = closed ? (await tx.get(_db.collection('donors').doc(_uid))).data() : null;
      tx.update(reqRef, {
        'donor_confirmed_at': FieldValue.serverTimestamp(),
        if (closed) 'status': 'fulfilled',
        if (closed) 'fulfilled_at': FieldValue.serverTimestamp(),
      });
      if (closed && donor?['active_request_id'] == requestId) {
        _writeDonorCompletion(tx, _uid, requestId, req, donor!, confirmedBy: 'self');
      }
    });
    if (alreadyConfirmed) return closed;
    if (closed) unawaited(_bumpImpactCounter());
    _logEvent('donation_confirmed', {'request_id': requestId, 'by': 'donor'});
    return closed;
  }

  /// The requester's half: "I received the donation". Completes the request
  /// if the donor already confirmed; the donor's cooldown and record are
  /// then applied by the function / the donor's app (see above).
  Future<bool> requesterConfirmDonation(String requestId) async {
    var closed = false;
    var alreadyConfirmed = false;
    await act((tx) async {
      final reqRef = _db.collection('requests').doc(requestId);
      final req = (await tx.get(reqRef)).data();
      final mine = req?['requester_uid'] == _uid;
      alreadyConfirmed = mine && req?['requester_confirmed_at'] != null;
      closed = req?['status'] == 'fulfilled';
      if (alreadyConfirmed) return;
      if (!mine || req?['status'] != 'matched') throw const InvalidRequestException('This request is no longer active.');
      closed = req!['donor_confirmed_at'] != null;
      tx.update(reqRef, {
        'requester_confirmed_at': FieldValue.serverTimestamp(),
        if (closed) 'status': 'fulfilled',
        if (closed) 'fulfilled_at': FieldValue.serverTimestamp(),
      });
    });
    if (alreadyConfirmed) return closed;
    if (closed) unawaited(_bumpImpactCounter());
    _logEvent('donation_confirmed', {'request_id': requestId, 'by': 'requester'});
    return closed;
  }

  /// Applies the donor's side of a request the requester completed or
  /// cancelled, if the function hasn't already (e.g. functions not deployed,
  /// or offline): a donor still held by a finished match gets no alerts.
  /// Idempotent; cheap no-op when there's nothing to apply. Returns true if
  /// it recorded a donation.
  Future<bool> completeMyDonationIfConfirmed() async {
    final uid = currentUser?.uid;
    if (uid == null) return false;
    final activeId = (await myDonorDoc()).data()?['active_request_id'] as String?;
    if (activeId == null) return false;
    return _db.runTransaction((tx) async {
      final donor = (await tx.get(_db.collection('donors').doc(uid))).data();
      final req = (await tx.get(_db.collection('requests').doc(activeId))).data();
      if (donor?['active_request_id'] != activeId || req == null) return false;
      if (req['status'] == 'cancelled') tx.update(_db.collection('donors').doc(uid), {'active_request_id': null});
      if (req['status'] != 'fulfilled' || req['matched_donor_id'] != uid) return false;
      _writeDonorCompletion(tx, uid, activeId, req, donor!, confirmedBy: 'self');
      return true;
    });
  }

  /// The donor-side effects of a completed donation, inside the caller's
  /// transaction: cooldown, availability off (private + public), lock
  /// released, and one history record keyed by the request id.
  void _writeDonorCompletion(Transaction tx, String donorId, String requestId, Map<String, dynamic> req, Map<String, dynamic> donor,
      {required String confirmedBy, String? verifiedBy}) {
    // The rules refuse a rest that ends too soon, which a phone clock that is
    // days behind would write; these times came from the server.
    final now = [DateTime.now(), for (final k in const ['donor_confirmed_at', 'requester_confirmed_at', 'fulfilled_at']) ?(req[k] as Timestamp?)?.toDate()]
        .reduce((a, b) => a.isAfter(b) ? a : b);
    final reactivateAt = now.add(const Duration(days: donorCooldownDays));
    tx.update(_db.collection('donors').doc(donorId), {
      'last_donation_date': FieldValue.serverTimestamp(),
      'is_available': false,
      'active_request_id': null,
      'reactivation_scheduled_at': Timestamp.fromDate(reactivateAt),
    });
    tx.update(_db.collection('donors_public').doc(donorId), {
      'is_available': false,
      'updated_at': FieldValue.serverTimestamp(),
    });
    tx.set(_db.collection('donation_history').doc(requestId), {
      'donor_id': donorId,
      'request_id': requestId,
      'donation_date': FieldValue.serverTimestamp(),
      'confirmed_by': confirmedBy,
      'verified_by': ?verifiedBy,
      'hospital': req['location_label'] ?? '',
      'blood_group': donor['blood_group'] ?? '', // what they gave, not what the patient has
    });
  }

  /// Public, signed-in-readable donation counter for the Community → Impact
  /// tab. Needed because `requests` can't be queried by `status ==
  /// 'fulfilled'` from a normal user (the rules only expose *open* requests
  /// plus your own, precisely so phone numbers on closed requests stay
  /// private) — so the aggregate is maintained here instead. Rules cap each
  /// write at +1, which is all a real donation can ever be.
  Future<void> _bumpImpactCounter() async {
    final ref = _db.collection('public_stats').doc('impact');
    final monthKey = _currentMonthKey();
    try {
      await _db.runTransaction((tx) async {
        final snap = await tx.get(ref);
        if (!snap.exists) {
          tx.set(ref, {
            'month_key': monthKey,
            'donations_this_month': 1,
            'updated_at': FieldValue.serverTimestamp(),
          });
          return;
        }
        final sameMonth = snap.data()?['month_key'] == monthKey;
        tx.update(ref, {
          'month_key': monthKey,
          'donations_this_month': sameMonth ? (snap.data()?['donations_this_month'] as num? ?? 0).toInt() + 1 : 1,
          'updated_at': FieldValue.serverTimestamp(),
        });
      });
    } catch (_) {
      // A failed counter bump must never fail the donation itself.
    }
  }

  static String _currentMonthKey() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}';
  }

  /// Live "donations this month" for the Community Impact tab.
  Stream<int> impactThisMonthStream() =>
      answered(_db.collection('public_stats').doc('impact').snapshots(includeMetadataChanges: true), (s) => !s.exists && s.metadata.isFromCache).map((snap) {
        if (!snap.exists) return 0;
        final data = snap.data()!;
        if (data['month_key'] != _currentMonthKey()) return 0;
        return (data['donations_this_month'] as num? ?? 0).toInt();
      });

  /// The donor's own donation records — written the moment they confirm
  /// ("I donated"), so the count matches their cooldown and certificate
  /// even while the requester's confirmation is still pending.
  Future<int> myDonationCount() async {
    final snap = await _db.collection('donation_history').where('donor_id', isEqualTo: _uid).count().get();
    return snap.count ?? 0;
  }

  /// Every request this person raised or accepted, any status: what Messages
  /// and the notifications feed are made of.
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> myRequestsInBothRolesStream() {
    final uid = _uid;
    return mergeCellStreams(
      cells: const ['requester_uid', 'matched_donor_id'],
      open: (role) => _db.collection('requests').where(role, isEqualTo: uid).answers().map((s) => s.docs),
      idOf: (doc) => doc.id,
    );
  }

  // ------------------------------------------------------------- Admin
  //
  // No custom-claims roles (that needs the Admin SDK / a Cloud Function).
  // A doc's existence at admins/{uid} is the admin flag; firestore.rules
  // enforces that only an admin can write it, verify/ban a donor, or
  // manage hospitals — these methods don't re-check isAdmin() themselves,
  // the rules do, so a non-admin's write here fails at Firestore, not
  // silently.

  Future<bool> isCurrentUserAdmin() async {
    final user = _auth.currentUser;
    if (user == null) return false;
    final snap = await _db.collection('admins').doc(user.uid).get();
    return snap.exists;
  }

  Future<void> _logAdminAction(String action, String target) =>
      _db.collection('audit_log').add({
        'actor_uid': _uid,
        'action': action,
        'target': target,
        'at': FieldValue.serverTimestamp(),
      });

  /// Verifying also deletes the ID-proof photo: once an admin has checked
  /// it, keeping a copy of someone's ID only adds risk (and storage). The
  /// profile records that it was checked, and when.
  Future<void> adminVerifyDonor(String donorId) async {
    if (kEdgeUrl.isNotEmpty) {
      await _edge.deleteMedia('id_proofs/$donorId/proof.jpg');
    }
    await _db.runTransaction((tx) async {
      tx.delete(_idProofRef(donorId));
      tx.update(_db.collection('donors').doc(donorId), {
        'is_verified': true,
        'has_id_proof': false,
        'id_proof_checked_at': FieldValue.serverTimestamp(),
        'id_proof_base64': FieldValue.delete(),
        'id_proof_content_type': FieldValue.delete(),
      });
      tx.update(_db.collection('donors_public').doc(donorId), {
        'is_verified': true,
        'updated_at': FieldValue.serverTimestamp(),
      });
    });
    await _logAdminAction('verify_donor', donorId);
  }

  Future<void> adminBanDonor(String donorId) async {
    await _db.runTransaction((tx) async {
      tx.update(_db.collection('donors').doc(donorId), {'is_banned': true, 'is_available': false});
      tx.update(_db.collection('donors_public').doc(donorId), {
        'is_available': false,
        'updated_at': FieldValue.serverTimestamp(),
      });
    });
    await _logAdminAction('ban_donor', donorId);
  }

  Future<void> adminUnbanDonor(String donorId) async {
    await _db.collection('donors').doc(donorId).update({'is_banned': false});
    await _logAdminAction('unban_donor', donorId);
  }

  Future<void> adminSetDonorAvailability(String donorId, bool available) async {
    await _db.runTransaction((tx) async {
      tx.update(_db.collection('donors').doc(donorId), {'is_available': available});
      tx.update(_db.collection('donors_public').doc(donorId), {
        'is_available': available,
        'updated_at': FieldValue.serverTimestamp(),
      });
    });
    await _logAdminAction(available ? 'mark_available' : 'mark_unavailable', donorId);
  }

  /// Admin-side counterpart to [markFulfilled] — for when the donation is
  /// confirmed by an admin (e.g. hospital-reported) rather than self-
  /// reported by the donor. Same effects: request -> fulfilled, the
  /// matched donor's 90-day cooldown starts, an immutable history record
  /// is written. Reads the request first (unlike markFulfilled, which
  /// trusts the caller is the matched donor) since the admin isn't
  /// necessarily acting on their own uid.
  Future<void> adminConfirmDonation(String requestId) async {
    late String donorId;

    await _db.runTransaction((tx) async {
      final reqRef = _db.collection('requests').doc(requestId);
      final reqSnap = await tx.get(reqRef);
      if (!reqSnap.exists) throw StateError('Request not found.');
      final req = reqSnap.data()!;
      if (req['status'] != 'matched') throw StateError('Request is not currently matched.');
      donorId = req['matched_donor_id'] as String;
      final donor = (await tx.get(_db.collection('donors').doc(donorId))).data();

      tx.update(reqRef, {
        'status': 'fulfilled',
        'fulfilled_at': FieldValue.serverTimestamp(),
        'fulfilled_by': _uid,
      });
      if (donor?['active_request_id'] == requestId) {
        _writeDonorCompletion(tx, donorId, requestId, req, donor!, confirmedBy: 'admin', verifiedBy: _uid);
      }
    });
    await _bumpImpactCounter();
    await _logAdminAction('confirm_donation', requestId);
    _logEvent('donation_fulfilled', {'request_id': requestId, 'confirmed_by': 'admin'});
  }

  Future<void> adminLogStoryRemoval(String storyId) => _logAdminAction('remove_story', storyId);

  // ------------------------------------------- Admin-managed app content
  //
  // Everything the Community tab, the Testimonials page and the Impact
  // counter show is now a real Firestore collection an admin edits from the
  // console's Content tab — nothing on those screens is hardcoded copy any
  // more. `announcements` and `testimonials` have no user-write path at
  // all (rules: admin-only write, signed-in read), which is what keeps
  // "curated" honest.

  /// Community → What's New. Newest first; read by any signed-in user.
  Stream<QuerySnapshot<Map<String, dynamic>>> announcementsStream() => _db
      .collection('announcements')
      .orderBy('created_at', descending: true)
      .limit(50)
      .answers();

  /// More → Testimonials. Curated, admin-authored quotes.
  Stream<QuerySnapshot<Map<String, dynamic>>> testimonialsStream() => _db
      .collection('testimonials')
      .orderBy('created_at', descending: true)
      .limit(50)
      .answers();

  /// Create (id == null) or edit an announcement. `created_at` is only set
  /// on create so editing a post doesn't jump it back to the top of the feed.
  Future<void> adminSaveAnnouncement({String? id, required String title, required String body}) async {
    final data = {
      'title': title.trim(),
      'body': body.trim(),
      'updated_at': FieldValue.serverTimestamp(),
      'author_uid': _uid,
    };
    if (id == null) {
      final ref = await _db.collection('announcements').add({...data, 'created_at': FieldValue.serverTimestamp()});
      await _logAdminAction('publish_announcement', ref.id);
    } else {
      await _db.collection('announcements').doc(id).update(data);
      await _logAdminAction('edit_announcement', id);
    }
  }

  Future<void> adminDeleteAnnouncement(String id) async {
    await _db.collection('announcements').doc(id).delete();
    await _logAdminAction('delete_announcement', id);
  }

  Future<void> adminSaveTestimonial({
    String? id,
    required String quote,
    required String name,
    required String role,
  }) async {
    final data = {
      'quote': quote.trim(),
      'name': name.trim(),
      'role': role.trim(),
      'updated_at': FieldValue.serverTimestamp(),
      'author_uid': _uid,
    };
    if (id == null) {
      final ref = await _db.collection('testimonials').add({...data, 'created_at': FieldValue.serverTimestamp()});
      await _logAdminAction('publish_testimonial', ref.id);
    } else {
      await _db.collection('testimonials').doc(id).update(data);
      await _logAdminAction('edit_testimonial', id);
    }
  }

  /// A member offers their own testimonial. It goes to a private queue
  /// (`testimonial_submissions`, admin-read only) and appears on the
  /// Testimonials page only after an admin approves it — with the member's
  /// explicit consent to publish it under their name.
  Future<void> submitTestimonial({required String quote, required String role}) async {
    final donor = (await myDonorDoc()).data();
    await act((tx) async => tx.set(_db.collection('testimonial_submissions').doc(), {
          'author_uid': _uid,
          'name': donor?['name'] ?? '',
          'username': donor?['username'],
          'quote': quote.trim(),
          'role': role.trim(),
          'consent_to_publish': true,
          'created_at': FieldValue.serverTimestamp(),
        }));
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> testimonialSubmissionsStream() => _db
      .collection('testimonial_submissions')
      .orderBy('created_at', descending: true)
      .limit(50)
      .snapshots();

  /// Publishes a member's submission as a testimonial and clears it from
  /// the queue, in one batch.
  Future<void> adminApproveTestimonialSubmission(String id, Map<String, dynamic> data) async {
    final batch = _db.batch();
    final ref = _db.collection('testimonials').doc();
    batch.set(ref, {
      'quote': (data['quote'] as String? ?? '').trim(),
      'name': (data['name'] as String? ?? '').trim(),
      'username': data['username'],
      'role': (data['role'] as String? ?? '').trim(),
      'author_uid': data['author_uid'],
      'submitted_by_member': true,
      'created_at': FieldValue.serverTimestamp(),
      'updated_at': FieldValue.serverTimestamp(),
    });
    batch.delete(_db.collection('testimonial_submissions').doc(id));
    await batch.commit();
    await _logAdminAction('approve_testimonial', ref.id);
  }

  Future<void> adminRejectTestimonialSubmission(String id) async {
    await _db.collection('testimonial_submissions').doc(id).delete();
    await _logAdminAction('reject_testimonial', id);
  }

  Future<void> adminDeleteTestimonial(String id) async {
    await _db.collection('testimonials').doc(id).delete();
    await _logAdminAction('delete_testimonial', id);
  }

  /// Overrides the Community Impact figure for the current month. The
  /// +1-only rule that guards a normal donor's bump doesn't apply to an
  /// admin — this is the correction path for a miscount, or for donations
  /// confirmed outside the app.
  Future<void> adminSetImpactCount(int count) async {
    await _db.collection('public_stats').doc('impact').set({
      'month_key': _currentMonthKey(),
      'donations_this_month': count,
      'updated_at': FieldValue.serverTimestamp(),
      'set_by_admin': _uid,
    });
    await _logAdminAction('set_impact_count', '$count');
  }

  /// Triage state for an inbox submission — `new`, `in_progress` or
  /// `resolved`, plus an internal note only admins can read.
  Future<void> adminSetIssueStatus(String id, String status, {String? note}) async {
    await _db.collection('issue_reports').doc(id).update({
      'status': status,
      if (note != null) 'admin_note': note.trim(),
      'handled_by': _uid,
      'handled_at': FieldValue.serverTimestamp(),
    });
    await _logAdminAction('issue_$status', id);
    await SupportService.mirrorStatus(id, status);
  }

  Future<void> adminDeleteIssueReport(String id) async {
    await _db.collection('issue_reports').doc(id).delete();
    await _logAdminAction('delete_issue_report', id);
  }

  Future<void> adminSetPartnershipStatus(String id, String status, {String? note}) async {
    await _db.collection('partnership_inquiries').doc(id).update({
      'status': status,
      if (note != null) 'admin_note': note.trim(),
      'handled_by': _uid,
      'handled_at': FieldValue.serverTimestamp(),
    });
    await _logAdminAction('inquiry_$status', id);
    await SupportService.mirrorStatus(id, status);
  }

  Future<void> adminDeletePartnershipInquiry(String id) async {
    await _db.collection('partnership_inquiries').doc(id).delete();
    await _logAdminAction('delete_partnership_inquiry', id);
  }

  /// Chat/call abuse reports (ChatService.report) — same triage shape as
  /// the other inboxes, but rules give admins update only, never delete;
  /// a report always stays on record.
  Future<void> adminSetReportStatus(String id, String status, {String? note}) async {
    await _db.collection('reports').doc(id).update({
      'status': status,
      if (note != null) 'admin_note': note.trim(),
      'handled_by': _uid,
      'handled_at': FieldValue.serverTimestamp(),
    });
    await _logAdminAction('report_$status', id);
    await SupportService.mirrorStatus(id, status);
  }

  /// Reversible moderation: the Community feed filters hidden stories out
  /// client-side, so an admin can take a post down without destroying it.
  Future<void> adminSetStoryHidden(String id, bool hidden) async {
    await _db.collection('community_stories').doc(id).update({
      'is_hidden': hidden,
      'moderated_by': _uid,
      'moderated_at': FieldValue.serverTimestamp(),
    });
    await _logAdminAction(hidden ? 'hide_story' : 'unhide_story', id);
  }

  Future<void> adminAddHospital(String name, String address) async {
    final ref = await _db.collection('hospitals').add({'name': name, 'address': address});
    await _logAdminAction('add_hospital', ref.id);
  }

  Future<void> adminUpdateHospital(String id, String name, String address) async {
    await _db.collection('hospitals').doc(id).update({'name': name, 'address': address});
    await _logAdminAction('update_hospital', id);
  }

  Future<void> adminDeleteHospital(String id) async {
    await _db.collection('hospitals').doc(id).delete();
    await _logAdminAction('delete_hospital', id);
  }

  /// Removes a donor entirely — for spam signups, duplicates, or a takedown
  /// request. The `onDonorDeleted` function then removes their sign-in
  /// account and what else is stored under it. To lock someone out and keep
  /// the record, ban them instead.
  Future<void> adminDeleteDonor(String donorId) async {
    await deletePhotosAndPosts(donorId);
    await _db.runTransaction((tx) async {
      final profile = _db.collection('donors').doc(donorId);
      final username = (await tx.get(profile)).data()?['username'] as String?;
      if (username != null) {
        final claim = _db.collection('usernames').doc(username);
        if ((await tx.get(claim)).data()?['uid'] == donorId) tx.delete(claim);
      }
      tx.delete(_db.collection('donors_public').doc(donorId));
      tx.delete(profile);
    });
    await _logAdminAction('delete_donor', donorId);
  }

  /// Removes a request outright — spam, duplicate or test postings. Rules
  /// allow this independently of the status-transition checks that gate
  /// `update`, since a delete isn't a transition.
  Future<void> adminDeleteRequest(String requestId) async {
    await _db.collection('requests').doc(requestId).delete();
    await _logAdminAction('delete_request', requestId);
  }

  /// Push to every phone, or to one blood group's donors. Writing the
  /// `broadcasts` doc is the whole API: the onBroadcast Cloud Function
  /// delivers it to the matching FCM topic and stamps the result back.
  /// [audience] is "All donors" or a blood group ("A+").
  Future<void> adminSendBroadcast(String message, String audience, {String title = 'Rakta Bandhan'}) async {
    final group = bloodCompatibility.containsKey(audience) ? audience : null;
    final ref = await _db.collection('broadcasts').add({
      'title': title.trim().isEmpty ? 'Rakta Bandhan' : title.trim(),
      'body': message.trim().length > 300 ? message.trim().substring(0, 300) : message.trim(),
      'blood_group': group,
      'created_by': _uid,
      'created_at': FieldValue.serverTimestamp(),
      'status': 'queued',
    });
    await _logAdminAction('broadcast[${group ?? 'all'}]', ref.id);
  }

  /// Edit the donor's own name / phone. `is_verified` and `is_banned` stay
  /// untouched here — the rules reject an owner write that changes either.
  Future<void> updateProfile({required String name, required String phone}) async {
    await _db.runTransaction((tx) async {
      tx.update(_db.collection('donors').doc(_uid), {'name': name.trim(), 'name_lower': name.trim().toLowerCase(), 'phone': phone.trim()});
      tx.update(_db.collection('donors_public').doc(_uid), {
        'name': firstWordOf(name),
        'updated_at': FieldValue.serverTimestamp(),
      });
    });
  }

  /// Community stories ("Share an experience"). Public to signed-in users,
  /// authored under the poster's own uid; admins can moderate/remove.
  ///
  /// The shared photo helper prepares a JPEG for R2. Deleting a post
  /// removes its photo through the Worker before removing the Firestore doc.
  Future<void> submitCommunityStory({
    required String topic,
    required String body,
    String? bloodGroup,
    String? locationLabel,
    XFile? photo,
  }) async {
    final donor = (await myDonorDoc()).data();
    final dayAgo = DateTime.now().subtract(const Duration(days: 1));
    final mine = await _db.collection('community_stories').where('author_uid', isEqualTo: _uid).fresh();
    if (mine.docs.where((d) => (d.data()['created_at'] as Timestamp?)?.toDate().isAfter(dayAgo) ?? false).length >= kStoriesPerDay) {
      throw FirebaseFunctionsException(code: 'resource-exhausted', message: 'You can share $kStoriesPerDay stories in 24 hours. Please try again later.');
    }
    final ref = _db.collection('community_stories').doc();
    String? imageUrl;
    String? imagePath;
    double? imageAspect;
    if (photo != null) {
      final bytes = await photoForUpload(await photo.readAsBytes());
      imagePath = 'community/$_uid/${newMediaName()}';
      final response = await _edge.request('PUT', '/media/$imagePath', bytes: bytes, contentType: 'image/jpeg');
      imageUrl = (jsonDecode(response.body) as Map<String, dynamic>)['url'] as String?;
      if (imageUrl == null) throw FirebaseFunctionsException(code: 'unavailable', message: 'Photo upload failed.');
      try {
        final image = await decodeImageFromList(bytes);
        if (image.height > 0) imageAspect = image.width / image.height;
        image.dispose();
      } catch (_) {}
    }
    try {
      await act((tx) async => tx.set(ref, {
            'author_uid': _uid,
            // Public identity is the username only — no registered name on posts.
            'author_username': donor?['username'],
            'topic': topic,
            'body': body.trim(),
            'blood_group': bloodGroup,
            'location_label': locationLabel,
            'image_url': ?imageUrl,
            'image_path': ?imagePath,
            'image_aspect': ?imageAspect,
            'created_at': FieldValue.serverTimestamp(),
          }));
    } catch (_) {
      // Maybe only the answer got lost on its way back.
      if (!await _exists(ref)) {
        if (imagePath != null) await _edge.deleteMedia(imagePath).catchError((_) {});
        rethrow;
      }
    }
    _logEvent('story_posted', {'has_photo': photo != null ? 1 : 0});
  }

  static String? storyEditRefusal(Map<String, dynamic>? story, String uid) => story == null
      ? 'This story was deleted.'
      : story['author_uid'] != uid
          ? 'You can only edit your own story.'
          : null;

  /// Saves an author's content; existing visibility choices and photo are kept unless the photo is replaced.
  Future<void> updateCommunityStory(String storyId, {required String topic, required String body, XFile? photo}) async {
    final ref = _db.collection('community_stories').doc(storyId);
    final existing = (await ref.fresh()).data();
    final refusal = storyEditRefusal(existing, _uid);
    if (refusal != null) throw FirebaseFunctionsException(code: 'permission-denied', message: refusal);
    final data = <String, dynamic>{'topic': topic, 'body': body.trim(), 'edited_at': FieldValue.serverTimestamp()};
    String? uploadedPath;
    if (photo != null) {
      final bytes = await photoForUpload(await photo.readAsBytes());
      uploadedPath = 'community/$_uid/${newMediaName()}';
      final response = await _edge.request('PUT', '/media/$uploadedPath', bytes: bytes, contentType: 'image/jpeg');
      data['image_path'] = uploadedPath;
      data['image_url'] = (jsonDecode(response.body) as Map<String, dynamic>)['url'] as String;
      final image = await decodeImageFromList(bytes);
      data['image_aspect'] = image.width / image.height;
      image.dispose();
    }
    try {
      await act((tx) async => tx.update(ref, data));
    } catch (_) {
      if (uploadedPath != null) await _edge.deleteMedia(uploadedPath).catchError((_) {});
      rethrow;
    }
    final oldPath = existing?['image_path'] as String?;
    if (uploadedPath != null && oldPath != null) await _edge.deleteMedia(oldPath).catchError((_) {});
  }

  /// The author removes their own post (the photo goes with it).
  Future<void> deleteMyStory(String storyId) async {
    final ref = _db.collection('community_stories').doc(storyId);
    final path = (await ref.fresh()).data()?['image_path'] as String?;
    if (path != null && kEdgeUrl.isNotEmpty) await _edge.deleteMedia(path);
    await act((tx) async => tx.delete(ref));
  }

  /// Report a community post for review (Apple guideline 1.2 — user
  /// content must be reportable). Admins see it in the reports inbox.
  Future<void> reportStory(String storyId, {required String reason}) => SupportService.submit('reports', {
        'reporter_uid': _uid,
        'reason': reason,
        'kind': 'story',
        'story_id': storyId,
        'status': 'new',
        'created_at': FieldValue.serverTimestamp(),
      });

  /// The neighbourhood name shown on this donor's public listing
  /// ("Adyar, Chennai") — safe to tag on a post.
  Future<String?> myPublicArea() async {
    final area = (await _db.collection('donors_public').doc(_uid).get()).data()?['area'] as String?;
    return (area == null || area.trim().isEmpty) ? null : area.trim();
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> communityStoriesStream() => _db
      .collection('community_stories')
      .orderBy('created_at', descending: true)
      .limit(50)
      .answers();

  /// "Report an issue" (Help & support). One-way — admins read it in the
  /// console, nothing writes back to the reporter.
  Future<void> submitIssueReport({required String reason, String? details}) =>
      SupportService.submit('issue_reports', {
        'reporter_uid': _uid,
        'reason': reason,
        'details': details?.trim() ?? '',
        'created_at': FieldValue.serverTimestamp(),
      });

  /// "Start a conversation" (Partner with us). Same one-way pattern as
  /// submitIssueReport.
  Future<void> submitPartnershipInquiry({
    required String orgName,
    required String contactName,
    required String workEmail,
    required String interest,
    String? message,
  }) =>
      SupportService.submit('partnership_inquiries', {
        'requester_uid': _uid,
        'org_name': orgName.trim(),
        'contact_name': contactName.trim(),
        'work_email': workEmail.trim(),
        'interest': interest,
        'message': message?.trim() ?? '',
        'created_at': FieldValue.serverTimestamp(),
      });

  /// The device's real position, or null — never an invented place.
  ///
  /// High accuracy with a 12 s budget (a cold GPS start routinely needs
  /// more than the old 5 s); if the fix times out, the OS's last known
  /// position is used when there is one. Anything that is *stored* — a
  /// donor's registered area, a request's location, a location shared in
  /// chat — must come from here, a search result, or the map picker.
  Future<Position?> preciseLocation({Duration timeout = const Duration(seconds: 12)}) async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return null;
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) {
        return null;
      }
      try {
        return await _position(timeout);
      } on TimeoutException {
        if (kIsWeb) return null;
        final last = await Geolocator.getLastKnownPosition();
        // Older than this, they may be somewhere else by now.
        return last != null && DateTime.now().difference(last.timestamp).inMinutes < 10 ? last : null;
      }
    } catch (_) {
      return null;
    }
  }

  static const _plainGpsKey = 'rb_plain_gps';

  /// With Wi-Fi off, Google's location service asks to switch more on ("turn
  /// on device location") each time. After one "No thanks", also one that
  /// comes when [timeout] is over, the phone's own location service is used,
  /// which works with GPS alone and never asks.
  Future<Position> _position(Duration timeout) async {
    final prefs = await SharedPreferences.getInstance();
    final plain = AndroidSettings(accuracy: LocationAccuracy.high, timeLimit: timeout, forceLocationManager: true);
    if (prefs.getBool(_plainGpsKey) ?? false) return Geolocator.getCurrentPosition(locationSettings: plain);
    final asked = Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(accuracy: LocationAccuracy.high, timeLimit: timeout + const Duration(minutes: 1)));
    asked.then<void>((_) {}, onError: (Object e) async {
      if (e is LocationServiceDisabledException) await prefs.setBool(_plainGpsKey, true);
    }).ignore();
    try {
      return await asked.timeout(timeout);
    } on LocationServiceDisabledException {
      return Geolocator.getCurrentPosition(locationSettings: plain);
    }
  }

  /// Where a map opens when the phone's own location is off or not found: the
  /// area this person registered with, else Chennai (kDefaultCity). To look
  /// at only: never store it as where someone is (see [preciseLocation]).
  Future<({double lat, double lng})> homePoint() async {
    try {
      // The phone's own copy, which is there at once with or without internet.
      final me = (await _db.collection('donors').doc(_uid).get(const GetOptions(source: Source.cache))).data();
      if (me case {'lat': final num lat, 'lng': final num lng}) return (lat: lat.toDouble(), lng: lng.toDouble());
    } catch (_) {
      // No profile yet.
    }
    return kDefaultCity;
  }

  /// Address lookups are a nicety — never let a slow geocoding server hold
  /// up registration or a request (callers fall back to no label).
  static const _geocodeTimeout = Duration(seconds: 8);

  Uri _geocodeUri(String path, Map<String, String> params) => kLocationIqKey.isEmpty
      ? Uri.https('nominatim.openstreetmap.org', path, params)
      : Uri.https('us1.locationiq.com', '/v1$path', {...params, 'key': kLocationIqKey});

  /// Address search (LocationIQ with a key, else public Nominatim), limited
  /// to India and biased towards [near] when given — so "City Hospital"
  /// means the one in your city. Returns {label, lat, lng}.
  Future<List<Map<String, dynamic>>> searchAddress(String query, {({double lat, double lng})? near}) async {
    if (query.trim().length < 3) return [];
    try {
      final params = <String, String>{
        'q': query,
        'format': 'json',
        'limit': '6',
        'addressdetails': '1',
        'countrycodes': kGeocodeCountryCodes,
      };
      if (near != null) {
        // ~50 km box around the user; results inside rank first, but
        // anything in India can still match ("bounded" is not set).
        const d = 0.45;
        params['viewbox'] = '${near.lng - d},${near.lat + d},${near.lng + d},${near.lat - d}';
      }
      final response = await http.get(_geocodeUri('/search', params), headers: {'User-Agent': 'RaktaBandhan/1.0'}).timeout(_geocodeTimeout);
      if (response.statusCode != 200) return [];
      final List results = jsonDecode(response.body);
      return results
          .map((r) => {
                'label': r['display_name'] as String,
                'lat': double.parse(r['lat'].toString()),
                'lng': double.parse(r['lon'].toString()),
              })
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// The name to save for a place. Where the address couldn't be looked up
  /// (no internet just then) this is the second try: "Current location" says
  /// nothing to anybody else, or later.
  Future<String> _named(String label, double lat, double lng) async =>
      label != kCurrentLocation && label != kPinnedLocation ? label : await reverseGeocode(lat, lng).timeout(const Duration(seconds: 3), onTimeout: () => null) ?? kPinnedLocation;

  /// Reverse geocoding — turns a GPS fix or a dropped pin into a readable
  /// address. Returns null if the lookup fails (callers show coordinates or
  /// a generic label instead).
  Future<String?> reverseGeocode(double lat, double lng) async {
    try {
      final response = await http.get(
        _geocodeUri('/reverse', {'lat': lat.toString(), 'lon': lng.toString(), 'format': 'json', 'zoom': '18'}),
        headers: {'User-Agent': 'RaktaBandhan/1.0'},
      ).timeout(_geocodeTimeout);
      if (response.statusCode != 200) return null;
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      return body['display_name'] as String?;
    } catch (_) {
      return null;
    }
  }

  /// Neighbourhood + city ("Adyar, Chennai") for a point — what other
  /// people are shown instead of coordinates or a street address.
  Future<String?> reverseGeocodeArea(double lat, double lng) async {
    try {
      final response = await http.get(
        _geocodeUri('/reverse', {
          'lat': lat.toString(),
          'lon': lng.toString(),
          'format': 'json',
          'zoom': '14',
          'addressdetails': '1',
        }),
        headers: {'User-Agent': 'RaktaBandhan/1.0'},
      ).timeout(_geocodeTimeout);
      if (response.statusCode != 200) return null;
      final address = (jsonDecode(response.body) as Map<String, dynamic>)['address'] as Map<String, dynamic>?;
      if (address == null) return null;
      return areaFromAddress(address);
    } catch (_) {
      return null;
    }
  }

  /// Picks the most useful locality + city pair out of a Nominatim /
  /// LocationIQ `address` object.
  static String? areaFromAddress(Map<String, dynamic> address) {
    String? first(List<String> keys) {
      for (final k in keys) {
        final v = (address[k] as String?)?.trim();
        if (v != null && v.isNotEmpty) return v;
      }
      return null;
    }

    final local = first(['suburb', 'neighbourhood', 'quarter', 'village', 'hamlet', 'residential', 'city_district']);
    final city = first(['city', 'town', 'municipality', 'county', 'state_district', 'state']);
    final parts = [?_tidyPlace(local), if (city != null && city != local) ?_tidyPlace(city)];
    return parts.isEmpty ? null : parts.join(', ');
  }

  /// Drops administrative noise from OSM names: "Zone 5 Royapuram" →
  /// "Royapuram", "Chennai Corporation" → "Chennai", "Ward 58" → null.
  static String? _tidyPlace(String? name) {
    if (name == null) return null;
    var t = name
        .replaceAll(RegExp(r'^(Zone|Ward|Division)\s*\d+\s*', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s+(Municipal\s+)?Corporation$', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s+(District|Taluk)$', caseSensitive: false), '')
        .trim();
    if (RegExp(r'^(Zone|Ward)\s*\d*$', caseSensitive: false).hasMatch(t)) t = '';
    return t.isEmpty ? null : t;
  }

  /// Short display form of a stored free-text address: the first two
  /// comma-separated parts ("Apollo Hospital, Greams Road"), so cards never
  /// show a raw coordinate or a six-line Nominatim string.
  static String shortPlace(String? label, {String fallback = 'Location shared'}) {
    final text = label?.trim() ?? '';
    if (text.isEmpty || RegExp(r'^-?\d+(\.\d+)?\s*,\s*-?\d+(\.\d+)?$').hasMatch(text)) return fallback;
    final parts = text.split(',').map((p) => p.trim()).where((p) => p.isNotEmpty && !RegExp(r'^\d+$').hasMatch(p)).toList();
    return parts.take(2).join(', ');
  }

}
