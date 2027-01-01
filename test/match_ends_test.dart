import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rakta_bandhan/screens/accept_result_screen.dart';
import 'package:rakta_bandhan/screens/match_contact_screen.dart';
import 'package:rakta_bandhan/screens/urgent_alert_screen.dart';
import 'package:rakta_bandhan/services/backend.dart';
import 'package:rakta_bandhan/services/nearby_donors.dart';
import 'package:rakta_bandhan/services/notifications_service.dart';
import 'package:rakta_bandhan/services/urgent_alert_service.dart';

/// What each side is told when a match or a request ends under their hands.
/// All of it found by a tester playing several donors, 31 December 2026.
void main() {
  final denied = FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');

  testWidgets('the donor’s success page says at once that the request was cancelled', (tester) async {
    final request = StreamController<Map<String, dynamic>?>();
    addTearDown(request.close);
    await tester.pumpWidget(MaterialApp(home: AcceptResultScreen(outcome: AcceptOutcome.success, activeRequestId: 'r', request: request.stream)));
    final doc = {'status': 'matched', 'requester_name': 'Priya Sharma', 'blood_group': 'A+', 'units_needed': 1, 'location_label': 'Test hospital'};
    request.add(doc);
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('expecting you'), findsOneWidget);
    request.add({...doc, 'status': 'cancelled'});
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('expecting you'), findsNothing);
    expect(find.text('Priya Sharma no longer needs this donation'), findsOneWidget);
    expect(find.text('Back to home'), findsOneWidget);
  });

  group('the urgent alarm', () {
    const alert = UrgentAlert(requestId: 'r', bloodGroup: 'A+', units: 1, urgency: 'critical', locationLabel: 'Test hospital', distanceKm: 2);

    Future<void> ring(WidgetTester tester, {Stream<Map<String, dynamic>?>? request}) async {
      await tester.pumpWidget(MaterialApp(home: Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => UrgentAlertScreen(alert: alert, request: request))),
          child: const Text('Ring'),
        ),
      )));
      await tester.tap(find.text('Ring'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('View request'), findsOneWidget);
    }

    testWidgets('stays 45 seconds, also on a phone with animations off', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await ring(tester);
      await tester.pump(const Duration(seconds: 40));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('View request'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('View request'), findsNothing);
    });

    for (final (what, end) in <(String, void Function(StreamController<Map<String, dynamic>?>))>[
      ('somebody else accepted', (c) => c.addError(denied)),
      ('it was cancelled', (c) => c.add({'status': 'cancelled'})),
    ]) {
      testWidgets('closes when $what, not when the internet drops', (tester) async {
        final request = StreamController<Map<String, dynamic>?>();
        addTearDown(request.close);
        await ring(tester, request: request.stream);
        request.add({'status': 'open'});
        request.addError(FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'));
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('View request'), findsOneWidget);
        end(request);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('View request'), findsNothing);
      });
    }
  });

  test('the requester is told that the donor backed out, on the request and in Notifications', () {
    final at = Timestamp.fromDate(DateTime(2026, 12, 31, 2));
    final later = Timestamp.fromDate(DateTime(2026, 12, 31, 3));
    final backedOut = {'status': 'open', 'released_at': at};
    expect(requestOutcomeNote(backedOut, forRequester: true), startsWith('Your donor can’t make it.'));
    expect(requestOutcomeNote(backedOut, forRequester: false), isNull);
    expect(requestOutcomeNote({'status': 'open'}, forRequester: true), isNull);
    expect(requestOutcomeNote({...backedOut, 'auto_released_at': at}, forRequester: true), contains('24 hours'));
    expect(requestOutcomeNote({'status': 'open', 'auto_released_at': at, 'released_at': later}, forRequester: true), startsWith('Your donor can’t make it.'));
    expect(requestOutcomeNote({...backedOut, 'status': 'matched'}, forRequester: true), isNull, reason: 'the next donor accepted');
    expect(requestOutcomeNote({...backedOut, 'released_by': 'donor'}, forRequester: true), startsWith('Your donor can’t make it.'));
    expect(requestOutcomeNote({...backedOut, 'released_by': 'requester'}, forRequester: true), 'Your request is open to other donors again.', reason: 'they blocked the donor themselves');
    final suspended = requestOutcomeNote({...backedOut, 'released_by': 'team'}, forRequester: true)!;
    expect(suspended, startsWith('Your donor can no longer help.'));
    expect(suspended, isNot(contains('24 hours')), reason: 'the match may be a minute old');

    final entry = FirestoreNotificationsService.requesterEntry('r', backedOut, (_) => 'now')!;
    expect(entry.$1.body, startsWith('Your donor can’t make it.'));
    expect(entry.$2, at.toDate());
    expect(FirestoreNotificationsService.requesterEntry('r', {'status': 'open'}, (_) => 'now'), isNull);
  });

  test('a donor who is busy or resting is told before the health questions', () {
    final resting = {'reactivation_scheduled_at': Timestamp.fromDate(DateTime.now().add(const Duration(days: 80)))};
    expect(Backend.cannotAccept(hasMatch: false, donor: resting), contains('90-day rest'));
    expect(Backend.cannotAccept(hasMatch: true, donor: const {}), contains('active match'));
    expect(Backend.cannotAccept(hasMatch: false, donor: const {}), isNull);
    expect(Backend.cannotAccept(hasMatch: false, donor: null), isNull);
  });

  test('"try again" is only said when trying again can work', () {
    expect(matchActionError(denied, 'Please try again.'), 'This match has ended.');
    expect(matchActionError(Exception(), 'Please try again.'), 'Please try again.');
    expect(Backend.storyEditRefusal(null, 'me'), 'This story was deleted.');
    expect(Backend.storyEditRefusal({'author_uid': 'other'}, 'me'), 'You can only edit your own story.');
    expect(Backend.storyEditRefusal({'author_uid': 'me'}, 'me'), isNull);
  });

  test('people don’t count as donors for their own request', () {
    final cells = {NearbyDonors.cellOf(13.0827, 80.2707)};
    final me = {'is_available': true, 'blood_group': 'O+', 'geohash': encodeGeohash(13.0827, 80.2707)};
    expect(NearbyDonors.isCounted(me, cells, ['A+', 'O+']), isTrue);
    expect(NearbyDonors.isCounted({...me, 'is_available': false}, cells, ['O+']), isFalse);
    expect(NearbyDonors.isCounted(me, cells, ['A+']), isFalse);
    expect(NearbyDonors.isCounted({...me, 'geohash': encodeGeohash(9.9, 78.1)}, cells, ['O+']), isFalse);
    expect(NearbyDonors.isCounted(null, cells, ['O+']), isFalse);
  });

  test('one way to write a distance', () {
    expect([0.0, 0.94, 2.44, 12.4].map(kmText), ['under 1 km', 'under 1 km', '2.4 km', '12 km']);
  });
}
