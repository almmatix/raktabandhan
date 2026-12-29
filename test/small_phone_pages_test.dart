// Found on a simulated phone 320 dp wide (integration_test/every_page_test.dart):
// cards cut off on "Partner with us", a switch no screen reader could name,
// and menu rows a little too low for a finger.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rakta_bandhan/screens/corporate_partnerships_screen.dart';
import 'package:rakta_bandhan/theme/app_theme.dart';
import 'package:rakta_bandhan/widgets/rb_icon.dart';
import 'package:rakta_bandhan/widgets/rb_ui.dart';

void main() {
  for (final text in [1.0, 1.3, 2.0]) {
    testWidgets('"Partner with us" fits a 320 dp phone with text at $text', (tester) async {
      tester.view.physicalSize = const Size(320, 569);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.lightTheme,
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text)), child: child!),
        home: const CorporatePartnershipsScreen(),
      ));
      expect(tester.takeException(), isNull);
      // For visitors, not notes to ourselves.
      expect(find.textContaining('yours to define'), findsNothing);
      expect(find.textContaining('slot'), findsNothing);
    });
  }

  testWidgets('menu rows are a finger high and the switch says what it is for', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(
        body: Column(children: [
          RbRow(bare: true, icon: RbGlyph.shield, title: 'Privacy policy', onTap: () {}),
          RbSwitch(label: 'Available to donate', value: true, onChanged: (_) {}),
        ]),
      ),
    ));
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    semantics.dispose();
  });
}
