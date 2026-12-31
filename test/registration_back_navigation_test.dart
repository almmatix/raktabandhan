// The first steps after the sign-in code. ConsentScreen is always reached via
// Navigator.pushAndRemoveUntil (login_code_screen.dart), so it is the stack
// root with nothing beneath it: its back arrow must never call a plain
// Navigator.pop(), which would leave a black screen — it signs out and goes to
// LoginScreen (consent_screen.dart, _handleBack). Registration comes after it,
// because nothing about a person may be saved before they agree.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rakta_bandhan/widgets/rb_icon.dart';

import 'package:rakta_bandhan/screens/consent_screen.dart';
import 'package:rakta_bandhan/screens/login_screen.dart';
import 'package:rakta_bandhan/screens/registration_screen.dart';

void main() {
  testWidgets('registration opens only after the person agrees, and back returns to the consent page', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ConsentScreen()));
    final next = find.widgetWithText(ElevatedButton, 'I agree, continue');
    await tester.ensureVisible(next);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.byType(RegistrationScreen), findsNothing, reason: 'the box is not ticked');

    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.byType(RegistrationScreen), findsOneWidget);

    await tester.tap(_glyph(RbGlyph.back));
    await tester.pumpAndSettle();
    expect(find.byType(ConsentScreen), findsOneWidget);
    expect(find.byType(RegistrationScreen), findsNothing);
  });

  testWidgets('a small phone: the button at the bottom shows the mistake at the top', (tester) async {
    tester.view.physicalSize = const Size(320, 569);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: RegistrationScreen()));
    Future<void> register() async {
      final button = find.widgetWithText(ElevatedButton, 'Complete registration');
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    await register();
    expect(find.text('Name is required').hitTestable(), findsOneWidget);
    expect(find.textContaining('Use 3–20'), findsOneWidget, reason: 'the username is missing');
    await tester.enterText(find.byType(TextField).at(0), 'Kavitha Raman');
    await tester.enterText(find.byType(TextField).at(1), 'ab');
    await tester.enterText(find.byType(TextField).at(2), '1234567890');
    await tester.pumpAndSettle(); // the page still moves to what was typed
    expect(find.textContaining('Use 3–20'), findsOneWidget, reason: 'said once, by the field');
    await register();
    expect(find.textContaining('Use 3–20').hitTestable(), findsOneWidget);
  });

  testWidgets('back arrow on the consent page falls back to Login instead of leaving a black screen', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ConsentScreen()));
    await tester.pump();
    expect(Navigator.canPop(tester.element(find.byType(ConsentScreen))), isFalse, reason: 'this screen is always a fresh stack root in the real app');

    await tester.tap(_glyph(RbGlyph.back));
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget, reason: 'backing out must land on Login, not a black/empty screen');
    expect(find.byType(ConsentScreen), findsNothing);
  });

  testWidgets('rapid repeated taps on the back arrow do not double-navigate', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ConsentScreen()));
    await tester.pump();

    await tester.tap(_glyph(RbGlyph.back));
    await tester.tap(_glyph(RbGlyph.back));
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget, reason: 'a second rapid tap must be a no-op, not a second navigation attempt');
  });
}

Finder _glyph(RbGlyph g) => find.byWidgetPredicate((w) => w is RbIcon && w.glyph == g);
