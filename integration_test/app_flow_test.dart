// Donor side of the story on an Android emulator (see support.dart for how
// to run it): sign up → register → accept a nearby request → an in-app call →
// both people confirm the donation → certificate. The requester is written
// into the Firestore emulator over REST; everything the app does goes
// through the real security rules.

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:rakta_bandhan/main.dart' as app;
import 'package:rakta_bandhan/services/backend.dart' show encodeGeohash;
import 'package:rakta_bandhan/services/call_service.dart' show IncomingCall;
import 'package:rakta_bandhan/services/native_call.dart';
import 'package:rakta_bandhan/widgets/health_declaration_sheet.dart' show healthDeclarationItems;

import 'support.dart';

// Requester side of the story, near Chennai Central.
const _reqId = 'e2e_request_1';
const _requesterUid = 'e2e_requester';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('donor journey: sign in → register → accept → call → donate → certificate', (t) async {
    await app.main();
    final email = 'e2e-donor-${DateTime.now().millisecondsSinceEpoch}@example.com';

    // 1-2. Create an account, confirm the email, register as an O+ donor.
    await signUpAndRegister(t, email: email, name: 'Test Donor', bloodGroup: 'O+');
    final me = FirebaseAuth.instance.currentUser!.uid;

    // 3. Someone nearby needs A+ (an O+ donor can give).
    final now = DateTime.now();
    await fsSet('requests/$_reqId', {
      'requester_uid': _requesterUid,
      'requester_name': 'Priya (test)',
      'blood_group': 'A+',
      'units_needed': 1,
      'urgency': 'urgent',
      'location_label': 'Apollo Hospital, Greams Road, Thousand Lights, Chennai, 600006, India',
      'geohash': encodeGeohash(hospital.lat, hospital.lng),
      'lat': hospital.lat,
      'lng': hospital.lng,
      'status': 'open',
      'created_at': now,
      'expires_at': now.add(const Duration(hours: 6)),
    });
    for (final (i, (name, group, lat, lng, area)) in const [
      ('Arjun K', 'B+', 13.0700, 80.2600, 'Egmore, Chennai'),
      ('Meera S', 'O-', 13.0500, 80.2500, 'Nungambakkam, Chennai'),
      ('Ravi T', 'A+', 13.0900, 80.2800, 'Park Town, Chennai'),
    ].indexed) {
      await fsSet('donors_public/e2e_donor_$i', {
        'name': name,
        'blood_group': group,
        'lat': lat,
        'lng': lng,
        'geohash': encodeGeohash(lat, lng, precision: 6),
        'area': area,
        'is_available': true,
        'is_verified': i != 1,
        'updated_at': now,
      });
    }

    await tapWhenReady(t, find.text('Request'));
    await waitFor(t, find.text('See request & help'), why: 'nearby request card');
    await snap(t, '04_requests_near_you');
    await tapWhenReady(t, find.text('See request & help'));
    await waitFor(t, find.text('Accept & help'));
    await snap(t, '05_request_detail');
    await tapWhenReady(t, find.text('Accept & help'));
    // Health self-declaration: every box, then "Yes, I will go".
    for (final item in healthDeclarationItems) {
      await tapWhenReady(t, find.text(item));
    }
    await tapWhenReady(t, find.text('Yes, I will go'));
    await tapWhenReady(t, find.text('Got it')); // meeting-safely sheet, once per install
    await waitFor(t, find.text('View contact details'), why: 'accept success');
    await snap(t, '06_accepted');
    await tapWhenReady(t, find.text('View contact details'));
    await waitFor(t, find.textContaining('needs your help'), why: 'match contact screen');
    await snap(t, '07_match_contact');

    // 4. The requester calls — in-app ringing screen while the app is open.
    await fsSet('requests/$_reqId/calls/e2e_call_1', {
      'caller_uid': _requesterUid,
      'callee_uid': me,
      'caller_name': 'Priya (test)',
      'status': 'ringing',
      'offer': {'type': 'offer', 'sdp': 'v=0'},
      'created_at': DateTime.now(),
    });
    await waitFor(t, find.text('Incoming voice call'), why: 'in-app incoming call');
    await snap(t, '08_incoming_call_in_app');
    // Who is calling stays readable above the buttons, on the smallest phone too.
    expect(t.getBottomLeft(find.text('Priya (test)')).dy,
        lessThan(t.getTopLeft(find.ancestor(of: find.text('Decline'), matching: find.byType(Column)).first).dy));
    await tapWhenReady(t, find.text('Decline'));
    await pumpFor(t, const Duration(seconds: 2));
    final call = await fsGet('requests/$_reqId/calls/e2e_call_1');
    expect(call?['fields']?['status']?['stringValue'], 'declined');

    // 5. The native ringing screen used when the app is closed (what the
    //    call push triggers), shown directly here.
    const native = IncomingCall(requestId: _reqId, callId: 'e2e_call_native', callerName: 'Priya (test)');
    await NativeCall.ring(native);
    await pumpFor(t, const Duration(seconds: 4)); // native activity / heads-up
    expect((await FlutterCallkitIncoming.activeCalls()).map((c) => c.id), contains(native.nativeId));
    await snap(t, '09_incoming_call_native');
    await NativeCall.end(native.nativeId);
    await pumpFor(t, const Duration(seconds: 2));

    // 6. Both sides confirm the donation: the donor first...
    await scrollAndTap(t, find.text('I’ve donated — confirm'));
    await tapWhenReady(t, find.text('Yes, I donated'));
    await waitFor(t, find.textContaining('Your confirmation is saved'), why: 'donor confirmation saved');
    await snap(t, '10_donor_confirmed');
    var req = await fsGet('requests/$_reqId');
    expect(req?['fields']?['status']?['stringValue'], 'matched', reason: 'still waiting for the requester');
    expect(req?['fields']?['donor_confirmed_at'], isNotNull);
    // ...then the requester, which completes it. The donor's screen is still
    // open, so it applies the rest period and the record and says thank you.
    await fsUpdate('requests/$_reqId', {
      'requester_confirmed_at': DateTime.now(),
      'status': 'fulfilled',
      'fulfilled_at': DateTime.now(),
    });
    req = await fsGet('requests/$_reqId');
    expect(req?['fields']?['status']?['stringValue'], 'fulfilled');
    await waitFor(t, find.text('Done'), why: 'thank-you screen once the requester confirmed', timeout: const Duration(seconds: 60));
    await snap(t, '10b_donation_recorded');
    final record = await fsGet('donation_history/$_reqId');
    expect(record, isNotNull, reason: 'the donation record was written');
    expect(record?['fields']?['blood_group']?['stringValue'], 'O+', reason: 'what the donor gave, not the group of the patient (A+)');
    expect((await fsGet('donors/$me'))?['fields']?['reactivation_scheduled_at'], isNotNull, reason: 'the rest period started');
    await tapWhenReady(t, find.text('Done'));
    await snap(t, '11_cooldown');

    // 7. My Page: availability locked, certificate from donation history.
    await popToRoot(t);
    await tapWhenReady(t, find.text('My Page'));
    await waitFor(t, find.textContaining('Paused during your recovery'), why: 'locked availability');
    await snap(t, '12_profile_cooldown');
    final toggle = t.widget<Switch>(find.byType(Switch).first);
    expect(toggle.onChanged, isNull, reason: 'availability is locked during the rest period');
    await scrollAndTap(t, find.textContaining('Donation history'));
    await tapWhenReady(t, find.text('View certificate'));
    await waitFor(t, find.text('Certificate of donation'));
    await snap(t, '13_certificate');
    await popToRoot(t);

    // 8. Find: the donor map with neighbourhood names.
    await tapWhenReady(t, find.text('Find'));
    await pumpFor(t, const Duration(seconds: 8)); // map tiles
    await snap(t, '14_find_map');

    // 9. Community.
    await tapWhenReady(t, find.text('Community'));
    await waitFor(t, find.textContaining('Share your donation story'));
    await snap(t, '15_community');
  });
}
