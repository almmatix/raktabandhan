import 'dart:async';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'backend.dart' show Backend, kActionTimeout;
import 'chat_service.dart';
import 'edge.dart';
import 'native_call.dart';

/// Direct-call fallback. The Worker supplies short-lived Cloudflare TURN
/// credentials when configured; these STUN servers also stay in that list.
const callIceServers = <Map<String, dynamic>>[
  {
    'urls': ['stun:stun.l.google.com:19302', 'stun:stun1.l.google.com:19302'],
  },
];

/// Relay entries first; malformed entries never reach WebRTC. STUN always stays.
List<Map<String, dynamic>> mergeIceServers(Object? remote) {
  final relay = <Map<String, dynamic>>[];
  if (remote is List) {
    for (final entry in remote) {
      if (entry is! Map) continue;
      final urls = entry['urls'];
      final candidates = urls is String
          ? [urls]
          : urls is List
          ? urls
          : const [];
      final valid = candidates
          .whereType<String>()
          .where((u) => RegExp(r'^turns?:[^\s]+$').hasMatch(u))
          .toList();
      final user = entry['username'];
      final credential = entry['credential'];
      if (valid.isEmpty ||
          user is! String ||
          user.isEmpty ||
          credential is! String ||
          credential.isEmpty) {
        continue;
      }
      relay.add({'urls': valid, 'username': user, 'credential': credential});
    }
  }
  return [...relay, ...callIceServers];
}

/// How long an unanswered call rings before it's a missed call.
const callRingTimeout = Duration(seconds: 45);

/// How long an answered call may take to connect, and a dropped one to come
/// back.
const callConnectTimeout = Duration(seconds: 30);

/// Firestore TTL removes call handshakes (doc and ICE candidates) a week on.
Timestamp _callPurgeAt() => Timestamp.fromDate(DateTime.now().add(const Duration(days: 7)));

/// By this phone's clock, a call that started at [createdAt] may still be
/// ringing. A wrong clock makes a real call look old (or from the future);
/// the server's clock then decides (CallService.incomingCalls).
bool looksFresh(DateTime? createdAt, DateTime now) =>
    createdAt == null || now.difference(createdAt).abs() < callRingTimeout + const Duration(seconds: 10);

/// Chat and calls are open: matched, and nobody has blocked. A finished
/// donation doesn't cut a call that is already running.
bool canStartCall(Map<String, dynamic> request) => request['status'] == 'matched' && request['chat_closed_by'] == null;
bool canStayOnCall(Map<String, dynamic> request) => canStartCall({...request, if (request['status'] == 'fulfilled') 'status': 'matched'});

/// Both people tapped Call. The one with the smaller account id keeps their
/// call and the other joins it, so both phones pick the same one.
bool keepsOwnCall(String myUid, String peerUid) => myUid.compareTo(peerUid) < 0;

enum CallPhase { starting, ringing, connecting, active, reconnecting, ended }

/// Why a call is over. CallScreen has the words.
enum CallEnd {
  hungUp,
  /// I gave up before they answered.
  cancelled,
  noAnswer,
  declined,
  /// They are on another call.
  busy,
  /// The connection never came, or never came back.
  lost,
  noMic,
  /// Never reached them: no internet.
  notStarted,
  /// The two are no longer matched, or one of them blocked the other.
  matchOver,
  /// Too many unanswered calls to this person; the server stopped it.
  tooMany,
  /// It had ended before I answered.
  gone,
  /// Answered on this account's other phone.
  elsewhere,
}

/// What a finished call document means to the person on this side of it.
CallEnd? callEndFrom(Map<String, dynamic> call, {required bool isCaller, required bool accepted}) => switch (call['status']) {
      'declined' => CallEnd.declined,
      'busy' => CallEnd.busy,
      'missed' => accepted ? CallEnd.hungUp : (isCaller ? CallEnd.noAnswer : CallEnd.gone),
      'ended' => call['end_reason'] == 'limit'
          ? CallEnd.tooMany
          : accepted
              ? CallEnd.hungUp
              : (isCaller ? CallEnd.noAnswer : CallEnd.gone),
      _ => null,
    };

/// How a call ended, in the chat. [callLine] has each person's words for it.
const talkedLine = 'Voice call', declinedLine = 'Call declined', missedLine = 'Missed voice call';

