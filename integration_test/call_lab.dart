// The real app, already signed in and steerable from a script, for what
// `flutter test` can't do: calls while the app is closed, locked or in the
// background (tool/call_states_test.py), and two people tapping in the same
// second or with no internet (tool/app_states_test.py), with a second real
// person on the other end. Not a test itself, and never in a store build: it
// refuses to start unless it is a debug build on the Firebase emulators.
//
// The Android emulator is `lab_me`; a headless Chrome with a fake microphone
// is `lab_other`, or whoever ?as= says (with ?name= for that person's second
// phone). A script writes {n, do} to lab/{name} in the Firestore emulator;
// this answers with what the app is doing in lab_state/{name}.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'package:rakta_bandhan/main.dart' as app;
import 'package:rakta_bandhan/screens/call_screen.dart';
import 'package:rakta_bandhan/screens/chat_screen.dart';
import 'package:rakta_bandhan/screens/create_request_screen.dart';
import 'package:rakta_bandhan/screens/match_contact_screen.dart';
import 'package:rakta_bandhan/screens/matching_screen.dart';
import 'package:rakta_bandhan/screens/request_detail_screen.dart';
import 'package:rakta_bandhan/screens/tracking_screen.dart';
import 'package:rakta_bandhan/services/account_service.dart';
import 'package:rakta_bandhan/services/backend.dart';
import 'package:rakta_bandhan/services/call_service.dart';
import 'package:rakta_bandhan/widgets/logout_flow.dart';

const _host = String.fromEnvironment('EMULATOR_HOST', defaultValue: '10.0.2.2');
const _docs = 'http://$_host:8080/v1/projects/rakta-bandhan-india/databases/(default)/documents';
const _owner = {'Authorization': 'Bearer owner', 'Content-Type': 'application/json'};
final _uid = kIsWeb ? Uri.base.queryParameters['as'] ?? 'lab_other' : 'lab_me';
final _name = (kIsWeb ? Uri.base.queryParameters['name'] : null) ?? _uid;

Future<void> main() async {
  if (!kDebugMode || !const bool.fromEnvironment('USE_EMULATORS')) throw StateError('Emulators only.');
  WidgetsFlutterBinding.ensureInitialized();
  await initFirebase();
  if (FirebaseAuth.instance.currentUser == null) {
    // The Auth emulator takes a plain JSON "token".
    await FirebaseAuth.instance.signInWithCustomToken('{"uid":"$_uid","claims":{"login":"email_otp"}}');
  }
  await app.main();
  // Some calls are over between two looks (no microphone).
  _last = CallService.instance.active;
  CallService.instance.live.addListener(() => _last = CallService.instance.active ?? _last);
  Timer.periodic(const Duration(milliseconds: 500), (_) => _step());
}

