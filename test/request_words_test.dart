// Words that didn't fit how a request ended, and a form whose button hid the
// places it had found. Found by a tester on 1 January 2027.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rakta_bandhan/screens/create_request_screen.dart';
import 'package:rakta_bandhan/screens/tracking_screen.dart';
import 'package:rakta_bandhan/services/backend.dart';
import 'package:rakta_bandhan/theme/app_theme.dart';

void main() {
  List<String> words(Map<String, dynamic> request) => [for (final step in requestSteps(request)) step.sub];

  test('a request that is over waits for nobody', () {
    for (final request in [
      {'status': 'cancelled'},
      {'status': 'expired'},
      {'status': 'cancelled', 'cancel_reason': 'limit'},
      {'status': 'cancelled', 'matched_donor_name': 'Priya'},
    ]) {
      expect(words(request).join(' | '), isNot(contains('Waiting for')), reason: '$request');
      expect(words(request).last, 'Not completed', reason: '$request');
    }
  });

  test('a request over the limit was never sent, and the reason names the limit', () {
    final refused = {'status': 'cancelled', 'cancel_reason': 'limit'};
    expect(words(refused).first, 'Not sent to donors');
    expect(requestOutcomeNote(refused, forRequester: true), contains('2 active requests'));
  });

  test('a completed request no longer offers to message or call', () {
    expect(words({'status': 'fulfilled', 'matched_donor_name': 'Priya'})[2], 'Priya accepted');
    expect(words({'status': 'matched', 'matched_donor_name': 'Priya'})[2], contains('message or call'));
  });

  testWidgets('one request asks for 2 units at most, also when an old one is raised again', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: AppTheme.lightTheme, home: const CreateRequestScreen(like: {'blood_group': 'A+', 'urgency': 'urgent', 'units_needed': 10})));
    expect(find.text('2 units, the most per request'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('One unit less'));
    await tester.pump();
    expect(find.text('1 unit'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.bySemanticsLabel('One unit more'));
      await tester.pump();
    }
    expect(find.text('2 units, the most per request'), findsOneWidget);
    expect(File('backend/firestore.rules').readAsStringSync(), contains('d.units_needed <= $kMaxUnits '));
  });

  testWidgets('while they type a place, the button makes room for the places found', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: AppTheme.lightTheme, home: const CreateRequestScreen(like: {'blood_group': 'A+', 'urgency': 'urgent'})));
    await tester.pump();
    expect(find.text('Alert nearby donors'), findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pump();
    expect(find.text('Alert nearby donors'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