/// The chat's line about a finished call, for the one who called ([mine]) or
/// the one who was called.
String callLine(String outcome, {required int? seconds, required bool mine}) => switch (outcome) {
      _ when seconds != null => '$talkedLine · ${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}',
      declinedLine => mine ? declinedLine : 'You declined a voice call',
      _ => mine ? 'Voice call, no answer' : missedLine,
    };

/// Stops a call's set-up. Without an [end] there is nothing left to say:
/// the call is over already, or a newer attempt replaced this one.
class _Stop implements Exception {
  final CallEnd? end;
  const _Stop([this.end]);
}

@immutable
class IncomingCall {
  final String requestId;
  final String callId;
  final String callerName;

  const IncomingCall({required this.requestId, required this.callId, required this.callerName});

  /// The id the phone's own call pages use. Some of their events carry
  /// nothing else, so it names the document.
  String get nativeId => '$requestId/$callId';

  static IncomingCall? fromNativeId(String? id, {String? callerName}) {
    final parts = (id ?? '').split('/');
    if (parts.length != 2 || parts.contains('')) return null;
    return IncomingCall(requestId: parts[0], callId: parts[1], callerName: (callerName ?? '').isEmpty ? 'Someone' : callerName!);
  }

  static IncomingCall? fromPush(Map<String, dynamic> data) =>
      fromNativeId('${data['requestId'] ?? ''}/${data['callId'] ?? ''}', callerName: data['callerName'] as String?);
}

/// Shows the phone's microphone question by opening the microphone and letting
/// go at once. Nothing is recorded. True if it is allowed.
Future<bool> askForMicrophone() async {
  try {
    await releaseMicrophone(await navigator.mediaDevices.getUserMedia({'audio': true, 'video': false}));
    return true;
  } catch (_) {
    return false;
  }
}

/// Also ends the phone's in-call sound mode on Android, which otherwise stays
/// on after the last call.
Future<void> releaseMicrophone(MediaStream? mic) async {
  for (final track in mic?.getTracks() ?? const <MediaStreamTrack>[]) {
    await track.stop();
  }
  await mic?.dispose();
  if (NativeCall.supported) await WebRTC.invokeMethod<void, void>('peerConnectionDispose', {'peerConnectionId': ''});
}

/// One live call, from the tap to the end. Screens listen to it; the network
/// never holds them up: it exists the moment someone taps, and ends on this
/// phone the moment they hang up.
class ActiveCall extends ChangeNotifier {
  ActiveCall._(this.requestId, this._callId, this.peerName, {required this._isCaller}) : nativeId = '$requestId/$_callId';

  final String requestId;
  final String peerName;

  /// Stays the same when the call joins the other person's (see [_join]).
  final String nativeId;

  String _callId;
  String get callId => _callId;
  bool _isCaller;
  bool get isCaller => _isCaller;

  CallPhase _phase = CallPhase.starting;
  CallPhase get phase => _phase;
  CallEnd? _end;
  CallEnd? get end => _end;

  bool _muted = false;
  bool get muted => _muted;
  bool _speakerOn = false;
  bool get speakerOn => _speakerOn;

  /// A normal phone call has taken over this phone, or the other person's.
  bool _onHold = false, _theyHold = false;
  bool get onHold => _onHold;
  bool get theyHold => _theyHold;

  DateTime? _connectedAt;
  DateTime? _endedAt;
  bool get wasConnected => _connectedAt != null;
  int? get talkSeconds => _connectedAt == null ? null : (_endedAt ?? DateTime.now()).difference(_connectedAt!).inSeconds;

  /// On the web an (invisible) view of this plays the other person's voice.
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();
  bool _rendererReady = false;
  bool get showsRemoteView => _rendererReady && _phase != CallPhase.ended;

  String _peerUid = '';
  bool _amRequester = false;
  // The call document: on its way, on the server, answered.
  bool _placing = false;
  bool _placed = false;
  bool _accepted = false;

  /// Android has been told about this call ([NativeCall.start]).
  bool _onPhone = false;
  int _attempt = 0;
  RTCPeerConnection? _pc;
  MediaStream? _mic;
  Future<MediaStream>? _opening;
  List<MediaStreamTrack> _voice = const [];
  String? _remoteSdp;
  bool _hearing = false;
  bool _sending = false;
  final _outbox = <RTCIceCandidate>[];
  final _subs = <StreamSubscription<dynamic>>[];
  Timer? _timer;
  Timer? _repair;

