import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rakta_bandhan/screens/login_code_screen.dart';
import 'package:rakta_bandhan/screens/login_screen.dart' show friendlyAuthError;
import 'package:rakta_bandhan/services/backend.dart';
import 'package:rakta_bandhan/widgets/rb_icon.dart';
import 'package:rakta_bandhan/widgets/settings_snack_bar.dart';

FirebaseFunctionsException _error(String code, String message) => FirebaseFunctionsException(code: code, message: message);

void main() {
  test('our own sentences reach the user; raw network errors do not', () {
    expect(friendlyAuthError(_error('failed-precondition', 'This code has expired. Ask for a new one.')), 'This code has expired. Ask for a new one.');
    expect(friendlyAuthError(_error('resource-exhausted', 'Too many codes for this email today. Try again tomorrow.')), 'Too many codes for this email today. Try again tomorrow.');
    expect(friendlyAuthError(_error('unavailable', 'We couldn’t send the email. Check the address and try again.')), 'We couldn’t send the email. Check the address and try again.');
    expect(friendlyAuthError(_error('unavailable', 'Unable to resolve host "x.net": No address associated with hostname')), contains('Check your connection'));
    expect(friendlyAuthError(_error('resource-exhausted', 'RESOURCE_EXHAUSTED')), contains('Wait a few minutes'));
  });

  test('a number counts as confirmed only while it is the number on the profile', () {
    expect(Backend.phoneConfirmed({'phone': '9876543210', 'phone_verified_for': '9876543210'}), isTrue);
    expect(Backend.phoneConfirmed({'phone': '9876543211', 'phone_verified_for': '9876543210'}), isFalse);
    expect(Backend.phoneConfirmed({'phone': '9876543210'}), isFalse);
    expect(Backend.phoneConfirmed({'phone': ''}), isFalse);
    expect(Backend.phoneConfirmed(null), isFalse);
  });

  testWidgets('the sixth digit submits; a refused code shows why and clears the boxes', (tester) async {
    final tried = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: CodeEntryScreen(
        destination: 'WhatsApp on ••••• ••210',
        icon: RbGlyph.phone,
        backTooltip: 'Not now',
        help: 'help',
        note: 'note',
        onResend: () async => 30,
        onVerify: (code) async {
          tried.add(code);
          throw _error('permission-denied', 'That code isn’t right. 4 tries left.');
        },
      ),
    ));
    expect(find.textContaining('WhatsApp on ••••• ••210', findRichText: true), findsOneWidget);
    await tester.enterText(find.byType(TextField), '042137');
    await tester.pump();
    await tester.pump();
    expect(tried, ['042137']);
    expect(find.text('That code isn’t right. 4 tries left.'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('without internet the code stays in the boxes', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: CodeEntryScreen(destination: 'a@b.co', icon: RbGlyph.phone, backTooltip: 'Back', help: 'help', note: 'note', onResend: () async => 30, onVerify: (_) async => throw _error('unavailable', 'UNAVAILABLE')),
    ));
    await tester.enterText(find.byType(TextField), '042137');
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('We couldn’t reach'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '042137');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a long press on the boxes offers Paste, and the whole code goes in', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => switch (call.method) {
          'Clipboard.getData' => {'text': '042137'},
          'Clipboard.hasStrings' => {'value': true},
          _ => null,
        });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final tried = <String>[];
    await tester.pumpWidget(MaterialApp(home: _page(onVerify: (code) async => tried.add(code))));
    await tester.pump();
    await tester.longPress(find.byType(TextField));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Paste').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Paste'));
    await tester.pump();
    await tester.pump();
    expect(tried, ['042137']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('after "Resend code" the boxes wait for the new code', (tester) async {
    await tester.pumpWidget(MaterialApp(home: _page(onVerify: (_) async {}, resendAfterSeconds: 0)));
    await tester.pump();
    final focus = tester.widget<TextField>(find.byType(TextField)).focusNode!..unfocus();
    await tester.pump();
    expect(focus.hasFocus, isFalse);
    await tester.tap(find.text('Resend code'));
    await tester.pump();
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a message with "Open settings" goes away by itself', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(onPressed: () => ScaffoldMessenger.of(context).showSnackBar(openSettingsSnackBar('Location is off')), child: const Text('Go')),
        ),
      ),
    ));
    await tester.tap(find.text('Go'));
    await tester.pumpAndSettle();
    expect(find.text('Open settings'), findsOneWidget);
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(find.text('Open settings'), findsNothing);
  });
}

CodeEntryScreen _page({required Future<void> Function(String) onVerify, int resendAfterSeconds = 30}) => CodeEntryScreen(
      destination: 'me@example.com',
      icon: RbGlyph.mail,
      backTooltip: 'Change email',
      help: 'help',
      note: 'note',
      resendAfterSeconds: resendAfterSeconds,
      onResend: () async => 30,
      onVerify: onVerify,
    );
