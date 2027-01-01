// What people type by hand, as a tester did on 1 January 2027: a number with
// its country code, an email with one dot too many, a page with a keyboard.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:rakta_bandhan/screens/login_screen.dart';
import 'package:rakta_bandhan/services/backend.dart';
import 'package:rakta_bandhan/services/indian_mobile.dart';
import 'package:rakta_bandhan/widgets/every_minute.dart';
import 'package:rakta_bandhan/widgets/pick_photo.dart';
import 'package:rakta_bandhan/widgets/rb_ui.dart';
import 'package:rakta_bandhan/widgets/say_while.dart';
import 'package:rakta_bandhan/widgets/tap_guard.dart';

class _Age extends StatefulWidget {
  const _Age();
  @override
  State<_Age> createState() => _AgeState();
}

class _AgeState extends State<_Age> with EveryMinute {
  int built = 0;
  @override
  Widget build(BuildContext context) => Text('${built++}', textDirection: TextDirection.ltr);
}

void main() {
  /// One key after the other, as a keyboard does.
  String typed(String text) {
    var value = TextEditingValue.empty;
    for (final key in text.split('')) {
      value = const IndianMobileFormatter().formatEditUpdate(value, TextEditingValue(text: value.text + key));
    }
    return value.text;
  }

  String pasted(String text) => const IndianMobileFormatter().formatEditUpdate(TextEditingValue.empty, TextEditingValue(text: text)).text;

  test('a mobile number keeps its own ten digits, typed or pasted', () {
    for (final text in ['9876543210', '98765 43210', '+91 98765 43210', '+919876543210', '09876543210', '0091 98765-43210']) {
      expect(typed(text), '9876543210', reason: 'typed $text');
      expect(pasted(text), '9876543210', reason: 'pasted $text');
    }
    expect(typed('9198765432'), '9198765432', reason: 'a number that begins with 91');
    expect(typed('+91 9198765432'), '9198765432');
    expect(typed('98765432109'), '9876543210');
  });

  test('dots and digits are no name; one in any script is', () {
    for (final name in ['', '  ', '...', '12345']) {
      expect(validateName(name), isNotNull, reason: name);
    }
    for (final name in ['Arun', 'J. Kumar', 'அருண்', 'प्रिया', 'R2 Devi']) {
      expect(validateName(name), isNull, reason: name);
    }
  });

  test('an email no mail server takes is refused before a code is "sent"', () {
    for (final email in ['ram@gmail..com', '.ram@gmail.com', 'ram@gmail.com.', 'ram.@gmail.com', 'ram@.com', 'ram@gmail']) {
      expect(LoginScreen.emailPattern.hasMatch(email), isFalse, reason: email);
    }
    for (final email in ['ram@gmail.com', 'ram.kumar+blood@mail.co.in']) {
      expect(LoginScreen.emailPattern.hasMatch(email), isTrue, reason: email);
    }
  });

  testWidgets('the keyboard does not come back by itself after another page', (tester) async {
    final guard = TapGuard();
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: navigator, navigatorObservers: [guard], home: const Scaffold(body: TextField())));
    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Page'))));
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.pump(TapGuard.window);
  });

  testWidgets('"9 min ago" moves on, by itself and when the app comes back', (tester) async {
    await tester.pumpWidget(const _Age());
    await tester.pump(const Duration(seconds: 50));
    expect(find.text('0'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
    expect(find.text('1'), findsOneWidget);
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused, AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
    expect(find.text('2'), findsOneWidget);
  });

  testWidgets('a screen reader finds a link under a story by itself', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Column(children: [const Text('A story'), RbLink('Show the posts you hid', onTap: () {})]))));
    expect(find.bySemanticsLabel('Show the posts you hid'), findsOneWidget);
    expect(find.bySemanticsLabel('A story'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('a report says at once that it is on its way, then how it went', (tester) async {
    late BuildContext page;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) {
      page = context;
      return const SizedBox();
    }))));
    for (final (error, said) in [(null, 'Sent'), (TimeoutException(null), kNoConnectionMessage), (StateError('x'), 'Not sent')]) {
      final answer = Completer<void>();
      final went = sayWhile(page, 'Sending…', () => answer.future, done: 'Sent', failed: 'Not sent');
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 9));
      expect(find.text('Sending…'), findsOneWidget);
      error == null ? answer.complete() : answer.completeError(error);
      expect(await went, error == null);
      await tester.pumpAndSettle();
      expect(find.text('Sending…'), findsNothing);
      expect(find.text(said), findsOneWidget);
    }
  });

  // The plugin sometimes says "cancelled" (null) instead of "no camera".
  for (final (name, camera, error, said) in [
    ('a phone without a camera app says so', false, true, true),
    ('a phone without a camera app says so, also when the plugin calls it cancelled', false, false, true),
    ('leaving the camera without a photo says nothing', true, false, false),
  ]) {
    testWidgets(name, (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      const plugin = MethodChannel('plugins.flutter.io/image_picker'), activity = MethodChannel('rakta_bandhan/calls');
      messenger.setMockMethodCallHandler(plugin, (_) async => error ? throw PlatformException(code: 'no_available_camera') : null);
      messenger.setMockMethodCallHandler(activity, (call) async => call.method == 'hasCamera' ? camera : null);
      addTearDown(() {
        messenger.setMockMethodCallHandler(plugin, null);
        messenger.setMockMethodCallHandler(activity, null);
      });
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) => TextButton(onPressed: () => pickPhoto(context, ImageSource.camera), child: const Text('Take a photo'))))));
      await tester.tap(find.text('Take a photo'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Couldn’t open the camera'), said ? findsOneWidget : findsNothing);
    });
  }
}
