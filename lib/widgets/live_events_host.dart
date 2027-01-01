import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../legal/legal_config.dart';
import '../screens/call_screen.dart';
import '../screens/chat_screen.dart';
import '../screens/entry_route.dart';
import '../screens/login_screen.dart';
import '../screens/my_reports_screen.dart';
import '../screens/match_contact_screen.dart';
import '../screens/request_detail_screen.dart';
import '../screens/tracking_screen.dart';
import '../screens/urgent_alert_screen.dart';
import '../services/alert_sound.dart';
import '../services/backend.dart';
import '../services/call_service.dart';
import '../services/chat_service.dart';
import '../services/native_call.dart';
import '../services/push_service.dart';
import '../services/urgent_alert_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_text_styles.dart';
import 'message_banner.dart';
import 'rb_ui.dart';

/// Mounted once inside the signed-in tab shell. Listens for what must reach
/// the user whatever screen is up:
/// - an incoming in-app call → full-screen ringing route;
/// - an opted-in urgent request → full-screen alert route;
/// - a new chat message → a top banner (unless that chat is already open);
/// - a push that arrives while the app is open → a top banner;
/// - a tapped notification, or a call answered on the phone's own ringing
///   page → the right screen;
/// - the account suspended, deleted or signed out by the server → the
///   sign-in screen, saying why.
/// Calls always win: an urgent alert never covers a call, and is skipped
/// while one is ringing or live; a banner waits until the call is over.
/// A call rings in one place at a time: here while the app is on the screen of
/// an unlocked phone, on the phone's own ringing page (NativeCall) otherwise.
class LiveEventsHost extends StatefulWidget {
  final Widget child;
  const LiveEventsHost({super.key, required this.child});

  @override
  State<LiveEventsHost> createState() => _LiveEventsHostState();
}

class _LiveEventsHostState extends State<LiveEventsHost> with WidgetsBindingObserver {
  StreamSubscription<List<IncomingCall>>? _callSub;
  StreamSubscription<UrgentAlert>? _alertSub;
  StreamSubscription<List<Conversation>>? _chatSub;
  StreamSubscription<PushTarget>? _tapSub;
  StreamSubscription<ForegroundNotice>? _noticeSub;
  StreamSubscription<IncomingCall>? _acceptSub;
  StreamSubscription<dynamic>? _meSub;
  bool _hadProfile = false;
  StreamSubscription<dynamic>? _authSub;

  /// Last activity already accounted for, per conversation. The first
  /// snapshot only records the baseline — nothing old is announced.
  final _lastSeenActivity = <String, DateTime>{};
  bool _chatBaselineTaken = false;
  final _shownCallIds = <String>{};
  List<IncomingCall> _latestCalls = const [];
  DateTime _callsAt = DateTime.now();

  /// The call ringing in the app, and its page.
  ({IncomingCall call, Route<void> page})? _ringing;
  ForegroundNotice? _heldNotice;
  bool _showingAlert = false;
  bool _left = false;
  bool _onScreen = true;