  DocumentReference<Map<String, dynamic>> get _request => FirebaseFirestore.instance.collection('requests').doc(requestId);
  DocumentReference<Map<String, dynamic>> get _ref => _request.collection('calls').doc(_callId);

  void _setPhase(CallPhase phase) {
    if (_phase == CallPhase.ended || _phase == phase) return;
    _phase = phase;
    if (phase == CallPhase.active) _connectedAt ??= DateTime.now();
    notifyListeners();
  }

  void toggleMute() {
    _muted = !_muted;
    _applyMute();
  }

  void setOnHold(bool on) {
    _onHold = on;
    if (_accepted) _ref.update({'held_by': on ? FirebaseAuth.instance.currentUser?.uid : null}).ignore();
    _applyMute();
  }

  void _applyMute() {
    for (final track in _mic?.getAudioTracks() ?? const <MediaStreamTrack>[]) {
      track.enabled = !_muted && !_onHold;
    }
    for (final track in _voice) {
      track.enabled = !_onHold;
    }
    if (_phase != CallPhase.ended) notifyListeners();
  }

  void toggleSpeaker() {
    _speakerOn = !_speakerOn;
    _applySpeaker();
    notifyListeners();
  }

  /// Off means the earpiece, or a connected headset. Without this Android
  /// starts every call on the loudspeaker.
  Future<void> _applySpeaker() async {
    if (kIsWeb) return;
    try {
      await Helper.setSpeakerphoneOn(_speakerOn);
    } catch (_) {
      // Desktop has no earpiece.
    }
  }

  /// Ends the call on this phone at once, internet or not. The returned
  /// future is the other person being told; only signing out waits for it.
  Future<void> hangUp() {
    if (_phase == CallPhase.ended) return Future.value();
    final telling = _placed || !_isCaller ? _tell(_accepted ? 'ended' : (_isCaller ? 'missed' : 'declined')) : Future<void>.value();
    _finish(_accepted ? CallEnd.hungUp : CallEnd.cancelled);
    return telling;
  }

  Future<void> _tell(String status, [DocumentReference<Map<String, dynamic>>? ref]) async {
    final call = ref ?? _ref;
    try {
      await call.update({'status': status, 'ended_at': FieldValue.serverTimestamp()});
    } catch (_) {
      // Answered as the caller gave up: without this the other phone would
      // stay on "Connecting…" until its time runs out.
      if (status == 'missed') await _tell('ended', call);
    }
  }

  /// After [wait], tells the other phone and ends the call.
  void _limit(Duration wait, String? status, CallEnd end) {
    _timer?.cancel();
    _timer = Timer(wait, () {
      if (status != null) _tell(status);
      _finish(end);
    });
  }

  void _finish(CallEnd end) {
    if (_phase == CallPhase.ended) return;
    _endedAt = DateTime.now();
    _end = end;
    _phase = CallPhase.ended;
    if (_isCaller && _placed && end != CallEnd.tooMany) _log(wasConnected ? talkedLine : (end == CallEnd.declined ? declinedLine : missedLine));
    CallService.instance._over(this);
    unawaited(NativeCall.end(nativeId));
    unawaited(_release());
    notifyListeners();
  }

  /// One line in the chat per call: the caller writes it.
  void _log(String outcome) =>
      ChatService.instance.logCall(requestId, callId: _callId, amRequester: _amRequester, seconds: talkSeconds, outcome: outcome).ignore();

  Future<void> _release() async {
    await _dropPeer();
    final mic = _opening;
    _mic = _opening = null;
    try {
      if (mic != null) await releaseMicrophone(await mic);
      if (_rendererReady) {
        _rendererReady = false;
        await remoteRenderer.dispose();
      }
    } catch (_) {}
  }

  /// Forgets the connection but keeps the microphone.
  Future<void> _dropPeer() async {
    _timer?.cancel();
    _repair?.cancel();
    final subs = [..._subs];
    _subs.clear();
    _outbox.clear();
    _voice = const [];
    _remoteSdp = null;
    _hearing = _sending = false;
    final pc = _pc;
    _pc = null;
    for (final sub in subs) {
      unawaited(sub.cancel());
    }
    if (pc != null) await _discard(pc);
  }

