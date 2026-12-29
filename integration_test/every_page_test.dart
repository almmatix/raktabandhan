// Every page a member can open, with long names and places, on an Android
// emulator (see support.dart for how to run it). Run it on a small phone and
// with the phone's largest text: the test fails if anything is cut off, and
// prints `A11Y` for what a screen reader can't name or a finger can't hit.
// The journeys (app_flow_, requester_flow_, …) cover what the buttons do.

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:rakta_bandhan/main.dart' as app;
import 'package:rakta_bandhan/screens/about_screen.dart';
import 'package:rakta_bandhan/screens/accept_result_screen.dart';
import 'package:rakta_bandhan/screens/cancel_confirm_screen.dart';
import 'package:rakta_bandhan/screens/certificate_screen.dart';
import 'package:rakta_bandhan/screens/chat_screen.dart';
import 'package:rakta_bandhan/screens/conversations_screen.dart';
import 'package:rakta_bandhan/screens/cooldown_screen.dart';
import 'package:rakta_bandhan/screens/corporate_partnerships_screen.dart';
import 'package:rakta_bandhan/screens/create_request_screen.dart';
import 'package:rakta_bandhan/screens/donation_confirm_screen.dart';
import 'package:rakta_bandhan/screens/donation_history_screen.dart';
import 'package:rakta_bandhan/screens/donor_details_screen.dart';
import 'package:rakta_bandhan/screens/donor_found_screen.dart';
import 'package:rakta_bandhan/screens/emergency_contact_screen.dart';
import 'package:rakta_bandhan/screens/help_support_screen.dart';
import 'package:rakta_bandhan/screens/legal_reader_screen.dart';
import 'package:rakta_bandhan/screens/location_permission_screen.dart';
import 'package:rakta_bandhan/screens/location_picker_screen.dart';
import 'package:rakta_bandhan/screens/login_code_screen.dart';
import 'package:rakta_bandhan/screens/match_contact_screen.dart';
import 'package:rakta_bandhan/screens/matching_screen.dart';
import 'package:rakta_bandhan/screens/my_reports_screen.dart';
import 'package:rakta_bandhan/screens/no_donor_found_screen.dart';
import 'package:rakta_bandhan/screens/notifications_screen.dart';
import 'package:rakta_bandhan/screens/personal_information_screen.dart';
import 'package:rakta_bandhan/screens/profile_screen.dart';
import 'package:rakta_bandhan/screens/request_detail_screen.dart';
import 'package:rakta_bandhan/screens/settings_screen.dart';
import 'package:rakta_bandhan/screens/testimonials_screen.dart';
import 'package:rakta_bandhan/screens/tracking_screen.dart';
import 'package:rakta_bandhan/screens/turn_on_alerts_screen.dart';
import 'package:rakta_bandhan/screens/update_required_screen.dart';
import 'package:rakta_bandhan/screens/urgent_alert_screen.dart';
import 'package:rakta_bandhan/screens/username_screen.dart';
import 'package:rakta_bandhan/screens/verifying_screen.dart';
import 'package:rakta_bandhan/screens/word_riddle_screen.dart';
import 'package:rakta_bandhan/services/backend.dart';
import 'package:rakta_bandhan/services/donation_history_service.dart';
import 'package:rakta_bandhan/services/urgent_alert_service.dart';
import 'package:rakta_bandhan/widgets/app_header.dart' show showMoreSheet;
import 'package:rakta_bandhan/widgets/rb_icon.dart';

import 'support.dart';

const _me = 'pages_me', _other = 'pages_other';
const _myName = 'Venkatasubramanian Krishnamoorthy', _otherName = 'Lakshminarayanan Balasubramaniam';
const _place = 'Government Royapettah Hospital, Westcott Road, Royapettah, Chennai, Tamil Nadu, 600014, India';

DateTime _ago(int minutes) => DateTime.now().subtract(Duration(minutes: minutes));

Future<void> _person(String uid, String name, String group, {Map<String, Object?> more = const {}}) async {
  await fsSet('usernames/$uid', {'uid': uid, 'created_at': _ago(99999)});
  await fsSet('donors/$uid', {
    'name': name, 'name_lower': name.toLowerCase(), 'username': uid, 'username_changed_at': _ago(99999), 'phone': '9876543210',
    'email': '$uid@example.com', 'blood_group': group, 'location_label': _place, 'geohash': 'tf346t4ud', 'lat': 13.08, 'lng': 80.27,
    'is_available': true, 'is_verified': false, 'is_banned': false, 'active_request_id': null, 'terms_version': '2026-10-28',
    'terms_accepted_at': _ago(99999), 'health_declared_at': _ago(9999), 'created_at': _ago(99999), ...more,
  });
  await fsSet('donors_public/$uid', {
    'name': name.split(' ').first, 'username': uid, 'blood_group': group, 'geohash': 'tf346t', 'lat': 13.08, 'lng': 80.27,
    'area': 'Thiruvanmiyur, Chennai', 'is_available': true, 'is_verified': true, 'updated_at': DateTime.now(),
  });
}

