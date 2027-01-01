import 'dart:async';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_callkit_incoming/entities/entities.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';

import 'backend.dart';
import 'call_service.dart';

/// A button on the phone's own call pages, or 45 seconds without an answer,
/// while no screen of the app is there to hear it: tell the other person.
@pragma('vm:entry-point')
Future<void> callkitBackgroundHandler(CallEvent event) async {
  final status = switch (event) {
    CallEventActionCallDecline() => 'declined',
    CallEventActionCallTimeout() => 'missed',
    CallEventActionCallEnded() => 'ended', // the app was swiped away mid-call
    _ => null,
  };
  final call = IncomingCall.fromNativeId(NativeCall._idOf(event));
  if (status == null || call == null) return;
  try {
    await initFirebase();
    await CallService.instance.close(call, status).timeout(kActionTimeout);
  } catch (_) {
    // Signed out or offline: the caller's own 45 seconds cover it.
  }
}

/// The Android side of an in-app call: the ringing page while the app is
/// closed, in the background or behind the lock screen; the "ongoing call"
/// notification that keeps the microphone on after the app leaves the
/// screen; and what only MainActivity can do ([show], [unlock], [alive]).
/// Everything here is a no-op on iPhone, web and desktop.
abstract final class NativeCall {
  /// The other end is MainActivity.kt.
  static const _activity = MethodChannel('rakta_bandhan/calls');
  static bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static final _answered = StreamController<IncomingCall>.broadcast();
  static IncomingCall? _pending;
  static String? _lastAnswered;

  /// Native calls this app closed itself. The plugin reports those as
  /// "declined" or "ended" too, and a call moved to the in-app ringing
  /// screen must not be declined by that.
  static final _closedHere = <String>{};

  /// Those the phone has yet to report as ended.
  static final _ending = <String, Completer<void>>{};

  /// The last thing asked of Android's call list, while it is still at it, and
  /// the call that waits to be started.
  static Future<void>? _last;
  static String? _waiting;

