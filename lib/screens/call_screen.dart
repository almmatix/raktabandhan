import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:geolocator/geolocator.dart';

import '../services/backend.dart';
import '../services/call_service.dart';
import '../services/native_call.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_text_styles.dart';
import '../widgets/identity_disc.dart';
import '../widgets/message_banner.dart';
import '../widgets/pressable.dart';
import '../widgets/ring_field.dart';
import 'chat_screen.dart';
import 'splash_screen.dart';
import '../widgets/rb_icon.dart';

/// Every call button (chat header, contact sheet, donor-found, match-contact,
/// tracking, inbox) goes through here, so a call starts, and fails, the same
/// way everywhere. During a call it goes back to that call.
Future<void> startCallFlow(BuildContext context, {required String requestId, required String peerName}) =>
    showCall(Navigator.of(context), CallService.instance.startCall(requestId: requestId, peerName: peerName));

/// Shows [call] on the one call screen: the open one, which may sit under a
/// chat, or a new one. [replace] puts it in the place of the current screen.
/// [atOnce]: without sliding in, because the phone may be locked and the
/// screen underneath is not for everyone to see.
Future<void> showCall(NavigatorState navigator, ActiveCall call, {bool replace = false, bool atOnce = false}) async {
  MessageBanner.clearNotes(navigator.context);
  final open = _CallScreenState._open;
  final route = open == null ? null : ModalRoute.of(open.context);
  if (open != null && route != null && route.isActive) {
    open._attach(call);
    navigator.popUntil((r) => r == route);
    return;
  }
  final screen = atOnce
      ? PageRouteBuilder<void>(fullscreenDialog: true, transitionDuration: Duration.zero, reverseTransitionDuration: Duration.zero, pageBuilder: (_, _, _) => CallScreen(call: call))
      : MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => CallScreen(call: call));
  await (replace ? navigator.pushReplacement(screen) : navigator.push(screen));
}

/// Closes the screen of [context] wherever it sits, never what opened on top.
void _closeScreen(BuildContext context) {
  final route = ModalRoute.of(context);
  if (route == null || !route.isActive) return;
  final navigator = Navigator.of(context);
  route.isCurrent ? navigator.pop() : navigator.removeRoute(route);
}

String _initialsOf(String name) {
  final t = name.trim();
  if (t.isEmpty) return '?';
  return initialsOf(t);
}

String _mmss(int s) => '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';

/// How a call ended: the line under the name, and what to do next (null when
/// there is nothing to do, and the screen closes by itself).
({String line, String? next}) callEndText(CallEnd end, String firstName) => switch (end) {
      CallEnd.hungUp => (line: 'Call ended', next: null),
      CallEnd.cancelled => (line: 'Call cancelled', next: null),
      CallEnd.elsewhere => (line: 'Answered on your other phone', next: null),
      CallEnd.noAnswer => (line: 'No answer', next: 'Leave a message. It’s waiting for $firstName the moment they open the app.'),
      CallEnd.declined => (line: '$firstName can’t talk right now', next: 'Leave a message. It’s waiting for $firstName the moment they open the app.'),
      CallEnd.busy => (line: '$firstName is on another call', next: 'Try again in a few minutes, or leave a message.'),
      CallEnd.lost => (line: 'Connection lost', next: 'One of you has a weak connection. Call again, or send a message.'),
      CallEnd.noMic => (line: 'Microphone is off', next: 'Voice calls need the microphone. Allow it in your phone’s settings.'),
      CallEnd.notStarted => (line: 'Call not started', next: 'Check your internet connection and try again, or send a message.'),
      CallEnd.matchOver => (line: 'Call not started', next: 'Calls work only while you two are matched.'),
      CallEnd.tooMany => (line: 'No answer yet', next: 'You’ve called $firstName several times. Leave a message, or try again in 10 minutes.'),
      CallEnd.gone => (line: 'The call has ended', next: 'It ended before you answered. Call back, or send a message.'),
    };