Future<void> _request(String id, String status, {bool mine = true, bool matched = false, Map<String, Object?> more = const {}}) => fsSet('requests/$id', {
      'requester_uid': mine ? _me : _other, 'requester_name': mine ? _myName : _otherName, 'requester_username': mine ? _me : _other,
      'blood_group': 'AB+', 'units_needed': 10, 'urgency': 'critical', 'location_label': _place, 'geohash': 'tf346t4ud', 'lat': 13.06, 'lng': 80.26,
      'status': status, 'created_at': _ago(95), 'expires_at': DateTime.now().add(const Duration(hours: 4)),
      'purge_at': DateTime.now().add(const Duration(days: 365)),
      if (matched) ...{
        'matched_donor_id': mine ? _other : _me, 'matched_donor_name': mine ? _otherName : _myName,
        'matched_donor_username': mine ? _other : _me, 'matched_at': _ago(80),
      },
      ...more,
    });

Future<void> _seed() async {
  await _person(_me, _myName, 'O-', more: {'active_request_id': 'pages_match'});
  await _person(_other, _otherName, 'O+');
  await _request('pages_match', 'matched', mine: false, matched: true, more: {
    'last_message': {'text': 'I am at the blood bank counter on the ground floor.', 'sender_uid': _other, 'sent_at': _ago(5)},
  });
  await _request('pages_open', 'open', more: {'notified_count': 12});
  await _request('pages_nobody', 'open', more: {'notified_count': 0});
  await _request('pages_found', 'matched', matched: true);
  await _request('pages_done', 'fulfilled', matched: true, more: {'donor_confirmed_at': _ago(30), 'requester_confirmed_at': _ago(20), 'fulfilled_at': _ago(20)});
  await _request('pages_expired', 'expired');
  await _request('pages_cancelled', 'cancelled', more: {'cancel_reason': 'limit'});
  await _request('pages_theirs', 'open', mine: false);
  for (final (i, m) in [
    {'kind': 'text', 'text': 'Hello! Which gate should I come to? I can be there in about forty minutes.', 'sender_uid': _me},
    {'kind': 'text', 'text': 'I am at the blood bank counter on the ground floor.', 'sender_uid': _other},
    {'kind': 'location', 'text': 'Government Royapettah Hospital blood bank', 'lat': 13.0533, 'lng': 80.2645, 'sender_uid': _other},
    {'kind': 'call', 'text': 'Voice call', 'call_seconds': 3725, 'sender_uid': _other},
    {'kind': 'call', 'text': 'Missed voice call', 'call_seconds': null, 'sender_uid': _me},
  ].indexed) {
    await fsSet('requests/pages_match/messages/m$i', {...m, 'sent_at': _ago(60 - i * 10), 'purge_at': DateTime.now().add(const Duration(days: 180))});
  }
  await fsSet('donation_history/pages_done_1', {
    'donor_id': _me, 'request_id': 'pages_done_1', 'donation_date': _ago(60 * 24 * 200), 'confirmed_by': 'both', 'hospital': _place, 'blood_group': 'AB+',
  });
  await fsSet('support_submissions/pages_report', {
    'source_collection': 'reports', 'source_id': 'pages_report', 'reporter_uid': _me, 'title': 'App problem or bug',
    'body': 'The map takes very long to load when I am on mobile data.', 'status': 'in_progress', 'created_at': _ago(500),
  });
  await fsSet('support_replies/pages_reply', {
    'source_collection': 'reports', 'source_id': 'pages_report', 'to_uid': _me, 'body': 'Thank you, we are looking into it.', 'created_by': 'admin', 'created_at': _ago(100),
  });
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('every page fits, and everything on it can be named and touched', (t) async {
    await _seed();
    await initFirebase();
    // The Auth emulator takes a plain JSON "token".
    await FirebaseAuth.instance.signInWithCustomToken('{"uid":"$_me","claims":{"login":"email_otp"}}');
    await app.main();
    await waitFor(t, find.text('My Page'), why: 'main navigation');

    Future<void> look(String name) async {
      await snap(t, name, settleMs: 900, holdMs: 1300);
      // The end of the page too, where the last buttons are.
      final pages = find.byType(Scrollable).hitTestable().evaluate().map((e) => (e as StatefulElement).state as ScrollableState).where((s) =>
          s.position.axis == Axis.vertical && s.position.maxScrollExtent > 0);
      if (pages.isEmpty) return;
      pages.first.position.jumpTo(pages.first.position.maxScrollExtent);
      await snap(t, '${name}_end', settleMs: 400, holdMs: 1300);
    }

    for (final (tab, name) in [('Request', 'a_requests'), ('Find', 'a_find'), ('Community', 'a_community'), ('My Page', 'a_my_page')]) {
      await tapWhenReady(t, find.text(tab));
      await look(name);
    }
    await tapWhenReady(t, find.text('Request'));
    await tapWhenReady(t, find.text('Yours'));
    await look('a_requests_yours');
    showMoreSheet(t.element(find.text('Request').first));
    await look('a_more');
    await popToRoot(t);

    const record = DonationRecord(hospital: 'Government Royapettah Hospital, Westcott Road', date: '8 Jun 2026', bloodGroup: 'AB+');
    const alert = UrgentAlert(requestId: 'pages_theirs', bloodGroup: 'AB+', units: 10, urgency: 'critical', locationLabel: _place, distanceKm: 24.6);
    final pages = <String, Widget>{
      'b_new_request': const CreateRequestScreen(like: {'blood_group': 'AB+', 'units_needed': 10, 'urgency': 'critical', 'location_label': _place, 'lat': 13.06, 'lng': 80.26}),
      'b_searching': const MatchingScreen(requestId: 'pages_open', bloodGroup: 'AB+', urgency: 'critical'),
      'b_searching_nobody': const MatchingScreen(requestId: 'pages_nobody', bloodGroup: 'AB+', urgency: 'critical'),
      'b_no_donor': const NoDonorFoundScreen(requestId: 'pages_nobody'),
      'b_donor_found': const DonorFoundScreen(requestId: 'pages_found'),
      'b_track_open': const TrackingScreen(requestId: 'pages_open'),
      'b_track_matched': const TrackingScreen(requestId: 'pages_found'),
      'b_track_done': const TrackingScreen(requestId: 'pages_done'),
      'b_track_expired': const TrackingScreen(requestId: 'pages_expired'),
      'b_track_limit': const TrackingScreen(requestId: 'pages_cancelled'),
      'b_cancelled': const CancelConfirmScreen(),
      'c_detail': const RequestDetailScreen(requestId: 'pages_theirs'),
      'c_urgent_alert': const UrgentAlertScreen(alert: alert),
      'c_accepted': const AcceptResultScreen(outcome: AcceptOutcome.success, activeRequestId: 'pages_match'),
      'c_claimed': const AcceptResultScreen(outcome: AcceptOutcome.claimed),
      'c_blocked': const AcceptResultScreen(outcome: AcceptOutcome.blocked, activeRequestId: 'pages_match'),
      'c_match': const MatchContactScreen(requestId: 'pages_match'),
      'c_chat': const ChatScreen(requestId: 'pages_match'),
      'c_chat_over': const ChatScreen(requestId: 'pages_done'),
      'c_messages': const ConversationsScreen(),
      'c_thanks': const DonationConfirmScreen(),
      'c_rest': const CooldownScreen(),
      'c_riddle': const WordRiddleScreen(),
      'c_history': const DonationHistoryScreen(),
      'c_certificate': const CertificateScreen(record: record, donationNumber: 1, donorName: _myName),
      'd_donor': const DonorDetailsScreen(donorId: _other, name: _otherName, initials: 'LB', bloodGroup: 'O+', isVerified: true, distanceKm: 12.4, isAvailable: true),
      'd_picker': const LocationPickerScreen(),
      'd_location_question': const LocationPermissionScreen(),
      'd_alerts_question': const TurnOnAlertsScreen(next: SizedBox()),
      'd_registered': const VerifyingScreen(),
      'd_update': const UpdateRequiredScreen(storeUrl: 'https://example.com'),
      'd_whatsapp_code': CodeEntryScreen(
        destination: 'WhatsApp on ••••• ••210', icon: RbGlyph.phone, backTooltip: 'Not now', help: 'No message? Check that this number is on WhatsApp.',
        note: 'The code works for 10 minutes. Never share it with anyone.', resendAfterSeconds: 60, onResend: () async => 60, onVerify: (_) async {},
      ),
      'e_profile': const ProfileScreen(),
      'e_personal': const PersonalInformationScreen(),
      'e_username': const UsernameScreen(currentUsername: _me),
      'e_emergency': const EmergencyContactScreen(),
      'e_settings': const SettingsScreen(),
      'e_notifications': const NotificationsScreen(),
      'e_help': const HelpSupportScreen(),
      'e_reports': const MyReportsScreen(),
      'e_about': const AboutScreen(),
      'e_testimonials': const TestimonialsScreen(),
      'e_partner': const CorporatePartnershipsScreen(),
      'e_legal': const LegalReaderScreen(title: 'Privacy policy'),
    };
    final navigator = t.state<NavigatorState>(find.byType(Navigator).first);
    for (final MapEntry(key: name, value: page) in pages.entries) {
      navigator.push(MaterialPageRoute<void>(builder: (_) => page)).ignore();
      await look(name);
      await popToRoot(t);
    }
  });
}
