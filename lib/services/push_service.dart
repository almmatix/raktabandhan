import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:shared_preferences/shared_preferences.dart';

import 'backend.dart';
import 'call_service.dart';
import 'native_call.dart';

/// Push kinds sent by functions/src/index.ts (`data.type`).
abstract final class PushType {
  static const chat = 'chat';
  static const call = 'call';
  static const callEnded = 'call_ended';
  static const request = 'request';
  static const urgentRequest = 'urgent_request';
  static const broadcast = 'broadcast';
  static const supportReply = 'support_reply';
}

/// What a notification tap should open. Screens are resolved by the
/// signed-in shell (MainNavigationScreen), which knows the routes.
@immutable
class PushTarget {
  final String type;
  final String? requestId;

  /// A message to everyone: there is no page with it, so a tap shows the text.
  final String title;
  final String text;
  const PushTarget(this.type, this.requestId, {this.title = '', this.text = ''});
}

/// A push that arrived while the app was on screen, shown as an in-app
/// banner (LiveEventsHost) instead of a system notification.
@immutable
class ForegroundNotice {
  final String title;
  final String body;
  final PushTarget target;
  const ForegroundNotice(this.title, this.body, this.target);
}

bool get _pushSupported =>
    !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

/// Runs in a background isolate when a data message arrives while the app
/// is in the background or closed. Only calls need work here — every other
/// push carries a `notification` block that the OS shows by itself.
@pragma('vm:entry-point')
Future<void> firebaseBackgroundMessageHandler(RemoteMessage message) async {
  final call = IncomingCall.fromPush(message.data);
  if (call == null) return;
  if (message.data['type'] == PushType.callEnded) return _stopRinging(call, message.data['status']);
  if (message.data['type'] != PushType.call || await CallService.inApp(call)) return;
  // A fresh alert rings at once and is checked after. A late one (this phone
  // was offline or asleep, or its clock is wrong) is checked first: that call
  // may be over.
  final late = DateTime.now().difference(message.sentTime ?? DateTime.now()).abs() > const Duration(seconds: 10);
  if (!late) await NativeCall.ring(call);
  await initFirebase();
  if (!await CallService.instance.isRinging(call)) {
    await _stopRinging(call);
  } else if (late) {
    await NativeCall.ring(call);
  }
}

/// The server says a call stopped ringing, sometimes late. Once it is answered
/// on this phone, the app has it and ends it itself: it may even have moved on
/// to a newer call of the same person (ActiveCall._join).
Future<void> _stopRinging(IncomingCall call, [Object? status]) async {
  if (await NativeCall.answeredHere(call.nativeId) && (status == 'accepted' || await CallService.inApp(call))) return;
  await NativeCall.end(call.nativeId);
}

/// Everything push: permission, the device token, topic subscriptions, and
/// routing a tapped notification.
class PushService with WidgetsBindingObserver {
  PushService._();
  static final PushService instance = PushService._();

  /// Phones only: web and desktop builds have no push.
  static bool get supported => _pushSupported;
  static const _refusedKey = 'rb_push_refused';
  static const _topicKey = 'rb_push_topic';
  static const _staleKey = 'rb_push_stale';

  final _taps = StreamController<PushTarget>.broadcast();
  final _notices = StreamController<ForegroundNotice>.broadcast();
  PushTarget? _pendingTap;
  StreamSubscription<String>? _tokenSub;
  // Set by the signed-in shell's first registerDevice, cleared on sign-out:
  // only then does coming back to the foreground re-register.
  bool _registered = false;
  Future<void>? _registering;

  /// Notification taps. A tap that launched the app is held until the
  /// signed-in shell asks for it with [takePendingTap].
  Stream<PushTarget> get taps => _taps.stream;
  Stream<ForegroundNotice> get foregroundNotices => _notices.stream;

  PushTarget? takePendingTap() {
    final t = _pendingTap;
    _pendingTap = null;
    return t;
  }

  /// Once, from main() after Firebase.initializeApp.
  Future<void> init() async {
    if (!_pushSupported) return;
    WidgetsBinding.instance.addObserver(this);
    FirebaseMessaging.onBackgroundMessage(firebaseBackgroundMessageHandler);
    FirebaseMessaging.onMessage.listen(_onForeground);
    FirebaseMessaging.onMessageOpenedApp.listen((m) => _emitTap(_targetOf(m.data)));
    try {
      final initial = await FirebaseMessaging.instance.getInitialMessage();
      if (initial != null) _pendingTap = _targetOf(initial.data);
    } catch (_) {}
    _forgetIfStale().ignore();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (_registered && Backend.instance.currentUser != null) {
      registerDevice();
    } else {
      _forgetIfStale().ignore();
    }
  }

  /// Whether this phone allows notifications. Null where there is no push.
  Future<bool?> notificationsAllowed() async {
    if (!_pushSupported) return null;
    try {
      return _allowed((await FirebaseMessaging.instance.getNotificationSettings()).authorizationStatus);
    } catch (_) {
      return null;
    }
  }