/// The call itself — on the ember field, the same family as the matching
/// and matched moments, because this is the same emotional register: a
/// person on the other end who is about to help.
///
/// Centre: who. Under it: one line of state (Starting… / Ringing… / 03:12).
/// Bottom: mute, speaker, message — and a clearly separated end button.
///
/// A call that didn't connect doesn't just vanish: the screen stays with the
/// next steps (message, or call again). Phone numbers are never shown or
/// dialled from here — everything stays in the app.
class CallScreen extends StatefulWidget {
  final ActiveCall call;
  const CallScreen({super.key, required this.call});

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> with SingleTickerProviderStateMixin {
  /// The call screen that is open. There is never a second one.
  static _CallScreenState? _open;

  static const _hintAfter = Duration(seconds: 15);

  /// How long an ending stays readable before the screen closes, or, on a
  /// locked phone, before the lock screen comes back.
  static const _endingBeat = Duration(milliseconds: 1500);

  late final AnimationController _breath = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200));
  Timer? _clock;
  Timer? _hintTimer;
  Timer? _beat;
  bool _showHint = false;
  bool _closing = false;

  /// The chat is open on top of this screen.
  bool _covered = false;

  ActiveCall? _attached;
  ActiveCall get _call => _attached!;
  CallPhase? _lastPhase;
  late Future<Map<String, dynamic>?> _request;

  bool get _over => _call.phase == CallPhase.ended;
  bool get _held => _call.onHold || _call.theyHold;
  String get _firstName => firstWordOf(_call.peerName).isEmpty ? 'They' : firstWordOf(_call.peerName);

  @override
  void initState() {
    super.initState();
    _open = this;
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _call.phase == CallPhase.active) setState(() {});
    });
    _attach(widget.call);
  }

  void _attach(ActiveCall call) {
    if (identical(call, _attached)) return;
    _attached?.removeListener(_onCall);
    _attached = call;
    _lastPhase = null;
    _closing = _showHint = false;
    _beat?.cancel();
    _request = FirebaseFirestore.instance.collection('requests').doc(call.requestId).get().then((s) => s.data(), onError: (_) => null);
    call.addListener(_onCall);
    _hintTimer?.cancel();
    _hintTimer = Timer(_hintAfter, () {
      if (mounted && _call.isCaller && _call.phase == CallPhase.ringing) setState(() => _showHint = true);
    });
    // _onCall reads MediaQuery (reduced motion), which isn't allowed
    // during initState — run the first pass after the first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => _onCall());
  }

  void _onCall() {
    if (!mounted) return;
    final call = _call;
    final waiting = !_over && call.phase != CallPhase.active;
    final reduce = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (waiting && !reduce && !_breath.isAnimating) {
      _breath.repeat(reverse: true);
    } else if (!waiting && _breath.isAnimating) {
      _breath.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    }
    if (call.phase == CallPhase.active && _lastPhase != CallPhase.active) {
      HapticFeedback.mediumImpact(); // the moment the other person picks up
      _showHint = false;
    }
    if (_over && _lastPhase != CallPhase.ended) {
      _hintTimer?.cancel();
      _beat = Timer(_endingBeat, () {
        // In the chat already, or nothing left to do here.
        if (_covered || callEndText(_call.end!, _firstName).next == null) {
          _close();
        } else {
          _syncPhone();
        }
      });
    }
    _lastPhase = call.phase;
    _syncPhone();
    setState(() {});
  }

  /// What the phone itself does for this call (see [NativeCall.show]).
  void _syncPhone() {
    final call = _call;
    final beat = _beat?.isActive ?? false;
    NativeCall.show(
      live: !_over,
      onScreen: !_covered && (!_over || beat),
      near: !_covered && !_over && !call.speakerOn,
      tone: call.isCaller && call.phase == CallPhase.ringing ? 'ringback' : (call.end == CallEnd.busy && beat ? 'busy' : null),
    );
  }

  Future<void> _close() async {
    if (!mounted || _closing) return;
    // The lock screen first, so nothing else of the app shows over it.
    await NativeCall.show(live: false);
    if (!mounted || _closing || !_over) return; // "Call again" was quicker
    final route = ModalRoute.of(context);
    if (route == null) return;
    if (!route.isFirst) {
      _closing = true;
      _closeScreen(context);
    } else if (route.isCurrent) {
      // Answering this call opened the app: the usual start comes now.
      _closing = true;
      Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => const SplashScreen()));
    } // Under the chat: when that closes (_openChat).
  }

  Future<void> _openChat() async {
    // The conversation is not for the lock screen.
    if (!await NativeCall.unlock() || !mounted) return;
    final navigator = Navigator.of(context);
    final chat = MaterialPageRoute<void>(builder: (_) => ChatScreen(requestId: _call.requestId));
    if (_over && !(ModalRoute.of(context)?.isFirst ?? true)) {
      navigator.pushReplacement(chat);
      return;
    }
    _covered = true;
    _syncPhone();
    await navigator.push(chat);
    if (!mounted) return;
    _covered = false;
    _over ? _close() : _syncPhone();
  }

  @override
  void dispose() {
    if (identical(_open, this)) _open = null;
    _attached?.removeListener(_onCall);
    NativeCall.show(live: !_over);
    _clock?.cancel();
    _hintTimer?.cancel();
    _beat?.cancel();
    _breath.dispose();
    super.dispose();
  }

  String get _status {
    final call = _call;
    return switch (call.phase) {
      CallPhase.starting => call.isCaller ? 'Starting call…' : 'Joining…',
      CallPhase.ringing => 'Ringing…',
      CallPhase.connecting => 'Connecting…',
      CallPhase.reconnecting => 'Reconnecting…',
      CallPhase.active when call.onHold => 'On hold during your other call',
      CallPhase.active when call.theyHold => 'On hold: $_firstName has another call',
      CallPhase.active => _mmss(call.talkSeconds ?? 0),
      CallPhase.ended => [
          callEndText(call.end!, _firstName).line,
          if (call.talkSeconds != null) _mmss(call.talkSeconds!),
        ].join(' · '),
    };
  }

  @override
  Widget build(BuildContext context) {
    final call = _call;
    final next = _over ? callEndText(call.end!, _firstName).next : null;
    return PopScope(
      // Back doesn't silently leave a live call — end it, or use Message.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _over) _close();
      },
      child: Scaffold(
        backgroundColor: AppColors.gradientEmberEnd,
        body: _EmberField(
          child: SafeArea(
            child: Column(
              children: [
                SizedBox(
                  height: 44,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      const _TrustLine(),
                      if (_over)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: IconButton(
                            tooltip: 'Close',
                            icon: const RbIcon(RbGlyph.close, color: AppColors.onEmberMuted, size: 20),
                            onPressed: _close,
                          ),
                        ),
                    ],
                  ),
                ),
                // Invisible, but required: on web this element is what
                // actually plays the other person's voice. Unmounted as soon
                // as the call ends — the renderer is disposed right after.
                SizedBox(width: 1, height: 1, child: call.showsRemoteView ? RTCVideoView(call.remoteRenderer) : null),
                Expanded(
                  // Scrolls instead of overflowing on short phones or with
                  // large system text.
                  child: LayoutBuilder(
                    builder: (context, box) => SingleChildScrollView(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minHeight: box.maxHeight),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _Portrait(initials: _initialsOf(call.peerName), breath: _breath, room: box.maxHeight),
                            const SizedBox(height: 22),
                            Text(
                              call.peerName,
                              textAlign: TextAlign.center,
                              style: AppTextStyles.display(fontSize: 30, color: AppColors.onEmberStrong, height: 1.1),
                            ),
                            const SizedBox(height: 8),
                            // Said aloud by a screen reader when it changes,
                            // but not every second of the clock.
                            Semantics(
                              liveRegion: call.phase != CallPhase.active || _held,
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 180),
                                child: Row(
                                  key: ValueKey('${call.phase}${call.end}$_held'),
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _statusMark(call),
                                    const SizedBox(width: 8),
                                    Flexible(
                                      child: Text(
                                        _status,
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(fontSize: 15, color: AppColors.onEmberMuted, fontFeatures: [FontFeature.tabularFigures()]),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                            FutureBuilder<Map<String, dynamic>?>(
                              future: _request,
                              builder: (context, snap) {
                                final r = snap.data;
                                if (r == null) return const SizedBox(height: 28);
                                final place = (r['location_label'] as String? ?? '').split(',').first.trim();
                                return _ContextChip(text: '${r['blood_group'] ?? ''} request${place.isEmpty ? '' : ' · $place'}');
                              },
                            ),
                            AnimatedSize(
                              duration: const Duration(milliseconds: 220),
                              curve: Curves.easeOutCubic,
                              child: _showHint && !_over ? _ringingHint() : const SizedBox(width: double.infinity),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                if (next != null) _afterActions(next) else _liveControls(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// A small mark that says which state the call is in at a glance:
  /// spinner while connecting, outgoing phone while ringing, a green dot
  /// once live, a missed/alert icon when it didn't connect.
  Widget _statusMark(ActiveCall call) {
    const size = 15.0;
    const spinner = SizedBox(width: 13, height: 13, child: CircularProgressIndicator(strokeWidth: 1.6, color: AppColors.onEmberAccent));
    return switch (call.phase) {
      CallPhase.starting || CallPhase.connecting || CallPhase.reconnecting => spinner,
      CallPhase.ringing => const RbIcon(RbGlyph.phone, size: size, color: AppColors.onEmberAccent),
      CallPhase.active => Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(color: _held ? AppColors.onEmberAccent : AppColors.onEmberSuccess, shape: BoxShape.circle),
      ),
      CallPhase.ended => switch (call.end) {
        CallEnd.hungUp || CallEnd.cancelled || CallEnd.elsewhere => const RbIcon(RbGlyph.hangUp, size: size, color: AppColors.onEmberFaint),
        CallEnd.noAnswer || CallEnd.declined || CallEnd.busy || CallEnd.gone || CallEnd.tooMany => const RbIcon(RbGlyph.phoneMissed, size: size, color: AppColors.onEmberAccent),
        _ => const RbIcon(RbGlyph.alertCircle, size: size, color: AppColors.onEmberAccent),
      },
    };
  }

  Widget _ringingHint() => Padding(
    padding: const EdgeInsets.fromLTRB(32, 22, 32, 0),
    child: Column(
      children: [
        Text(
          '$_firstName hasn’t picked up yet. If they don’t answer, you can leave them a message.',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 12.5, color: AppColors.onEmberFaint, height: 1.45),
        ),
      ],
    ),
  );

  Widget _liveControls() {
    final call = _call;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 0, 28, 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              if (call.onHold && !_over)
                _RoundControl(icon: RbGlyph.phone, label: 'Resume', active: true, onTap: () => NativeCall.resume(call.nativeId))
              else
                _RoundControl(
                  icon: call.muted ? RbGlyph.micOff : RbGlyph.mic,
                  label: call.muted ? 'Unmute' : 'Mute',
                  active: call.muted,
                  onTap: _over ? null : call.toggleMute,
                ),
              Semantics(
                toggled: call.speakerOn,
                child: _RoundControl(icon: RbGlyph.speaker, label: 'Speaker', active: call.speakerOn, onTap: _over ? null : call.toggleSpeaker),
              ),
              _RoundControl(icon: RbGlyph.message, label: 'Message', active: false, onTap: _openChat),
            ],
          ),
        ),
        const SizedBox(height: 26),
        _EndButton(onTap: _over ? null : call.hangUp),
        const SizedBox(height: 28),
      ],
    );
  }

  /// After an unanswered or failed call: the sensible next steps, in the
  /// order most likely to reach them.
  Widget _afterActions(String text) {
    final outlined = OutlinedButton.styleFrom(foregroundColor: AppColors.onEmber, side: const BorderSide(color: AppColors.onEmberOutline));
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 13, color: AppColors.onEmberMuted, height: 1.45),
          ),
          const SizedBox(height: 16),
          if (_call.end == CallEnd.noMic) ...[
            OutlinedButton.icon(
              style: outlined,
              onPressed: () => Geolocator.openAppSettings(),
              icon: const RbIcon(RbGlyph.settings, size: 15),
              label: const Text('Open settings'),
            ),
            const SizedBox(height: 10),
          ],
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.warmPageBackground, foregroundColor: AppColors.gradientEmberMid),
            onPressed: _openChat,
            icon: const RbIcon(RbGlyph.message, size: 16),
            label: Text('Message $_firstName', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
          ),
          if (_call.end != CallEnd.tooMany && _call.end != CallEnd.matchOver) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              style: outlined,
              onPressed: () => _attach(CallService.instance.startCall(requestId: _call.requestId, peerName: _call.peerName)),
              icon: const RbIcon(RbGlyph.phone, size: 15),
              label: const Text('Call again in the app'),
            ),
          ],
          const SizedBox(height: 4),
          TextButton(
            onPressed: _close,
            child: const Text('Close', style: TextStyle(fontSize: 14, color: AppColors.onEmberFaint)),
          ),
        ],
      ),
    );
  }
}

