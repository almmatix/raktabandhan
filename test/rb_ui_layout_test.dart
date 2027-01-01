import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rakta_bandhan/theme/app_theme.dart';
import 'package:rakta_bandhan/widgets/blood_group_droplet.dart';
import 'package:rakta_bandhan/widgets/confirm_sheet.dart';
import 'package:rakta_bandhan/widgets/filter_chip_row.dart';
import 'package:rakta_bandhan/widgets/rb_icon.dart';
import 'package:rakta_bandhan/widgets/rb_ui.dart';

/// The shared building blocks must lay out at a small phone width (360px)
/// with long text and no overflow — every redesigned screen leans on them.
void main() {
  testWidgets('shared rows, chips, tabs and panels fit a 360px phone', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    var retried = false;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(
        body: Column(
          children: [
            RbTabBar(tabs: const [('Stories', 0), ("What's new", 0), ('Impact', 3)], selected: 0, onChanged: (_) {}),
            Expanded(
              child: ListView(
                padding: kRbPagePadding,
                children: [
                  const RbSectionLabel('A fairly long section label that should simply wrap or clip'),
                  RbListGroup(
                    children: [
                      RbRow(
                        icon: RbGlyph.bell,
                        title: 'A very long settings row title that would overflow a naive Row layout',
                        subtitle: 'And an equally long subtitle explaining exactly what this setting does on the phone',
                        trailing: RbSwitch(label: 'A switch', value: true, onChanged: (_) {}),
                      ),
                      RbRow(icon: RbGlyph.trash, destructive: true, title: 'Delete my account', onTap: () {}),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Wrap(spacing: 6, children: [RbChip('Verified donor', icon: RbGlyph.verified, tone: RbTone.success), RbChip('Available now')]),
                  const SizedBox(height: 12),
                  RbStatePanel.error(title: "Couldn't load stories", message: 'Check your connection and try again.', onRetry: () => retried = true),
                  const RbAvatar(name: 'Radhika Dhruv'),
                ],
              ),
            ),
          ],
        ),
      ),
    ));

    expect(tester.takeException(), isNull);
    expect(RbAvatar.initialsOf('Radhika Dhruv'), 'RD');
    expect(RbAvatar.initialsOf('  '), '?');
    await tester.ensureVisible(find.text('Try again'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Try again'));
    expect(retried, isTrue);
  });

  testWidgets('links and filter chips are a finger high, named and say which is chosen', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(
        body: Column(
          children: [
            RbLink('Use current location', icon: RbGlyph.locate, onTap: () {}),
            FilterChipRow(chips: [
              FilterChipItem(label: 'All', active: true, onTap: () {}),
              FilterChipItem(label: 'A+', active: false, onTap: () {}),
            ]),
          ],
        ),
      ),
    ));
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    expect(tester.getSemantics(find.text('All')), isSemantics(isButton: true, isSelected: true, label: 'All'));
    semantics.dispose();
  });

  testWidgets('a text box keeps its spoken name after something is typed', (tester) async {
    final semantics = tester.ensureSemantics();
    final name = TextEditingController(), mobile = TextEditingController();
    Widget page({String? error}) => MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: ListView(
              children: [
                RbField('Full name', TextField(controller: name, decoration: InputDecoration(hintText: 'Enter your name', errorText: error))),
                RbField(
                  'Mobile number',
                  TextField(
                    controller: mobile,
                    maxLength: 10,
                    decoration: const InputDecoration(hintText: '10-digit mobile number', prefixText: '+91  ', helperText: 'Never shown', suffixIcon: RbIcon(RbGlyph.pin)),
                  ),
                ),
              ],
            ),
          ),
        );
    await tester.pumpWidget(page());
    await tester.enterText(find.byType(TextField).last, '9840012345');
    await tester.pumpAndSettle();
    await tester.pumpWidget(page(error: 'Enter your name'));
    await tester.enterText(find.byType(TextField).first, 'Asha');
    await tester.pumpAndSettle();
    for (final (box, label, value) in [(find.byType(TextField).first, 'Full name', 'Asha'), (find.byType(TextField).last, 'Mobile number', '9840012345')]) {
      final node = tester.getSemantics(box);
      expect(node, isSemantics(isTextField: true, value: value));
      expect(node.label, contains(label));
    }
    semantics.dispose();
  });

  testWidgets('a long question on a small phone with large text can still be answered', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 569)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    bool? answer;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)), child: child!),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async => answer = await ConfirmSheet.show(context, title: 'Delete your account permanently?', message: 'Everything goes. ' * 15, confirmLabel: 'Delete my account'),
            child: const Text('Ask'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Ask'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Delete my account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete my account'));
    await tester.pumpAndSettle();
    expect(answer, isTrue);
  });

  testWidgets('a blood group stays inside its drop at the largest phone text', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(2)),
        child: Center(child: BloodGroupDroplet(label: 'AB+', fontSize: 14)),
      ),
    ));
    expect(tester.getRect(find.byType(FittedBox)).width, lessThanOrEqualTo(32));
    expect(tester.getSize(find.text('AB+')).height, lessThan(40), reason: 'one line');
  });
}