  /// The system notification prompt: TurnOnAlertsScreen, the urgent-alert
  /// opt-in and the "Turn on notifications" cards. A refusal is remembered,
  /// because once refused a phone stops showing its dialog and the cards
  /// offer "Open settings" instead ([refusedBefore]).
  Future<bool> requestPermission() async {
    if (!_pushSupported) return false;
    try {
      final settings = await FirebaseMessaging.instance.requestPermission(alert: true, sound: true, badge: true);
      final allowed = _allowed(settings.authorizationStatus);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_refusedKey, !allowed);
      if (allowed && Backend.instance.currentUser != null) unawaited(registerDevice());
      return allowed;
    } catch (_) {
      return false;
    }
  }

  Future<bool> refusedBefore() async {
    try {
      return (await SharedPreferences.getInstance()).getBool(_refusedKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  static bool _allowed(AuthorizationStatus s) => s == AuthorizationStatus.authorized || s == AuthorizationStatus.provisional;

  /// The signed-in shell calls this on every start, and it runs again each
  /// time the app comes back to the foreground: this phone's token goes on
  /// the profile (only when it holds a different one: another phone, or a
  /// token the server dropped), plus the broadcast topics. It never prompts;
  /// that is [requestPermission]'s job. Token and topics are separate tries,
  /// so one failing never skips the other.
  Future<void> registerDevice() {
    if (!_pushSupported) return Future.value();
    _registered = true;
    return _registering ??= _register().whenComplete(() => _registering = null);
  }

  Future<void> _register() async {
    final messaging = FirebaseMessaging.instance;
    String? bloodGroup;
    try {
      await _forgetIfStale();
      final profile = (await Backend.instance.myDonorDoc()).data();
      bloodGroup = profile?['blood_group'] as String?;
      final token = await messaging.getToken();
      if (profile != null && token != null && profile['fcm_token'] != token) await Backend.instance.savePushToken(token);
      _tokenSub ??= messaging.onTokenRefresh.listen((_) {
        if (_registered) registerDevice();
      });
    } catch (_) {
      // Offline or signed out: the next start or resume tries again.
    }
    try {
      await messaging.subscribeToTopic('all');
      // Unknown group (profile unreadable): leave the current topic alone.
      final groupTopic = bloodGroup == null ? null : bloodGroupTopic(bloodGroup);
      final prefs = await SharedPreferences.getInstance();
      final before = prefs.getString(_topicKey);
      if (groupTopic != null) {
        if (before != null && before != groupTopic) await messaging.unsubscribeFromTopic(before);
        await messaging.subscribeToTopic(groupTopic);
        await prefs.setString(_topicKey, groupTopic);
      }
    } catch (_) {
      // Push is best effort — the in-app listeners still work.
    }
  }

  /// On sign-out and account deletion: this phone stops receiving pushes
  /// meant for that account. Without internet that has to wait, so it is
  /// remembered, and the next person can't register before it is done
  /// ([_forgetIfStale]): they must never get the last person's alerts.
  /// The profile keeps the dead token until the server's next push finds out:
  /// it may already hold the token of this person's new phone.
  Future<void> unregisterDevice() async {
    if (!_pushSupported) return;
    _registered = false;
    try {
      await (await SharedPreferences.getInstance()).setBool(_staleKey, true);
      await _forgetToken().timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  /// The last person on this phone signed out without internet.
  Future<void> _forgetIfStale() async {
    if ((await SharedPreferences.getInstance()).getBool(_staleKey) ?? false) await _forgetToken();
  }

  Future<void>? _forgetting;

  /// A deleted token takes its pushes with it, wherever it is still saved.
  /// One at a time: a slow second one would delete the next person's token.
  Future<void> _forgetToken() => _forgetting ??= _deleteToken().whenComplete(() => _forgetting = null);

  Future<void> _deleteToken() async {
    final messaging = FirebaseMessaging.instance;
    final prefs = await SharedPreferences.getInstance();
    await messaging.deleteToken();
    await prefs.remove(_staleKey);
    final group = prefs.getString(_topicKey);
    await prefs.remove(_topicKey);
    await messaging.unsubscribeFromTopic('all');
    if (group != null) await messaging.unsubscribeFromTopic(group);
  }

  /// "A+" → "bg_Apos" — must match bloodGroupTopic in functions/src/geo.ts.
  static String bloodGroupTopic(String group) => 'bg_${group.replaceAll('+', 'pos').replaceAll('-', 'neg')}';

  void _onForeground(RemoteMessage message) {
    final data = message.data;
    final type = data['type'] as String?;
    if (type == PushType.callEnded) {
      // The ringing page may still be up from before the app was opened.
      final call = IncomingCall.fromPush(data);
      if (call != null) _stopRinging(call, data['status']);
      return;
    }
    // Calls and chats already surface in-app through their live Firestore
    // listeners (LiveEventsHost) — don't double up.
    if (type == PushType.call || type == PushType.chat) return;
    final title = message.notification?.title ?? data['title'] as String? ?? 'Rakta Bandhan';
    final body = message.notification?.body ?? data['body'] as String? ?? '';
    _notices.add(ForegroundNotice(title, body, _targetOf(data)));
  }

  void _emitTap(PushTarget target) {
    if (_taps.hasListener) {
      _taps.add(target);
    } else {
      _pendingTap = target;
    }
  }

  static PushTarget _targetOf(Map<String, dynamic> data) =>
      PushTarget(data['type'] as String? ?? PushType.broadcast, data['requestId'] as String?, title: data['title'] as String? ?? '', text: data['body'] as String? ?? '');
}