  static Future<void> _discard(RTCPeerConnection pc) async {
    try {
      await pc.close();
      await pc.dispose();
    } catch (_) {}
  }

  /// One attempt at setting the call up. The end of the call, or a newer
  /// attempt, makes an older one stop at its next step.
  Future<void> _run(Future<void> Function(int attempt) steps) async {
    final attempt = ++_attempt;
    try {
      await steps(attempt);
    } catch (e) {
      if (_stale(attempt)) return;
      final end = switch (e) {
        _Stop(:final end?) => end,
        FirebaseException(code: 'permission-denied') => _isCaller ? CallEnd.matchOver : CallEnd.gone,
        _ => _isCaller ? CallEnd.notStarted : CallEnd.lost,
      };
      // Picked up, but it can't go on: the caller must not wait for nothing.
      // "Declined" only stops the ringing: "ended" would also cut off this
      // account's other phone, if that one has answered.
      if (!_isCaller && (end == CallEnd.noMic || end == CallEnd.lost)) unawaited(_tell(_accepted ? 'ended' : 'declined'));
      _finish(end);
    } finally {
      if (_phase == CallPhase.ended) await _release();
    }
  }

  bool _stale(int attempt) => attempt != _attempt || _phase == CallPhase.ended;

  /// Calls the other person on this request.
  Future<void> _place(int attempt) async {
    final request = (await _request.get().timeout(kActionTimeout)).data();
    final me = FirebaseAuth.instance.currentUser?.uid;
    _amRequester = request?['requester_uid'] == me;
    final peer = request?[_amRequester ? 'matched_donor_id' : 'requester_uid'] as String?;
    if (request == null || peer == null || !canStartCall(request)) throw const _Stop(CallEnd.matchOver);
    _peerUid = peer;
    await _openPeer(attempt);
    final offer = await _pc!.createOffer();
    await _pc!.setLocalDescription(offer);
    if (_stale(attempt)) throw const _Stop();
    final ref = _ref;
    _placing = true;
    _limit(kActionTimeout, null, CallEnd.notStarted);
    // A transaction never waits in the phone's outbox: a call tapped with no
    // internet must not ring the other person later.
    try {
      await FirebaseFirestore.instance.runTransaction((tx) async {
        tx.set(ref, {
          'caller_uid': me,
          'callee_uid': peer,
          'caller_name': request[_amRequester ? 'requester_name' : 'matched_donor_name'],
          'status': 'ringing',
          'offer': offer.toMap(),
          'created_at': FieldValue.serverTimestamp(),
          'purge_at': _callPurgeAt(),
        });
      });
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
      // It already rings if only the reply to a first try got lost: the rules
      // don't let a retry write it again. No such call: refused here too.
      await ref.get(const GetOptions(source: Source.server));
    }
    if (_stale(attempt)) {
      // Given up, or joined their call, while this one was on its way.
      unawaited(_tell(_phase == CallPhase.ended ? 'missed' : 'ended', ref));
      if (_phase == CallPhase.ended) _log(missedLine);
      throw const _Stop();
    }
    _placed = true;
    _limit(callRingTimeout, 'missed', CallEnd.noAnswer);
    _setPhase(CallPhase.ringing);
    _watch();
    _sendCandidates();
  }

  /// Picks up the call document [callId].
  Future<void> _answer(int attempt) async {
    _watch();
    final reading = _ref.get()..ignore();
    await _openPeer(attempt);
    final call = (await reading).data();
    CallEnd over(Object? status) => status == 'accepted' ? CallEnd.elsewhere : CallEnd.gone;
    if (call == null || call['status'] != 'ringing') throw _Stop(over(call?['status']));
    if (_stale(attempt)) throw const _Stop();
    await _hear(call['offer']);
    final answer = await _pc!.createAnswer();
    await _pc!.setLocalDescription(answer);
    final ref = _ref;
    // Two phones on one account, or the caller giving up in the same second:
    // exactly one of them gets this call.
    await Backend.instance.act((tx) async {
      final now = (await tx.get(ref)).data();
      if ((now?['answer'] as Map?)?['sdp'] == answer.sdp) return; // a first try did arrive, only its reply got lost
      if (now?['status'] != 'ringing') throw _Stop(over(now?['status']));
      tx.update(ref, {'answer': answer.toMap(), 'status': 'accepted', 'answered_at': FieldValue.serverTimestamp()});
    });
    if (_stale(attempt)) {
      unawaited(_tell('ended', ref));
      throw const _Stop();
    }
    _accepted = true;
    _limit(callConnectTimeout, 'ended', CallEnd.lost);
    _setPhase(CallPhase.connecting);
    _sendCandidates();
    // Not before the call is ours: this account's other phone may be answering
    // too, and a caller reached by both mixes them up and hears neither.
    _hearCandidates();
  }