/// Full-screen incoming call while the app is open, until it is answered,
/// declined, or over (the call doc leaves `ringing`, or 45 seconds pass because
/// the caller's phone died). LiveEventsHost shows it and rings.
class IncomingCallScreen extends StatefulWidget {
  final IncomingCall incoming;

  const IncomingCallScreen({super.key, required this.incoming});

  @override
  State<IncomingCallScreen> createState() => _IncomingCallScreenState();
}

class _IncomingCallScreenState extends State<IncomingCallScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _breath = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600));
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _sub;
  Timer? _limit;
  bool _done = false;

  IncomingCall get incoming => widget.incoming;

  @override
  void initState() {
    super.initState();
    _limit = Timer(callRingTimeout, () {
      CallService.instance.close(incoming, 'missed');
      _leave('Missed call from ${incoming.callerName}');
    });
    _sub = FirebaseFirestore.instance.doc('requests/${incoming.requestId}/calls/${incoming.callId}').snapshots().listen((snap) {
      final status = snap.data()?['status'];
      if (status == 'ringing' || (status == null && snap.metadata.isFromCache)) return;
      _leave(status == 'accepted' ? 'Answered on your other phone.' : 'Missed call from ${incoming.callerName}');
    }, onError: (_) => _leave());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (!reduce && !_breath.isAnimating) _breath.repeat(reverse: true);
  }

  @override
  void dispose() {
    _limit?.cancel();
    _sub?.cancel();
    _breath.dispose();
    super.dispose();
  }

  /// Every way out comes through here, once. Not when the phone's own page took
  /// over: this one may still be here then, waiting to be cleared away.
  bool _finish() {
    if (_done || !mounted || !(ModalRoute.of(context)?.isActive ?? false)) return false;
    _done = true;
    _limit?.cancel();
    return true;
  }

  void _leave([String? message]) {
    if (!_finish()) return;
    final messenger = ScaffoldMessenger.of(context);
    _closeScreen(context);
    if (message != null) messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  void _accept() {
    if (_finish()) showCall(Navigator.of(context), CallService.instance.answer(incoming), replace: true);
  }

  void _decline({bool thenMessage = false}) {
    if (!_finish()) return;
    CallService.instance.close(incoming, 'declined');
    if (thenMessage) {
      Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => ChatScreen(requestId: incoming.requestId)));
    } else {
      _closeScreen(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: AppColors.gradientEmberEnd,
        body: _EmberField(
          child: SafeArea(
            child: Column(
              children: [
                const SizedBox(height: 14),
                const _TrustLine(),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, box) => Center(
                      // Scrolls instead of overflowing with large system text.
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            _Portrait(initials: _initialsOf(incoming.callerName), breath: _breath, room: box.maxHeight),
                            const SizedBox(height: 22),
                            Text(
                              incoming.callerName,
                              textAlign: TextAlign.center,
                              style: AppTextStyles.display(fontSize: 30, color: AppColors.onEmberStrong, height: 1.1),
                            ),
                            const SizedBox(height: 8),
                            const Text('Incoming voice call', style: TextStyle(fontSize: 15, color: AppColors.onEmberMuted)),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 44),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _AnswerButton(icon: RbGlyph.hangUp, label: 'Decline', color: AppColors.brandRed, onTap: _decline),
                      _AnswerButton(icon: RbGlyph.phone, label: 'Accept', color: AppColors.successText, onTap: _accept),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                TextButton.icon(
                  onPressed: () => _decline(thenMessage: true),
                  icon: const RbIcon(RbGlyph.message, size: 15, color: AppColors.onEmberMuted),
                  label: const Text('Can’t talk — send a message', style: TextStyle(fontSize: 13.5, color: AppColors.onEmberMuted)),
                ),
                const SizedBox(height: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EmberField extends StatelessWidget {
  final Widget child;
  const _EmberField({required this.child});

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: AppTheme.systemBarsOnDark,
    child: Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment(-0.25, -1),
          end: Alignment(0.25, 1),
          colors: [AppColors.gradientEmberStart, AppColors.gradientEmberMid, AppColors.gradientEmberEnd],
          stops: [0, 0.6, 1],
        ),
      ),
      child: child,
    ),
  );
}

class _TrustLine extends StatelessWidget {
  const _TrustLine();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 48), // the close button's place
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        RbIcon(RbGlyph.lock, size: 12, color: AppColors.onEmber.withValues(alpha: 0.55)),
        const SizedBox(width: 6),
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text('Rakta Bandhan call · encrypted, never recorded', style: TextStyle(fontSize: 11.5, color: AppColors.onEmber.withValues(alpha: 0.55))),
          ),
        ),
      ],
    ),
  );
}