  bool get _callOn => _ringing != null || CallService.instance.active != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _callSub = CallService.instance.incomingCalls().listen(_onCalls, onError: (_) {});
    _alertSub = UrgentAlertService.instance.watch().listen(_onAlert, onError: (_) {});
    _chatSub = ChatService.instance.watchConversations().listen(_onConversations, onError: (_) {});
    _tapSub = PushService.instance.taps.listen(_openTarget);
    _noticeSub = PushService.instance.foregroundNotices.listen(_onNotice);
    _acceptSub = NativeCall.answered.listen(_answer);
    CallService.instance.live.addListener(_onCallChange);
    _meSub = Backend.instance.myDonorDocStream().listen((me) {
      if (me.data()?['is_banned'] == true) _leave(kSuspendedNote);
      // It was there and is gone: deleted on another phone. The sign-in itself
      // goes a moment later, so asking for it now can still find it.
      if (me.exists) _hadProfile = true;
      if (!me.exists && !me.metadata.isFromCache) _leave(_hadProfile ? 'This account was deleted.' : null);
    }, onError: (_) {});
    _authSub = Backend.instance.authState.listen((user) {
      if (user == null) _leave('You were signed out. Please sign in again.');
    });
    // Whatever happened before the shell was on screen — a notification tap,
    // or Answer on the phone's own ringing page — is handled now.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final answered = NativeCall.takePending();
      if (answered != null) {
        _answer(answered);
        return;
      }
      final tap = PushService.instance.takePendingTap();
      if (tap != null) _openTarget(tap);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // `inactive` still is on screen: the notification shade, a permission
    // question. The phone's own page doesn't ring then, so this must.
    _onScreen = state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;
    final ringing = _ringing;
    if (state == AppLifecycleState.paused && ringing != null) {
      // The phone's own page takes over (_ringNext), and hands back when the
      // app returns.
      _shownCallIds.remove(ringing.call.callId);
      if (ringing.page.isActive) Navigator.of(context).removeRoute(ringing.page);
    }
    if (_onScreen) _ringNext();
  }

  void _onCallChange() {
    if (CallService.instance.active != null) return;
    // Not while the ended call's own screens are still being told.
    Future.microtask(() async {
      if (!mounted || _callOn) return;
      await _ringNext();
      final held = _heldNotice;
      _heldNotice = null;
      if (held != null) _onNotice(held);
    });
  }

  void _onConversations(List<Conversation> list) {
    final myUid = Backend.instance.currentUser?.uid;
    for (final c in list) {
      final at = c.lastAt;
      if (at == null) continue;
      final before = _lastSeenActivity[c.requestId];
      _lastSeenActivity[c.requestId] = at;
      if (!_chatBaselineTaken || (before != null && !at.isAfter(before))) continue;
      final fromPeer = c.lastSenderUid != null && c.lastSenderUid != myUid;
      final alreadyLooking = ChatService.instance.activeRequestId == c.requestId;
      // They are calling again, or on the line: that missed call is no news.
      final calling = CallService.instance.active?.requestId == c.requestId || _latestCalls.any((call) => call.requestId == c.requestId);
      if (!fromPeer || alreadyLooking || (calling && c.lastText == missedLine)) continue;
      _onNotice(ForegroundNotice(c.peerName, c.lastText ?? 'New message', PushTarget(PushType.chat, c.requestId)));
    }
    _chatBaselineTaken = true;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _callSub?.cancel();
    _alertSub?.cancel();
    _chatSub?.cancel();
    _tapSub?.cancel();
    _noticeSub?.cancel();
    _acceptSub?.cancel();
    _meSub?.cancel();
    _authSub?.cancel();
    CallService.instance.live.removeListener(_onCallChange);
    AlertSound.incomingCall.stop();
    super.dispose();
  }

  /// Nothing in here works any more, so leave rather than fail on every
  /// screen. Without a [why] the profile is gone: the account was deleted on
  /// another phone, or its registration was never finished.
  Future<void> _leave(String? why) async {
    if (_left || !mounted || Backend.instance.leaving) return;
    _left = true;
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    await CallService.instance.endForSignOut();
    Widget next = const LoginScreen();
    if (why == null) {
      next = await signedInDestination();
      if (next is LoginScreen) why = 'This account was deleted.';
    } else {
      await PushService.instance.unregisterDevice();
      await Backend.instance.signOut();
    }
    if (!mounted) return;
    navigator.pushAndRemoveUntil(MaterialPageRoute(builder: (_) => next), (_) => false);
    if (why != null) messenger.showSnackBar(SnackBar(content: Text(why), duration: const Duration(seconds: 10)));
  }

  void _onCalls(List<IncomingCall> calls) {
    _latestCalls = calls;
    _callsAt = DateTime.now();
    if (_onScreen) _ringNext(); // else the push rings
  }

  Future<void> _ringNext() async {
    final here = _onScreen && await NativeCall.inFront();
    if (_callOn || !mounted) return;
    // Nobody rings longer than this: the phone was asleep or offline since.
    if (DateTime.now().difference(_callsAt) > callRingTimeout) return;
    final next = _latestCalls.where((c) => !_shownCallIds.contains(c.callId)).firstOrNull;
    if (next == null) return;
    // It was ringing here, or waiting behind a call, when the app left the screen.
    if (!here || !_onScreen) return NativeCall.ring(next).ignore();
    _shownCallIds.add(next.callId);
    // The phone's own page may be up if the push beat this listener.
    NativeCall.end(next.nativeId);
    MessageBanner.clearNotes(context);
    AlertSound.incomingCall.start();
    final page = MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => IncomingCallScreen(incoming: next));
    _ringing = (call: next, page: page);
    // Answered, declined or over: the page closes with the tap, and the sound with it.
    Navigator.of(context).push(page).whenComplete(() {
      AlertSound.incomingCall.stop();
      _ringing = null;
      _ringNext();
    });
  }

  /// Answer tapped on the phone's own ringing page.
  void _answer(IncomingCall incoming) {
    _shownCallIds.add(incoming.callId);
    final navigator = Navigator.of(context);
    final ringing = _ringing?.page;
    if (ringing != null && ringing.isActive) navigator.removeRoute(ringing);
    showCall(navigator, CallService.instance.answer(incoming), atOnce: true);
  }

  Future<void> _onAlert(UrgentAlert alert) async {
    if (_showingAlert || _callOn || !mounted) return;
    _showingAlert = true;
    await Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => UrgentAlertScreen(alert: alert, request: Backend.instance.requestStream(alert.requestId))));
    _showingAlert = false;
  }

  void _onNotice(ForegroundNotice notice) {
    if (!mounted) return;
    if (_callOn) {
      _heldNotice = notice;
      return;
    }
    // Urgent requests already ring in-app through UrgentAlertService.
    if (notice.target.type == PushType.urgentRequest) return;
    final target = notice.target;
    final fromPerson = target.type == PushType.chat || target.type == PushType.call;
    final opens = (target.requestId ?? '').isNotEmpty || target.type == PushType.supportReply || _isNews(target);
    MessageBanner.show(
      context,
      name: notice.title,
      text: notice.body,
      notice: !fromPerson,
      action: fromPerson ? 'Reply' : opens ? 'View' : null,
      onOpen: () => _openTarget(target),
    );
  }

  static bool _isNews(PushTarget target) => target.type == PushType.broadcast && target.text.isNotEmpty;

  /// Opens the screen a notification is about.
  Future<void> _openTarget(PushTarget target) async {
    if (!mounted) return;
    if (_isNews(target)) {
      await showRbSheet<void>(
        context,
        (sheet) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(target.title, style: AppTextStyles.display(fontSize: 22, color: AppColors.ink)),
              const SizedBox(height: 10),
              Text(target.text, style: const TextStyle(fontSize: 14.5, color: AppColors.ink2, height: 1.5)),
              const SizedBox(height: 20),
              ElevatedButton(onPressed: () => Navigator.pop(sheet), child: const Text('Close')),
            ],
          ),
        ),
      );
      return;
    }
    if (target.type == PushType.supportReply) {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const MyReportsScreen()));
      return;
    }
    final requestId = target.requestId;
    if (!mounted || requestId == null || requestId.isEmpty) return;
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (target.type == PushType.chat || target.type == PushType.call) {
      if (ChatService.instance.activeRequestId == requestId) return; // it is on the screen already
      navigator.push(MaterialPageRoute(builder: (_) => ChatScreen(requestId: requestId)));
      return;
    }
    Widget? screen;
    try {
      final data = (await FirebaseFirestore.instance.collection('requests').doc(requestId).get().timeout(const Duration(seconds: 4))).data();
      final myUid = Backend.instance.currentUser?.uid;
      if (data?['requester_uid'] == myUid) {
        screen = TrackingScreen(requestId: requestId);
      } else if (data?['matched_donor_id'] == myUid) {
        screen = MatchContactScreen(requestId: requestId);
      } else if (data?['status'] == 'open') {
        screen = RequestDetailScreen(requestId: requestId);
      }
    } catch (e) {
      // Only the server can say that someone else has it. With a weak or no
      // connection the request's own page says so, and loads when it can.
      if (e is! FirebaseException || e.code != 'permission-denied') screen = RequestDetailScreen(requestId: requestId);
    }
    if (screen case final next?) {
      navigator.push(MaterialPageRoute(builder: (_) => next));
    } else {
      messenger.showSnackBar(const SnackBar(content: Text('This request is no longer open. Thank you for checking.')));
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