  /// Both people tapped Call and theirs stands: this call becomes the answer
  /// to it, with the microphone already open.
  Future<void> _join(String theirs) async {
    if (_placing || _accepted) unawaited(_tell('ended'));
    unawaited(NativeCall.end('$requestId/$theirs')); // it may be ringing outside the app
    _attempt++; // stops the attempt that was placing this call
    await _dropPeer();
    if (_phase == CallPhase.ended) return;
    _callId = theirs;
    _isCaller = _placing = _placed = _accepted = false;
    _setPhase(CallPhase.connecting);
    await _run(_answer);
  }

  Future<void> _openPeer(int attempt) async {
    if (kIsWeb && !_rendererReady) {
      await remoteRenderer.initialize();
      _rendererReady = true;
    }
    final servers = CallService.instance.iceServers(requestId);
    try {
      _mic = await (_opening ??= navigator.mediaDevices.getUserMedia({'audio': true, 'video': false}));
    } catch (_) {
      throw const _Stop(CallEnd.noMic);
    }
    if (_stale(attempt)) throw const _Stop();
    _applyMute();
    await _applySpeaker();
    if (_stale(attempt)) throw const _Stop(); // else Android keeps a call that is over
    // Only now does Android let the notification keep the microphone on. Once
    // per call: told twice, Android asks "end your call?" on top of it.
    if (!_onPhone) unawaited(NativeCall.start(nativeId, peerName));
    _onPhone = true;

    final pc = await createPeerConnection({
      'iceServers': await servers,
      'sdpSemantics': 'unified-plan',
      // Keeps looking for a path when Wi-Fi hands over to mobile data.
      'continualGatheringPolicy': 'gather_continually',
    });
    if (_stale(attempt)) {
      await _discard(pc);
      throw const _Stop();
    }
    _pc = pc;
    for (final track in _mic!.getTracks()) {
      await pc.addTrack(track, _mic!);
    }
    pc.onTrack = (event) {
      if (event.streams.isEmpty) return;
      _voice = event.streams.first.getAudioTracks();
      if (_rendererReady) remoteRenderer.srcObject = event.streams.first;
    };
    pc.onIceCandidate = (candidate) {
      if (candidate.candidate == null || !identical(pc, _pc)) return;
      _sending ? _send(candidate) : _outbox.add(candidate);
    };
    // Some platforms (notably Safari) only report the ICE state reliably.
    pc.onIceConnectionState = (state) {
      if (!identical(pc, _pc)) return;
      switch (state) {
        case RTCIceConnectionState.RTCIceConnectionStateConnected || RTCIceConnectionState.RTCIceConnectionStateCompleted:
          _onUp();
        case RTCIceConnectionState.RTCIceConnectionStateDisconnected:
          _onDown(const Duration(seconds: 4));
        case RTCIceConnectionState.RTCIceConnectionStateFailed:
          _onDown(Duration.zero);
        default:
          break;
      }
    };
    pc.onConnectionState = (state) {
      if (!identical(pc, _pc)) return;
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) _onUp();
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) _onDown(Duration.zero);
    };
  }

  void _onUp() {
    if (_phase == CallPhase.ended) return;
    _timer?.cancel();
    _repair?.cancel();
    if (!wasConnected) unawaited(NativeCall.connected(nativeId));
    _setPhase(CallPhase.active);
  }

  /// The connection dropped. It often comes back by itself (a lift, Wi-Fi to
  /// mobile data); if it hasn't after [patience], the caller offers a new one.
  void _onDown(Duration patience) {
    if (_phase == CallPhase.active) {
      _setPhase(CallPhase.reconnecting);
      _limit(callConnectTimeout, 'ended', CallEnd.lost);
    }
    if (!_isCaller || _phase == CallPhase.ended) return;
    _repair?.cancel();
    _repair = Timer(patience, _offerAgain);
  }

  Future<void> _offerAgain() async {
    final pc = _pc;
    if (pc == null) return;
    try {
      // An offer they haven't answered yet still stands.
      if (await pc.getSignalingState() == RTCSignalingState.RTCSignalingStateHaveLocalOffer) return;
      await pc.restartIce();
      final offer = await pc.createOffer();
      await pc.setLocalDescription(offer);
      await _ref.update({'offer': offer.toMap()});
    } catch (_) {
      // The 30-second limit ends the call if nothing helps.
    }
  }

  /// Applies the other side's offer or answer, once. True if it was new.
  Future<bool> _hear(Object? description) async {
    final sdp = description is Map ? description['sdp'] as String? : null;
    final pc = _pc;
    if (sdp == null || pc == null || sdp == _remoteSdp) return false;
    _remoteSdp = sdp;
    await pc.setRemoteDescription(RTCSessionDescription(sdp, (description! as Map)['type'] as String?));
    if (_isCaller && identical(pc, _pc)) _hearCandidates();
    return true;
  }

  /// The other side's network addresses: from here on the two phones look for
  /// each other. After [_hear]: WebRTC drops addresses that arrive before it.
  void _hearCandidates() {
    if (_hearing) return;
    _hearing = true;
    _subs.add(_ref.collection(_isCaller ? 'callee_candidates' : 'caller_candidates').snapshots().listen((snap) {
      for (final change in snap.docChanges) {
        final c = change.doc.data();
        if (change.type != DocumentChangeType.added || c == null) continue;
        _pc?.addCandidate(RTCIceCandidate(c['candidate'] as String?, c['sdpMid'] as String?, c['sdpMLineIndex'] as int?)).ignore();
      }
    }, onError: (_) {}));
  }

  void _send(RTCIceCandidate candidate) => _ref
      .collection(_isCaller ? 'caller_candidates' : 'callee_candidates')
      .add({...candidate.toMap(), 'purge_at': _callPurgeAt()})
      .ignore();

  void _sendCandidates() {
    _sending = true;
    _outbox.forEach(_send);
    _outbox.clear();
  }

  void _watch() {
    _subs.add(_ref.snapshots().listen((snap) => _onCallDoc(snap).ignore(), onError: (_) => hangUp()));
    // Cancelled, backed out, blocked or expired: the call ends with the match.
    _subs.add(_request.snapshots().listen((snap) {
      final request = snap.data();
      if (snap.metadata.isFromCache) return; // may be older than the match
      if (request == null || !canStayOnCall(request)) hangUp();
    }, onError: (_) => hangUp()));
  }

  Future<void> _onCallDoc(DocumentSnapshot<Map<String, dynamic>> snap) async {
    final call = snap.data();
    if (snap.id != _callId || (call == null && snap.metadata.isFromCache)) return;
    if (call == null) return _finish(_accepted ? CallEnd.hungUp : CallEnd.gone);
    final end = callEndFrom(call, isCaller: _isCaller, accepted: _accepted);
    if (end != null) return _finish(end);
    if (call['status'] != 'accepted') return;
    final theyHold = ![null, FirebaseAuth.instance.currentUser?.uid].contains(call['held_by']);
    if (theyHold != _theyHold) {
      _theyHold = theyHold;
      notifyListeners();
    }
    if (_isCaller) {
      if (_phase == CallPhase.ringing) {
        _accepted = true;
        _limit(callConnectTimeout, 'ended', CallEnd.lost);
        _setPhase(CallPhase.connecting);
      }
      await _hear(call['answer']);
    } else if (_accepted && await _hear(call['offer'])) {
      // The caller is repairing a dropped connection.
      final answer = await _pc!.createAnswer();
      await _pc!.setLocalDescription(answer);
      await _ref.update({'answer': answer.toMap()});
    }
  }

  /// A headset, a car, or a normal call that replaced this one can end it on
  /// the phone's side, which only tells when asked.
  Future<void> _watchPhone() async {
    var seen = 0;
    while (NativeCall.supported && _phase != CallPhase.ended) {
      await Future<void>.delayed(const Duration(seconds: 1));
      if (await NativeCall.alive(nativeId)) {
        seen++;
      } else if (seen >= 3) {
        unawaited(hangUp());
      } else {
        seen = 0; // this phone doesn't register app calls
      }
    }
  }
}