/// The other person's disc inside the product's ring geometry. While the
/// call is waiting, the rings breathe (a slow 1.00→1.06 scale) — the one
/// motion on screen, saying "still reaching them". Still once connected.
///
/// Gives way when the page has little [room], so that a short phone or large
/// text never pushes the name under the buttons.
class _Portrait extends StatelessWidget {
  final String initials;
  final AnimationController breath;
  final double room;
  const _Portrait({required this.initials, required this.breath, required this.room});

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: (room - 150).clamp(110.0, 240.0),
      child: FittedBox(
        child: SizedBox.square(
          dimension: 240,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned.fill(
                child: AnimatedBuilder(
                  animation: breath,
                  builder: (context, child) => Transform.scale(
                    scale: 1 + 0.06 * Curves.easeInOut.transform(breath.value),
                    child: Opacity(opacity: 0.9 - 0.3 * breath.value, child: child),
                  ),
                  child: const RingField(scale: 1.0, referenceWidth: 240, outerOpacity: 0.14, middleOpacity: 0.22, innerOpacity: 0.32, strokeWidth: 1),
                ),
              ),
              IdentityDisc(initials: initials, size: 104),
            ],
          ),
        ),
      ),
    );
  }
}

class _ContextChip extends StatelessWidget {
  final String text;
  const _ContextChip({required this.text});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: 0.07),
      border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 12.5, color: AppColors.onEmberMuted),
    ),
  );
}

