import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rakta_bandhan/screens/create_experience_screen.dart';

void main() {
  testWidgets('leaving the story editor asks first, but only once something was written', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Builder(
      builder: (context) => TextButton(
        onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const CreateExperienceScreen(editStoryId: 's', initialBody: 'My story'))),
        child: const Text('Edit'),
      ),
    )));
    Future<void> open() async {
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
    }

    Future<void> close() async {
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
    }

    await open();
    await close();
    expect(find.text('Edit story'), findsNothing, reason: 'nothing changed');

    await open();
    await tester.enterText(find.byType(TextField).first, 'My longer story');
    await tester.pump();
    await tester.binding.handlePopRoute(); // the phone's own Back
    await tester.pumpAndSettle();
    expect(find.text('Leave without saving?'), findsOneWidget);
    await tester.tap(find.text('Keep writing'));
    await tester.pumpAndSettle();
    expect(find.text('My longer story'), findsOneWidget);

    await close();
    await tester.tap(find.text('Leave'));
    await tester.pumpAndSettle();
    expect(find.text('Edit story'), findsNothing);
  });
}