/// In-app voice calls (no phone numbers involved). Audio is peer-to-peer
/// WebRTC; Firestore only carries the handshake under
/// `requests/{id}/calls/{callId}`, open to the two people on that matched
/// request (see firestore.rules). Nothing is recorded.
///
/// A call document goes `ringing` → `accepted` → `ended`, or from `ringing`
/// to `declined`, `missed` or `busy`; the rules allow no other move, so when
/// two phones act in the same second the first one counts.
///
/// While the app is on screen, [incomingCalls] rings in-app (LiveEventsHost).
/// Otherwise the onCallCreated Cloud Function pushes to the callee and
/// [NativeCall] shows the phone's own ringing page.
class CallService {
  CallService._();
  static final CallService instance = CallService._();

  final _edge = EdgeClient();
  String? _iceUid;
  DateTime? _iceExpires;
  List<Map<String, dynamic>>? _cachedIce;

  Future<List<Map<String, dynamic>>> iceServers(String requestId) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null || kEdgeUrl.isEmpty) return callIceServers;
    if (_iceUid == uid &&
        _iceExpires != null &&
        DateTime.now().isBefore(_iceExpires!)) {
      return _cachedIce!;
    }
    _cachedIce = null;
    _iceExpires = null;
    _iceUid = uid;
    try {
      final remote = await _edge.json(
        'POST',
        '/ice',
        body: {'requestId': requestId},
        timeout: const Duration(seconds: 3),
      );
      final servers = mergeIceServers(remote['iceServers']);
      final ttl = remote['ttlS'];
      if (servers.length > callIceServers.length &&
          ttl is num &&
          ttl.isFinite &&
          ttl > 300) {
        _cachedIce = servers;
        _iceExpires = DateTime.now().add(
          Duration(seconds: ttl.toInt().clamp(301, 3600) - 300),
        );
      }
      return servers;
    } catch (_) {
      return callIceServers;
    }
  }

  final _db = FirebaseFirestore.instance;
  String get _uid => FirebaseAuth.instance.currentUser!.uid;
  DocumentReference<Map<String, dynamic>> _doc(IncomingCall call) => _db.doc('requests/${call.requestId}/calls/${call.callId}');

  /// The one call this phone is on.
  final live = ValueNotifier<ActiveCall?>(null);
  ActiveCall? get active => live.value;
  StreamSubscription<List<IncomingCall>>? _others;

  /// Calls ringing for the signed-in user right now, across all their
  /// matched requests. Only what the server says: in this phone's own copy a
  /// call that was given up while the app was closed still rings.
  Stream<List<IncomingCall>> incomingCalls() => _db
      .collectionGroup('calls')
      .where('callee_uid', isEqualTo: _uid)
      .where('status', isEqualTo: 'ringing')
      .snapshots(includeMetadataChanges: true)
      .where((snap) => !snap.metadata.isFromCache)
      .asyncMap((snap) async => [
            for (final d in snap.docs)
              if (looksFresh((d.data()['created_at'] as Timestamp?)?.toDate(), DateTime.now()) || await _ringsByServerClock(d.reference))
                IncomingCall(requestId: d.reference.parent.parent!.id, callId: d.id, callerName: d.data()['caller_name'] as String? ?? 'Someone'),
          ]);

  /// The caller's phone died, or this phone's clock is wrong. The rules let
  /// a call be marked missed only once it has rung for 40 seconds of server
  /// time, so a refusal means it is ringing now. A transaction, so a refused
  /// write never flickers through the listener that asked.
  Future<bool> _ringsByServerClock(DocumentReference<Map<String, dynamic>> ref) async {
    try {
      await _db
          .runTransaction((tx) async => tx.update(ref, {'status': 'missed', 'ended_at': FieldValue.serverTimestamp()}))
          .timeout(kActionTimeout);
      return false;
    } on FirebaseException catch (e) {
      return e.code == 'permission-denied';
    } catch (_) {
      return false;
    }
  }

  /// Read from the server. False too when this phone may not see the call:
  /// signed out, or signed in as someone else. Unsure (no connection): true.
  Future<bool> isRinging(IncomingCall call) async {
    try {
      return (await _doc(call).get(const GetOptions(source: Source.server)).timeout(kActionTimeout)).data()?['status'] == 'ringing';
    } catch (e) {
      return !(e is FirebaseException && e.code == 'permission-denied');
    }
  }

  /// Calls the other person on [requestId]. Returns at once: the
  /// [ActiveCall] says how far it is. If a call is already on, returns that.
  ActiveCall startCall({required String requestId, required String peerName}) =>
      active ?? _begin(ActiveCall._(requestId, _db.collection('requests/$requestId/calls').doc().id, peerName, isCaller: true));

  ActiveCall answer(IncomingCall call) =>
      active ?? _begin(ActiveCall._(call.requestId, call.callId, call.callerName, isCaller: false));

  ActiveCall _begin(ActiveCall call) {
    live.value = call;
    _announce();
    if (FirebaseAuth.instance.currentUser != null) _others = incomingCalls().listen(_onOthers, onError: (_) {});
    unawaited(call._run(call.isCaller ? call._place : call._answer));
    unawaited(call._watchPhone());
    return call;
  }

  void _over(ActiveCall call) {
    if (!identical(active, call)) return;
    _others?.cancel();
    _others = null;
    live.value = null;
    _announce();
  }

  /// A call that comes in during this one.
  void _onOthers(List<IncomingCall> calls) {
    for (final other in calls) {
      final mine = active;
      if (mine == null || other.callId == mine.callId) continue;
      if (other.requestId != mine.requestId) {
        close(other, 'busy');
      } else if (!mine.isCaller) {
        _joinNewer(mine, other.callId).ignore();
      } else if (!(mine._placing && !mine._accepted && keepsOwnCall(_uid, mine._peerUid))) {
        unawaited(mine._join(other.callId)); // both tapped Call, or their app restarted
      }
    }
  }

  /// The same person calls again while this phone answers them or talks to
  /// them. An older call that still rings is what their phone left behind when
  /// it died: that one must not take over.
  Future<void> _joinNewer(ActiveCall mine, String theirs) async {
    final ours = mine.callId;
    final [mineAt, theirsAt] = [
      for (final call in await Future.wait([mine._ref.get(), mine._ref.parent.doc(theirs).get()])) call.data()?['created_at'] as Timestamp?,
    ];
    if (mineAt == null || theirsAt == null || theirsAt.compareTo(mineAt) <= 0) return;
    if (identical(active, mine) && mine.callId == ours) await mine._join(theirs);
  }

  /// Declines, misses or answers "busy" to a call this phone isn't on. The
  /// rules refuse a move the call can no longer make, so a late one is
  /// harmless.
  Future<void> close(IncomingCall call, String status) =>
      _doc(call).update({'status': status, 'ended_at': FieldValue.serverTimestamp()}).catchError((_) {});

  /// Before signing out or deleting the account: the other person hears the
  /// call end while this account may still say so.
  Future<void> endForSignOut() async {
    await active?.hangUp().timeout(const Duration(seconds: 3), onTimeout: () {});
  }

  /// This phone's call covers [other]: it is that call, it joins that call, or
  /// it answers it "busy". Not while an older call of the same person is still
  /// being answered: they gave that one up, so the new one must ring.
  bool _covers(IncomingCall other) {
    final mine = active;
    return mine != null &&
        (mine.nativeId == other.nativeId || mine.callId == other.callId || mine.requestId != other.requestId || mine._isCaller || mine._accepted);
  }

  // A push during a call is handled by another isolate, which can't see
  // [live]. This one answers it, for as long as it is really running.
  static const _liveName = 'rakta_bandhan_live_call';
  RawReceivePort? _livePort;

  void _announce() {
    if (kIsWeb) return;
    IsolateNameServer.removePortNameMapping(_liveName);
    _livePort?.close();
    _livePort = null;
    if (active == null) return;
    final port = RawReceivePort((List<Object?> ask) {
      final other = IncomingCall.fromNativeId(ask.last as String?);
      (ask.first! as SendPort).send(other != null && _covers(other));
    });
    IsolateNameServer.registerPortWithName(port.sendPort, _liveName);
    _livePort = port;
  }

  /// True when the app itself takes care of [call] ([_covers]); asked from the
  /// push isolate.
  static Future<bool> inApp(IncomingCall call) async {
    final app = IsolateNameServer.lookupPortByName(_liveName);
    if (app == null) return false;
    final reply = ReceivePort();
    app.send([reply.sendPort, call.nativeId]);
    final live = await reply.first.timeout(const Duration(seconds: 1), onTimeout: () => false);
    reply.close();
    return live == true;
  }
}
