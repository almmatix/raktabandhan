import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rakta_bandhan/screens/call_screen.dart';
import 'package:rakta_bandhan/services/call_service.dart';
import 'package:rakta_bandhan/services/native_call.dart';
import 'package:rakta_bandhan/widgets/call_ready_notice.dart';
import 'package:rakta_bandhan/widgets/message_banner.dart';

void main() {
  test('the native ringing page id names the call document, and nothing else does', () {
    const call = IncomingCall(requestId: 'r1', callId: 'c1', callerName: 'Asha');
    expect(call.nativeId, 'r1/c1');
    final back = IncomingCall.fromNativeId(call.nativeId, callerName: 'Asha')!;
    expect((back.requestId, back.callId, back.callerName), ('r1', 'c1', 'Asha'));
    expect(IncomingCall.fromPush({'type': 'call', 'requestId': 'r1', 'callId': 'c1'})!.callerName, 'Someone');
    for (final bad in [null, '', '/', 'r1', 'r1/', '/c1', 'r1/c1/x']) {
      expect(IncomingCall.fromNativeId(bad), isNull, reason: '$bad');
    }
    expect(IncomingCall.fromPush({'type': 'chat', 'requestId': 'r1'}), isNull);
  });

  test('a wrong phone clock, either way, asks the server instead of dropping or ringing a call', () {
    final now = DateTime(2026, 12, 25, 12);
    expect(looksFresh(null, now), isTrue);
    expect(looksFresh(now.subtract(const Duration(seconds: 40)), now), isTrue);
    expect(looksFresh(now.add(const Duration(seconds: 40)), now), isTrue);
    expect(looksFresh(now.subtract(const Duration(minutes: 5)), now), isFalse);
    expect(looksFresh(now.add(const Duration(hours: 5)), now), isFalse);
  });

  test('a call needs a live match; a completed donation does not cut one that is running', () {
    expect(canStartCall({'status': 'matched'}), isTrue);
    expect(canStayOnCall({'status': 'fulfilled'}), isTrue);
    expect(canStartCall({'status': 'fulfilled'}), isFalse);
    for (final status in ['open', 'cancelled', 'expired']) {
      expect(canStayOnCall({'status': status}), isFalse, reason: status);
    }
    expect(canStartCall({'status': 'matched', 'chat_closed_by': 'x'}), isFalse);
    expect(canStayOnCall({'status': 'fulfilled', 'chat_closed_by': 'x'}), isFalse);
  });

  test('when both call at once, both phones pick the same call', () {
    expect(keepsOwnCall('aaa', 'bbb'), isTrue);
    expect(keepsOwnCall('bbb', 'aaa'), isFalse);
  });

  test('each side reads one clear ending from the call document', () {
    CallEnd? end(String status, {bool caller = true, bool accepted = false, String? reason}) =>
        callEndFrom({'status': status, 'end_reason': ?reason}, isCaller: caller, accepted: accepted);
    expect(end('ringing'), isNull);
    expect(end('accepted', accepted: true), isNull);
    expect(end('declined'), CallEnd.declined);
    expect(end('busy'), CallEnd.busy);
    expect(end('missed'), CallEnd.noAnswer);
    expect(end('missed', caller: false), CallEnd.gone);
    expect(end('ended', accepted: true), CallEnd.hungUp);
    expect(end('ended', caller: false), CallEnd.gone);
    expect(end('ended', reason: 'limit'), CallEnd.tooMany);
  });

  test('a call that did not connect says what to do next; one that is simply over closes', () {
    for (final end in CallEnd.values) {
      final text = callEndText(end, 'Asha');
      expect(text.line, isNotEmpty);
      final closes = {CallEnd.hungUp, CallEnd.cancelled, CallEnd.elsewhere}.contains(end);
      expect(text.next == null, closes, reason: '$end');
    }
  });

  test('the chat says how a call ended, to each of the two in their own words', () {
    for (final mine in [true, false]) {
      expect(callLine(talkedLine, seconds: 74, mine: mine), 'Voice call · 1:14');
    }
    expect(callLine(declinedLine, seconds: null, mine: true), 'Call declined');
    expect(callLine(declinedLine, seconds: null, mine: false), 'You declined a voice call');
    expect(callLine(missedLine, seconds: null, mine: true), 'Voice call, no answer');
    expect(callLine(missedLine, seconds: null, mine: false), 'Missed voice call');
  });

  testWidgets('only a person can be replied to', (tester) async {
    late BuildContext page;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) {
      page = context;
      return const SizedBox();
    }))));
    MessageBanner.show(page, name: 'Asha', text: 'On my way', onOpen: () {});
    await tester.pumpAndSettle();
    expect(find.text('Reply'), findsOneWidget);
    MessageBanner.show(page, name: 'Please confirm the donation', text: 'Did it happen?', notice: true, action: 'View', onOpen: () {});
    await tester.pumpAndSettle();
    expect(find.text('Reply'), findsNothing);
    expect(find.text('PC'), findsNothing, reason: 'the initials of a headline');
    expect(find.text('View'), findsOneWidget);
    MessageBanner.clearNotes(page);
    await tester.pumpAndSettle();
  });

  testWidgets('a banner that comes while the app is away waits for the person', (tester) async {
    late BuildContext page;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) {
      page = context;
      return const SizedBox();
    }))));
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    MessageBanner.show(page, name: 'Blood camp', text: 'On Sunday', notice: true, action: 'View', onOpen: () {});
    await tester.pump(const Duration(seconds: 20));
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Blood camp'), findsOneWidget);
    MessageBanner.clearNotes(page);
    await tester.pumpAndSettle();
  });

  testWidgets('no old note lies over a call page', (tester) async {
    late BuildContext page;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) {
      page = context;
      return const SizedBox();
    }))));
    MessageBanner.show(page, name: 'Asha', text: missedLine, onOpen: () {});
    ScaffoldMessenger.of(page).showSnackBar(const SnackBar(content: Text('Missed call from Asha')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Missed'), findsNWidgets(2));
    MessageBanner.clearNotes(page);
    await tester.pumpAndSettle();
    expect(find.textContaining('Missed'), findsNothing);
  });

  testWidgets('the app and the push asking at once ring one call, not two', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    var rung = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('flutter_callkit_incoming'), (call) async {
      if (call.method == 'showCallkitIncoming') rung++;
      return null;
    });
    const call = IncomingCall(requestId: 'r1', callId: 'c1', callerName: 'Asha');
    await tester.runAsync(() async {
      await Future.wait([NativeCall.ring(call), NativeCall.ring(call)]);
      expect(rung, 1);
      final closing = NativeCall.end(call.nativeId); // the app is opened, and rings by itself
      await NativeCall.ring(call); // and is left again
      await closing;
    });
    expect(rung, 2);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Answer that reaches an app Android is restoring, before it listens, still opens the call at once', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      const activity = MethodChannel('rakta_bandhan/calls'), plugin = MethodChannel('flutter_callkit_incoming');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(activity, (_) async => null); // the page was not opened by the answer
      messenger.setMockMethodCallHandler(plugin, (call) async => call.method == 'activeCalls' ? <Object>[] : null);
      messenger.setMockMethodCallHandler(const MethodChannel('flutter_callkit_incoming_events'), (_) async => null);
      final answered = activity.codec.encodeMethodCall(const MethodCall('answered', {'id': 'r1/c1', 'name': 'Asha'}));
      ServicesBinding.instance.channelBuffers.push(activity.name, answered, (_) {});
      final opening = await NativeCall.init();
      expect((opening?.callId, opening?.callerName), ('c1', 'Asha'));
      expect(NativeCall.takePending(), isNull); // not a second time
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('a call moved into the app starts only after the phone reported the end of its ringing', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      const plugin = MethodChannel('flutter_callkit_incoming'), events = 'flutter_callkit_incoming_events', id = 'r1/c1';
      final messenger = tester.binding.defaultBinaryMessenger, told = <String>[];
      messenger.setMockMethodCallHandler(const MethodChannel('rakta_bandhan/calls'), (call) async => call.method == 'alive' ? told.contains('startCall') : null);
      messenger.setMockMethodCallHandler(const MethodChannel(events), (_) async => null);
      messenger.setMockMethodCallHandler(plugin, (call) async {
        told.add(call.method);
        return call.method == 'activeCalls' ? [{'id': id}] : null;
      });
      await NativeCall.init();
      told.clear();
      await NativeCall.end(id);
      final starting = NativeCall.start(id, 'Asha');
      await tester.pump(const Duration(milliseconds: 200));
      expect(told, ['activeCalls', 'endCall']); // else that report would hang up the call being started
      await messenger.handlePlatformMessage(events,
          const StandardMethodCodec().encodeSuccessEnvelope({'event': 'com.hiennv.flutter_callkit_incoming.ACTION_CALL_ENDED', 'body': {'id': id}}), (_) {});
      await starting;
      expect(told, contains('startCall'));
      await tester.pump(const Duration(milliseconds: 200)); // it looks once more whether Android has it
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('hung up while Android is still opening it: the call is ended once it can be, and only then comes the next', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    // As a phone does it: a call takes a moment to open, can't be ended before
    // that, and the next one placed meanwhile brings up "end your other call?".
    final placed = <String>[], open = <String>{};
    var asked = false;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('rakta_bandhan/calls'), (call) async => call.method == 'alive' ? open.contains(call.arguments) : null);
    messenger.setMockMethodCallHandler(const MethodChannel('flutter_callkit_incoming'), (call) async {
      final id = call.arguments is Map ? (call.arguments as Map)['id'] as String? : null;
      switch (call.method) {
        case 'activeCalls':
          return [for (final id in placed) {'id': id}];
        case 'startCall':
          if (placed.isNotEmpty) asked = true;
          placed.add(id!);
          Future<void>.delayed(const Duration(milliseconds: 250), () => open.add(id));
        case 'endCall':
          if (open.remove(id)) placed.remove(id);
      }
      return null;
    });
    await tester.runAsync(() async {
      // As the app does it: nobody waits for the last one before the next.
      for (final (id, talk) in [('r1/a', 50), ('r1/b', 500), ('r1/c', 50)]) {
        NativeCall.start(id, 'Asha').ignore();
        await Future<void>.delayed(Duration(milliseconds: talk));
        NativeCall.end(id).ignore();
      }
      await NativeCall.start('r1/d', 'Asha');
      await Future<void>.delayed(const Duration(milliseconds: 1500)); // it is told once more to end those it didn't have
    });
    debugDefaultTargetPlatformOverride = null;
    expect(asked, isFalse);
    expect(placed, ['r1/d']);
    expect(open, {'r1/d'});
  });

  test('the phone is checked for what would stop a call, most serious first', () {
    CallProblem? problem({bool? notifications = true, bool mic = true, bool full = true, bool restricted = false, String maker = 'google', bool tip = false}) =>
        firstCallProblem(notifications: notifications, health: (mic: mic, restricted: restricted, maker: maker), fullScreen: full, tipSeen: tip);
    expect(problem(), isNull);
    expect(problem(notifications: false, mic: false, full: false, restricted: true), CallProblem.notifications);
    expect(problem(mic: false, full: false), CallProblem.microphone);
    expect(problem(full: false, restricted: true), CallProblem.fullScreen);
    expect(problem(restricted: true, maker: 'xiaomi'), CallProblem.background);
    expect(problem(maker: 'xiaomi'), CallProblem.autostart);
    expect(problem(maker: 'xiaomi', tip: true), isNull);
    expect(firstCallProblem(notifications: null, health: null, fullScreen: true, tipSeen: false), isNull, reason: 'web');
  });

  test('Android 14+ shows no Answer button unless the app asks for the full-screen permission', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    final line = RegExp(r'<uses-permission[^>]*USE_FULL_SCREEN_INTENT[^>]*>').firstMatch(manifest)?.group(0);
    expect(line, isNotNull);
    expect(line, isNot(contains('remove')));
  });
}