class _RoundControl extends StatelessWidget {
  final RbGlyph icon;
  final String label;
  final bool active;
  final VoidCallback? onTap;

  const _RoundControl({required this.icon, required this.label, required this.active, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onTap,
      pressedScale: 0.94,
      child: Opacity(
        opacity: onTap == null ? 0.4 : 1,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOut,
              width: 62,
              height: 62,
              decoration: BoxDecoration(color: active ? AppColors.onEmber : Colors.white.withValues(alpha: 0.1), shape: BoxShape.circle),
              alignment: Alignment.center,
              child: RbIcon(icon, size: 22, color: active ? AppColors.gradientEmberMid : AppColors.onEmber),
            ),
            const SizedBox(height: 8),
            Text(label, style: const TextStyle(fontSize: 12, color: AppColors.onEmberMuted)),
          ],
        ),
      ),
    );
  }
}

class _EndButton extends StatelessWidget {
  final VoidCallback? onTap;
  const _EndButton({required this.onTap});

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    semanticLabel: 'End call',
    pressedScale: 0.94,
    child: Container(
      width: 72,
      height: 72,
      decoration: BoxDecoration(
        color: onTap == null ? AppColors.red800 : AppColors.brandRed,
        shape: BoxShape.circle,
        boxShadow: const [BoxShadow(color: AppColors.shadowDark, blurRadius: 18, offset: Offset(0, 6))],
      ),
      alignment: Alignment.center,
      child: const RbIcon(RbGlyph.hangUp, size: 26, color: Colors.white),
    ),
  );
}

class _AnswerButton extends StatelessWidget {
  final RbGlyph icon;
  final String label;
  final Color color;
  final VoidCallback? onTap;

  const _AnswerButton({required this.icon, required this.label, required this.color, required this.onTap});

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    pressedScale: 0.94,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          alignment: Alignment.center,
          child: RbIcon(icon, size: 26, color: Colors.white),
        ),
        const SizedBox(height: 10),
        Text(label, style: const TextStyle(fontSize: 13, color: AppColors.onEmberMuted)),
      ],
    ),
  );
}