StatefulElement? _find(bool Function(StatefulElement) wanted) {
  StatefulElement? found;
  void visit(Element e) {
    if (e is StatefulElement && wanted(e)) found ??= e;
    if (found == null) e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement!.visitChildren(visit);
  return found;
}

NavigatorState get _navigator => _find((e) => e.state is NavigatorState)!.state as NavigatorState;

bool _busy = false;
int? _done;
ActiveCall? _last;
String _result = '';

Future<void> _step() async {
  if (_busy) return;
  _busy = true;
  try {
    final command = jsonDecode((await http.get(Uri.parse('$_docs/lab/$_name'), headers: _owner)).body)['fields'] as Map?;
    final n = int.tryParse('${command?['n']?['integerValue']}');
    // What was asked before this start is not for this start.
    if (n != null && n != _done) {
      if (_done != null) await _run('${command!['do']['stringValue']}');
      _done = n;
    }
    final call = _last = CallService.instance.active ?? _last;
    final ringing = _find((e) => e.widget is IncomingCallScreen)?.widget as IncomingCallScreen?;
    final state = {
      'done': '$_done',
      'phase': call?.phase.name ?? 'none',
      'end': call?.end?.name ?? '',
      'call': call?.callId ?? '',
      'talk': '${call?.talkSeconds ?? ''}',
      'live': '${CallService.instance.active != null}',
      'hold': '${call?.theyHold ?? false}',
      'rings': '${ringing != null}',
      'ringing': ringing?.incoming.callId ?? '',
      // Too short-lived for a script that reads the screen.
      'note': '${_find((e) => e.widget is SnackBar || '${e.widget.runtimeType}' == '_Banner') != null}',
      'app': '${WidgetsBinding.instance.lifecycleState?.name}',
      'result': _result,
    };
    await http.patch(Uri.parse('$_docs/lab_state/$_name'),
        headers: _owner, body: jsonEncode({'fields': state.map((k, v) => MapEntry(k, {'stringValue': v}))}));
  } catch (_) {
    // Offline is one of the things being tested.
  } finally {
    _busy = false;
  }
}

/// What a button does, without the button.
Future<String> _tap(String button, String id) async {
  final backend = Backend.instance;
  try {
    await switch (button) {
      'accept' => backend.acceptRequest(id),
      'cancel' => backend.cancelRequest(id),
      'release' => backend.releaseMatch(id),
      'donated' => backend.donorConfirmDonation(id),
      'received' => backend.requesterConfirmDonation(id),
      _ => backend.requestStream(id).first.then((r) => backend.expireIfStale(id, r!)),
    };
    return 'ok';
  } catch (e) {
    return '${e.runtimeType}';
  }
}

Future<void> _until(String ms) => Future.delayed(DateTime.fromMillisecondsSinceEpoch(int.parse(ms)).difference(DateTime.now()));

Future<void> _run(String command) async {
  final calls = CallService.instance;
  final [action, ...args] = command.split(' ');
  final id = args.firstOrNull ?? 'lab_req';
  switch (action) {
    case 'tap':
      // tap <button> <request> <when, in ms> <how many times at once>
      final [button, request, at, times] = args;
      await _until(at);
      _result = (await Future.wait([for (var i = 0; i < int.parse(times); i++) _tap(button, request)])).join('+');
    case 'show':
      // show <screen> <request> [<when, in ms>]
      final [screen, request, ...later] = args;
      if (later case [final at]) await _until(at);
      _navigator.popUntil((r) => r.isFirst);
      unawaited(_navigator.push(MaterialPageRoute<void>(
        builder: (_) => switch (screen) {
          'chat' => ChatScreen(requestId: request),
          'track' => TrackingScreen(requestId: request),
          'match' => MatchContactScreen(requestId: request),
          'detail' => RequestDetailScreen(requestId: request),
          'searching' => MatchingScreen(requestId: request, bloodGroup: 'A+', urgency: 'urgent'),
          _ => const CreateRequestScreen(like: {'blood_group': 'A+', 'units_needed': 2, 'urgency': 'urgent', 'location_label': 'Test hospital', 'lat': 13.08, 'lng': 80.27}),
        },
      )));
    case 'call':
      // call [<request> <when, in ms> [<hang up after, in ms>]]
      if (args case [_, final at, ...]) await _until(at);
      final call = calls.startCall(requestId: id, peerName: 'Lab person');
      unawaited(showCall(_navigator, call));
      if (args case [_, _, final ms]) {
        await Future<void>.delayed(Duration(milliseconds: int.parse(ms)));
        await call.hangUp();
      }
    case 'answer':
      // Hung up a moment before: there is nothing left to answer.
      final ringing = (await calls.incomingCalls().first).firstOrNull;
      if (ringing != null) unawaited(showCall(_navigator, calls.answer(ringing)));
    case 'decline':
      await calls.close((await calls.incomingCalls().first).first, 'declined');
    case 'hangup':
      await calls.active?.hangUp();
    case 'copy':
      // For a paste: a script can't type Tamil.
      await Clipboard.setData(ClipboardData(text: args.join(' ')));
    case 'logout':
      unawaited(confirmAndLogOut(_navigator.context, isLoading: false, setLoading: (_) {}));
    case 'delete':
      await AccountService.instance.deleteMyAccount();
  }
}