  /// One at a time, in the order asked: Android can't end a call it is still
  /// opening, and asked for the next while it still has the last, it puts "end
  /// your other call?" over our page. [ask] says whether it asked anything; the
  /// next one then waits until the phone has call [id], or has let go of it.
  static Future<void> _inTurn(String id, {required bool there, required Future<bool> Function() ask}) {
    final before = _last;
    late final Future<void> mine;
    return _last = mine = () async {
      await before;
      if (await ask()) {
        // Some phones never take an app's call: don't wait for good.
        for (var i = 0; i < 20 && await alive(id) != there; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
      if (identical(_last, mine)) _last = null;
    }();
  }

  /// Calls answered on the native ringing page while the app was running.
  static Stream<IncomingCall> get answered => _answered.stream;

  /// One answered before anyone listened to [answered].
  static IncomingCall? takePending() {
    final call = _pending;
    _pending = null;
    return call;
  }

  /// Once, from main(). Returns the call whose Answer button opened the app.
  static Future<IncomingCall?> init() async {
    if (!supported) return null;
    _activity.setMethodCallHandler((call) async {
      if (call.method == 'answered') _onAnswered(_answeredBy(call.arguments));
    });
    FlutterCallkitIncoming.onEvent.listen(_onEvent, onError: (_) {});
    IncomingCall? opening;
    try {
      opening = _answeredBy(await _activity.invokeMethod<Map<Object?, Object?>>('takeAnswered'))
          ?? takePending(); // restored by Android: the answer came as a message instead
      _lastAnswered = opening?.nativeId;
      // Left behind when the phone died or the app was killed mid-call.
      for (final saved in await FlutterCallkitIncoming.activeCalls()) {
        if (saved.isAccepted && saved.id != opening?.nativeId) unawaited(end(saved.id));
      }
    } catch (_) {}
    return opening;
  }

  static IncomingCall? _answeredBy(Object? data) =>
      data is Map ? IncomingCall.fromNativeId(data['id'] as String?, callerName: data['name'] as String?) : null;

  /// Both the plugin and MainActivity report an answer; the first one counts.
  static void _onAnswered(IncomingCall? call) {
    if (call == null || call.nativeId == _lastAnswered) return;
    _lastAnswered = call.nativeId;
    if (_answered.hasListener) {
      _answered.add(call);
    } else {
      _pending = call;
    }
  }

  static String? _idOf(CallEvent? event) => switch (event) {
        CallEventActionCallAccept(:final callKitParams) => callKitParams.id,
        CallEventActionCallDecline(:final callKitParams) => callKitParams.id,
        CallEventActionCallEnded(:final callKitParams) => callKitParams.id,
        CallEventActionCallTimeout(:final id) => id,
        CallEventActionCallToggleHold(:final id) => id,
        _ => null,
      };

  static void _onEvent(CallEvent? event) {
    final id = _idOf(event);
    if (event is CallEventActionCallEnded) _ending.remove(id)?.complete();
    if (id == null || _closedHere.contains(id)) return;
    final ringing = IncomingCall.fromNativeId(id);
    final live = CallService.instance.active;
    switch (event) {
      case CallEventActionCallAccept(:final callKitParams):
        _onAnswered(IncomingCall.fromNativeId(id, callerName: callKitParams.nameCaller));
      case CallEventActionCallDecline():
        if (ringing != null) CallService.instance.close(ringing, 'declined');
      case CallEventActionCallTimeout():
        if (ringing != null) CallService.instance.close(ringing, 'missed');
      case CallEventActionCallEnded(): // "Hang up" on the ongoing-call notification
        if (live?.nativeId == id) live!.hangUp();
      case CallEventActionCallToggleHold(:final isOnHold): // a normal phone call took over, or gave back
        if (live?.nativeId == id) live!.setOnHold(isOnHold);
      default:
        break;
    }
  }

  static CallKitParams _params(String id, String name, {required String line}) => CallKitParams(
        id: id,
        nameCaller: name,
        avatar: 'assets/branding/app-icon-1024.png',
        appName: 'Rakta Bandhan',
        handle: line,
        type: 0,
        duration: callRingTimeout.inMilliseconds,
        // The server's "Missed call" notification says it once, on every phone.
        missedCallNotification: const NotificationParams(showNotification: false),
        callingNotification: const NotificationParams(subtitle: 'Voice call'), // else "Calling…" while they talk
        android: const AndroidParams(
          isCustomNotification: true,
          isShowLogo: false,
          ringtonePath: 'system_ringtone_default',
          backgroundColor: '#7F1D1D',
          actionColor: '#16A34A',
          textColor: '#FFFFFF',
          incomingCallNotificationChannelName: 'Incoming calls',
          missedCallNotificationChannelName: 'Missed calls',
          isShowCallID: true, // the line under the name
          textAccept: 'Answer',
          textDecline: 'Decline',
        ),
      );

  /// Rings: full screen on a locked phone, a banner with Answer and Decline
  /// on an unlocked one. The app as it leaves the screen and the push may ask
  /// in the same second: the first one rings, or Android would keep the
  /// other's call in its list for good.
  static Future<void> ring(IncomingCall call) async {
    if (!supported) return;
    _closedHere.remove(call.nativeId); // it may have been ringing in the app until now
    if (!IsolateNameServer.registerPortWithName(Isolate.current.controlPort, _ringing(call.nativeId))) return;
    await FlutterCallkitIncoming.showCallkitIncoming(_params(call.nativeId, call.callerName, line: 'Rakta Bandhan voice call'));
    await _hearButtons();
  }

  /// Known to the app and to the push helper alike, unlike a field in here.
  static String _ringing(String id) => 'rakta_bandhan_ringing/$id';

  /// Once in every process that shows a call page: a push starts a new one,
  /// and without this its Decline button would tell nobody.
  static Future<void> _hearButtons() => _quietly(() => FlutterCallkitIncoming.onBackgroundMessage(callkitBackgroundHandler));

  /// The "ongoing call" notification for a call placed or answered inside
  /// the app. Once per call, as soon as the microphone is open: Android only
  /// then lets it stay on in the background.
  static Future<void> start(String id, String name) async {
    if (!supported) return;
    _waiting = id;
    // It rang outside the app until now: the end of that is not a "Hang up".
    await _ending[id]?.future.timeout(const Duration(seconds: 1), onTimeout: () {});
    await _inTurn(id, there: true, ask: () async {
      if (_waiting != id) return false; // hung up meanwhile
      _waiting = null;
      _closedHere.remove(id); // its "Hang up" counts from now on
      await _quietly(() => FlutterCallkitIncoming.startCall(_params(id, name, line: 'Voice call in progress')));
      await _hearButtons();
      return true;
    });
  }

  /// Both people can hear each other: the notification starts its clock.
  static Future<void> connected(String id) => _quietly(() => FlutterCallkitIncoming.setCallConnected(id));

  /// Stops the ringing or the "ongoing call" notification of one call. If
  /// Android was still opening them the plugin ignores that, so it is told
  /// again; never otherwise, because the app may be answering by then.
  static Future<void> end(String id) async {
    if (!supported) return;
    _closedHere.add(id);
    IsolateNameServer.removePortNameMapping(_ringing(id));
    if (_waiting == id) _waiting = null;
    final ending = _ending[id] = Completer<void>();
    var open = false;
    await _inTurn(id, there: false, ask: () async {
      open = await _find(id) != null;
      await _quietly(() => FlutterCallkitIncoming.endCall(id));
      if (!open && !ending.isCompleted) ending.complete();
      return true;
    });
    if (open) return; // the phone reports it ended
    await Future<void>.delayed(const Duration(seconds: 1));
    if (_closedHere.contains(id)) await _quietly(() => FlutterCallkitIncoming.endCall(id));
  }

  static Future<bool> answeredHere(String id) async => (await _find(id))?.isAccepted ?? false;

  static Future<CallKitParams?> _find(String id) async {
    try {
      return (await FlutterCallkitIncoming.activeCalls()).where((c) => c.id == id).firstOrNull;
    } catch (_) {
      return null;
    }
  }

  /// [live]: a call is on, so swiping the app away must hang it up.
  /// [onScreen]: the call is what the user sees, so it stays visible over the
  /// lock screen, and nothing else of the app does. [near]: the screen goes
  /// dark at the ear. [tone]: 'ringback' or 'busy'.
  static Future<void> show({required bool live, bool onScreen = false, bool near = false, String? tone}) =>
      _quietly(() => _activity.invokeMethod('state', {'live': live, 'onScreen': onScreen, 'near': near, 'tone': tone}));

  /// Takes the call off hold by hand. Android 14 doesn't do it, nor tell
  /// us, once this person has hung up the other call themselves.
  static Future<void> resume(String id) => _quietly(() => _activity.invokeMethod('resume', id));

  /// While it rings inside the app.
  static Future<void> vibrate(bool on) => _quietly(() => _activity.invokeMethod('vibrate', on));

  /// Whether a call rings inside the app. Not on a locked phone, not even while
  /// the last call's page is still leaving the screen.
  static Future<bool> inFront() async => await _ask<bool>('inFront') ?? true;

  /// True once the phone is unlocked; asks for the PIN if it isn't.
  static Future<bool> unlock() async => await _ask<bool>('unlock') ?? true;

  /// False when the phone has no such call: never registered, or ended by a
  /// headset, a car, or a normal call that replaced it.
  static Future<bool> alive(String id) async => await _ask<bool>('alive', id) ?? false;

  /// Whether "Take a photo" has an app to open (pickPhoto asks).
  static Future<bool> hasCamera() async => await _ask<bool>('hasCamera') ?? true;

  /// What would stop this phone from ringing or being heard; null when it
  /// can't be told.
  static Future<({bool mic, bool restricted, String maker})?> health() async {
    final h = await _ask<Map<Object?, Object?>>('health');
    if (h == null) return null;
    return (mic: h['mic'] == true, restricted: h['restricted'] == true, maker: h['maker'] as String? ?? '');
  }

  /// Android 14+ lets people (and Play) withhold the full-screen ringing page.
  static Future<bool> fullScreenAllowed() async {
    if (!supported) return true;
    try {
      return await FlutterCallkitIncoming.canUseFullScreenIntent();
    } catch (_) {
      return true;
    }
  }

  /// Opens the phone's own page for it.
  static Future<void> askFullScreen() => _quietly(FlutterCallkitIncoming.requestFullIntentPermission);

  static Future<T?> _ask<T>(String method, [Object? arguments]) async {
    if (!supported) return null;
    try {
      return await _activity.invokeMethod<T>(method, arguments);
    } catch (_) {
      return null;
    }
  }

  static Future<void> _quietly(Future<void> Function() action) async {
    if (!supported) return;
    try {
      await action();
    } catch (_) {}
  }
}
