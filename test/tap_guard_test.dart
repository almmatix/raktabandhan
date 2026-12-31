import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rakta_bandhan/widgets/tap_guard.dart';

/// Found by a tester on 31 December: a double tap on "Contact & confirm"
/// called the requester, and one on "Add a testimonial" closed the form.
void main() {
  Future<void> app(WidgetTester tester, void Function(BuildContext) open, {bool animations = true}) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(disableAnimations: !animations);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final guard = TapGuard();
    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [guard],
      builder: (_, child) => guard.around(child!),
      home: Builder(builder: (context) => Scaffold(body: Align(alignment: Alignment.topCenter, child: TextButton(onPressed: () => open(context), child: const Text('Open'))))),
    ));
  }

  Future<void> doubleTap(WidgetTester tester) async {
    final spot = tester.getCenter(find.text('Open'));
    await tester.tapAt(spot);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tapAt(spot);
    await tester.pump();
  }

  for (final animations in [true, false]) {
    testWidgets('a double tap does not press what is on the page it opened (animations: $animations)', (tester) async {
      var calls = 0;
      await app(tester, animations: animations, (context) => Navigator.push(
            context,
            MaterialPageRoute<void>(builder: (_) => Scaffold(body: Align(alignment: Alignment.topCenter, child: TextButton(onPressed: () => calls++, child: const Text('Call'))))),
          ));
      await doubleTap(tester);
      await tester.pumpAndSettle();
      expect(calls, 0);
      await tester.pump(TapGuard.window);
      await tester.tap(find.text('Call'));
      expect(calls, 1, reason: 'and it works a moment later');
    });
  }

  testWidgets('a slow phone that has not drawn the page yet opens it once', (tester) async {
    var opened = 0;
    await app(tester, (context) {
      opened++;
      Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Page'))));
    });
    final spot = tester.getCenter(find.text('Open'));
    await tester.tapAt(spot);
    await tester.binding.delayed(const Duration(milliseconds: 500)); // no frame in between
    await tester.tapAt(spot);
    await tester.pumpAndSettle();
    expect(opened, 1);
    await tester.pump(TapGuard.window);
  });

  testWidgets('a double tap does not close the sheet it opened', (tester) async {
    await app(tester, (context) => showModalBottomSheet<void>(context: context, builder: (_) => const SizedBox(height: 200, child: Text('Form'))));
    await doubleTap(tester);
    await tester.pumpAndSettle();
    expect(find.text('Form'), findsOneWidget);
    await tester.pump(TapGuard.window);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('Form'), findsNothing, reason: 'a tap outside still closes it');
  });
}
