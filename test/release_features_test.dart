// Checks for the release features that don't need a live Firebase project:
// sign-in form validation, the "area name, never coordinates" rules, the
// donation cooldown, push topics, and the community guidelines document.
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:rakta_bandhan/legal/legal_config.dart';
import 'package:rakta_bandhan/legal/legal_documents.dart';
import 'package:rakta_bandhan/screens/legal_reader_screen.dart';
import 'package:rakta_bandhan/screens/login_code_screen.dart';
import 'package:rakta_bandhan/screens/login_screen.dart';
import 'package:rakta_bandhan/services/backend.dart';
import 'package:rakta_bandhan/services/push_service.dart';

void main() {
  group('passwordless sign-in', () {
    testWidgets('asks only for an email — no password field', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
      expect(find.byType(TextField), findsOneWidget);
      expect(find.textContaining('password', findRichText: true), findsOneWidget); // "No password…"
      expect(find.text('Send me a code'), findsOneWidget);
      expect(find.textContaining('simulation', findRichText: true), findsNothing);
    });

    testWidgets('rejects a malformed email before calling the server', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
      await tester.enterText(find.byType(TextField).first, 'not-an-email');
      await tester.tap(find.text('Send me a code'));
      await tester.pump();
      expect(find.text('Enter a valid email address.'), findsOneWidget);
    });

    testWidgets('code screen shows the address, counts down, and needs all 6 digits', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: LoginCodeScreen(email: 'donor@example.com', resendAfterSeconds: 30)));
      await tester.pump();
      expect(find.textContaining('donor@example.com', findRichText: true), findsOneWidget);
      expect(find.text('Resend code in 30s'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '12345');
      await tester.pump();
      // The digits show in the boxes.
      expect(find.text('5'), findsOneWidget);
      await tester.tap(find.text('Verify and continue'));
      await tester.pump();
      expect(find.text('Enter all 6 digits of the code.'), findsOneWidget);

      await tester.pump(const Duration(seconds: 31));
      expect(find.text('Resend code'), findsOneWidget);
    });

    testWidgets('the code field accepts digits only', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: LoginCodeScreen(email: 'a@b.co')));
      await tester.enterText(find.byType(TextField), '1a2b');
      await tester.pump();
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, '12');
    });
  });

  test('avatar initials ignore punctuation', () {
    expect(initialsOf('Priya (test)'), 'PT');
    expect(initialsOf('  meera  s '), 'MS');
    expect(initialsOf('PHF Rtn. Radhika Dhruv'), 'PR');
    expect(initialsOf('(  )'), '?');
    expect(initialsOf(''), '?');
  });

  group('place names', () {
    test('shortPlace never shows coordinates or PIN codes', () {
      expect(Backend.shortPlace('13.0827, 80.2707'), 'Location shared');
      expect(Backend.shortPlace(null, fallback: 'Blood request'), 'Blood request');
      expect(Backend.shortPlace('Apollo Hospital, Greams Road, Thousand Lights, Chennai, 600006, India'), 'Apollo Hospital, Greams Road');
      expect(Backend.shortPlace('600006, Adyar, Chennai'), 'Adyar, Chennai');
    });

    test('areaFromAddress picks locality + city', () {
      expect(Backend.areaFromAddress({'suburb': 'Adyar', 'city': 'Chennai', 'state': 'Tamil Nadu'}), 'Adyar, Chennai');
      expect(Backend.areaFromAddress({'village': 'Mahabalipuram', 'state_district': 'Chengalpattu'}), 'Mahabalipuram, Chengalpattu');
      expect(Backend.areaFromAddress({'city': 'Chennai'}), 'Chennai');
      expect(Backend.areaFromAddress({}), isNull);
      expect(Backend.areaFromAddress({'suburb': 'Zone 5 Royapuram', 'city': 'Chennai Corporation'}), 'Royapuram, Chennai');
    });
  });

  group('donation cooldown', () {
    test('is active only while reactivation is in the future', () {
      final future = Timestamp.fromDate(DateTime.now().add(const Duration(days: 30)));
      final past = Timestamp.fromDate(DateTime.now().subtract(const Duration(days: 1)));
      expect(Backend.onCooldown({'reactivation_scheduled_at': future}), isTrue);
      expect(Backend.onCooldown({'reactivation_scheduled_at': past}), isFalse);
      expect(Backend.onCooldown({}), isFalse);
      expect(Backend.onCooldown(null), isFalse);
    });

    test('the rest period is 90 days, and says so from the first second', () {
      expect(donorCooldownDays, 90);
      final now = DateTime(2026, 12, 25, 12);
      expect(restDaysLeft(now.add(const Duration(days: 90, seconds: 3)), now: now), 90, reason: 'the server clock is a little ahead');
      expect(restDaysLeft(now.add(const Duration(days: 89, hours: 23)), now: now), 90);
      expect(restDaysLeft(now.add(const Duration(minutes: 5)), now: now), 1);
      expect(restDaysLeft(now.subtract(const Duration(minutes: 5)), now: now), 0);
    });
  });

  test('a suspended person reads the same in the app and when signing in', () {
    expect(File('functions/src/login.ts').readAsStringSync(), contains("'$kSuspendedNote'"));
  });

  test('deleting the account waits for nothing: no plain read or write', () {
    final deletion = File('lib/services/account_service.dart').readAsStringSync();
    // Those wait on a dead line, and a plain write goes out by itself later.
    expect(RegExp(r'\.get\(\)|\.commit\(|(?<!tx|FieldValue)\.(update|set|delete)\(').allMatches(deletion).map((m) => m[0]), isEmpty);
  });

  test('what other people write is read entry by entry: a broken one must not empty a page', () {
    for (final (file, reader) in const [
      ('lib/services/chat_service.dart', 'ChatMessage.fromDoc('), ('lib/services/chat_service.dart', 'Conversation.fromRequest('),
      ('lib/services/notifications_service.dart', '_fromDonorDoc(doc)'), ('lib/screens/find_donors_screen.dart', '_donorCardData(d)'),
    ]) {
      final calls = File(file).readAsLinesSync().where((l) => l.contains(reader) && !l.contains('factory') && !l.contains('static'));
      expect(calls, isNotEmpty, reason: '$reader in $file');
      for (final line in calls) { expect(line, contains('orNull('), reason: '$file: $line'); }
    }
  });

  test('the app and the server allow the same number of stories a day', () {
    expect(File('functions/src/lifecycle.ts').readAsStringSync(), contains('MAX_STORIES_PER_DAY = $kStoriesPerDay;'));
  });

  test('push topics match the Cloud Functions naming', () {
    // functions/src/geo.ts → bloodGroupTopic
    expect(PushService.bloodGroupTopic('A+'), 'bg_Apos');
    expect(PushService.bloodGroupTopic('AB-'), 'bg_ABneg');
    expect(PushService.bloodGroupTopic('O+'), 'bg_Opos');
  });

  group('community guidelines', () {
    test('cover the rules the stores and the team asked for', () {
      final ids = communityGuidelines.sections.map((s) => s.id).toList();
      expect(ids, containsAll(['respect', 'money', 'harassment', 'privacy', 'genuine', 'spam', 'report', 'action']));
    });

    testWidgets('open in the legal reader', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: LegalReaderScreen.guidelines()));
      expect(find.text('Community guidelines'), findsWidgets);
      expect(find.textContaining('No commercial blood transactions'), findsWidgets);
    });
  });
}
