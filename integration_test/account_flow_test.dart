// Account lifecycle on an Android emulator (see support.dart for how to run
// it): sign up → register → log out → log back in with a code → download my
// data → delete the account → the profile, the posts and the sign-in account
// are really gone.

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:rakta_bandhan/main.dart' as app;

import 'support.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('account journey: register → log out → log in → export → delete', (t) async {
    await app.main();
    final email = 'e2e-account-${DateTime.now().millisecondsSinceEpoch}@example.com';
    final uid = await signUpAndRegister(t, email: email, name: 'Test Account', bloodGroup: 'B+');
    final profile = await fsGet('donors/$uid');
    expect(profile, isNotNull, reason: 'the private profile exists');
    final username = fsString(profile, 'username')!;
    expect(await fsGet('usernames/$username'), isNotNull, reason: 'the username is claimed');
    expect(await fsGet('donors_public/$uid'), isNotNull, reason: 'the public listing exists');

    // Where their alerts are sent: this phone.
    Future<String?> savedAddress() async => fsString(await fsGet('donors/$uid'), 'fcm_token');
    final registered = DateTime.now().add(const Duration(seconds: 40));
    while (DateTime.now().isBefore(registered) && await savedAddress() == null) {
      await pumpFor(t, const Duration(seconds: 1));
    }
    final address = await savedAddress();
    expect(address, isNotNull, reason: 'their alerts come to this phone');
    expect(await FirebaseMessaging.instance.getToken(), address);

    // Log out from Settings, then sign back in with a new code.
    await tapWhenReady(t, find.text('My Page'));
    await scrollAndTap(t, find.text('Settings, your data & account'));
    await waitFor(t, find.text('Settings & privacy'), why: 'settings');
    await snap(t, '30_settings');
    await scrollAndTap(t, find.text('Log out'));
    await tapWhenReady(t, find.widgetWithText(TextButton, 'Log out'));
    await waitFor(t, find.text('Send me a code'), why: 'login screen after log out');
    expect(FirebaseAuth.instance.currentUser, isNull);
    // The address is cancelled with Google. The profile may keep it: by now it
    // could be the one of their new phone (PushService.unregisterDevice).
    expect(await FirebaseMessaging.instance.getToken(), isNot(address), reason: 'their alerts no longer come to this phone');

    final code = await askForCode(t, email);
    await t.enterText(find.byType(TextField).first, code == '000000' ? '111111' : '000000');
    await waitFor(t, find.textContaining('That code isn’t right'), why: 'wrong code message');
    await snap(t, '31_wrong_code');
    await t.enterText(find.byType(TextField).first, code);
    // Registered already: straight into the app, nothing to agree to again.
    await waitFor(t, find.text('My Page'), why: 'main navigation after log in', timeout: const Duration(seconds: 60));
    expect(FirebaseAuth.instance.currentUser?.uid, uid);

    // Download my data.
    await tapWhenReady(t, find.text('My Page'));
    await scrollAndTap(t, find.text('Settings, your data & account'));
    await scrollAndTap(t, find.text('Download my data'));
    await waitFor(t, find.text('Copy all'), why: 'data export sheet');
    await snap(t, '32_export');
    expect(find.textContaining(email, findRichText: true), findsWidgets);
    await t.tapAt(const Offset(10, 60)); // dismiss the sheet
    await pumpFor(t, const Duration(seconds: 1));

    // Delete the account. What they posted in public goes with it.
    await fsSet('community_stories/e2e_story_$uid', {'author_uid': uid, 'author_username': username, 'topic': 'Other', 'body': 'My story', 'created_at': DateTime.now()});
    await scrollAndTap(t, find.text('Delete my account'));
    await waitFor(t, find.text('Delete your account permanently?'));
    await snap(t, '33_delete_question');
    await tapWhenReady(t, find.widgetWithText(ElevatedButton, 'Delete my account'));
    await waitFor(t, find.text('Send me a code'), why: 'login screen after deletion', timeout: const Duration(seconds: 60));
    await snap(t, '34_deleted');

    expect(await fsGet('donors/$uid'), isNull, reason: 'private profile removed');
    expect(await fsGet('donors_public/$uid'), isNull, reason: 'public listing removed');
    expect(await fsGet('usernames/$username'), isNull, reason: 'username released');
    expect(await fsGet('community_stories/e2e_story_$uid'), isNull, reason: 'their post removed');
    expect(FirebaseAuth.instance.currentUser, isNull, reason: 'signed out');

    // The sign-in account is gone too: the same email starts from nothing.
    await pumpFor(t, const Duration(seconds: 30)); // a new code every 30 seconds
    await t.enterText(find.byType(TextField).first, await askForCode(t, email));
    await waitFor(t, find.text('I agree, continue'), why: 'the consent page of a new account', timeout: const Duration(seconds: 60));
    final newUid = FirebaseAuth.instance.currentUser!.uid;
    expect(newUid, isNot(uid));
    expect(await fsGet('donors/$newUid'), isNull, reason: 'nothing about a person is saved before they agree');
  });
}
