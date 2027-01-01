import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'backend.dart';
import 'call_service.dart';
import 'push_service.dart';
import 'chat_service.dart';

/// The user's data rights in-app: a full export (DPDP right to access) and
/// account deletion (App Store guideline 5.1.1(v) and Google Play's
/// account-deletion policy both require deletion to be startable inside
/// the app, not just by email).
class AccountService {
  AccountService._();
  static final AccountService instance = AccountService._();

  final _db = FirebaseFirestore.instance;
  final _auth = FirebaseAuth.instance;
  String get _uid => _auth.currentUser!.uid;

  /// Everything stored against this account, as pretty-printed JSON. The
  /// ID-proof image is reported as present/absent rather than inlined — it
  /// can be megabytes of base64.
  Future<String> exportMyData() async {
    const server = GetOptions(source: Source.server); // offline the phone's memory would give half of it as if it were all
    final donor = (await _db.collection('donors').doc(_uid).get(server)).data() ?? {};
    if (donor.containsKey('id_proof_base64')) {
      donor['id_proof_base64'] = '[image on file — ask us for a copy]';
    }
    final asRequester = await _db.collection('requests').where('requester_uid', isEqualTo: _uid).get(server);
    final asDonor = await _db.collection('requests').where('matched_donor_id', isEqualTo: _uid).get(server);
    final history = await _db.collection('donation_history').where('donor_id', isEqualTo: _uid).get(server);
    final submissions = await _db.collection('support_submissions').where('reporter_uid', isEqualTo: _uid).get(server);
    final replies = await _db.collection('support_replies').where('to_uid', isEqualTo: _uid).get(server);

    final export = {
      'exported_at': DateTime.now().toUtc().toIso8601String(),
      'account_id': _uid,
      'profile': donor,
      'requests_you_raised': [for (final d in asRequester.docs) {'id': d.id, ...d.data()}],
      'requests_you_accepted': [for (final d in asDonor.docs) {'id': d.id, ...d.data()}],
      'donation_history': [for (final d in history.docs) {'id': d.id, ...d.data()}],
      'support_submissions': [for (final d in submissions.docs) {...d.data(), 'id': d.id}],
      'support_replies': [for (final d in replies.docs) {...d.data(), 'id': d.id}],
    };
    return JsonEncoder.withIndent('  ', (value) {
      if (value is Timestamp) return value.toDate().toUtc().toIso8601String();
      if (value is GeoPoint) return {'lat': value.latitude, 'lng': value.longitude};
      return value.toString();
    }).convert(export);
  }

  /// Permanently deletes the account. Order matters: everything that needs
  /// the user's own auth to pass firestore.rules runs first, the auth user
  /// itself last.
  ///
  /// What happens to shared records:
  /// - photos and community posts are deleted (the server removes a
  ///   published testimonial with the profile: `onDonorDeleted`);
  /// - own open/matched requests are cancelled, then the requester's name
  ///   and phone are scrubbed off them;
  /// - a match this user accepted is released back to `open` so the
  ///   requester can still find someone, and the donor's name/phone are
  ///   removed from it;
  /// - a match where either person already confirmed the donation stays and
  ///   is completed by the server, without this user's name;
  /// - every chat message this user sent is deleted;
  /// - donation_history rows stay (they only hold the now-orphaned uid —
  ///   an anonymous count, not personal data).
  Future<void> deleteMyAccount() async {
    final user = _auth.currentUser;
    if (user == null) return;
    // No internet: say so now. What follows would wait, and go out hours later.
    await _db.collection('donors').doc(_uid).get(const GetOptions(source: Source.server)).timeout(const Duration(seconds: 10));
    await CallService.instance.endForSignOut();
    // The files first: while the photo server can't be reached nothing else
    // has been taken apart, and the person can simply try again.
    await Backend.instance.deletePhotosAndPosts(_uid);

    final asRequester = await _db.collection('requests').where('requester_uid', isEqualTo: _uid).get();
    for (final doc in asRequester.docs) {
      if (const ['open', 'matched'].contains(doc.data()['status']) && !Backend.donationConfirmed(doc.data())) {
        await Backend.instance.cancelRequest(doc.id);
      }
      await ChatService.instance.deleteMyMessages(doc.id).catchError((_) {});
      await doc.reference.update({'requester_name': 'Deleted user', 'requester_username': FieldValue.delete(), 'requester_phone': FieldValue.delete(), 'requester_deleted': true, 'last_message': FieldValue.delete()});
    }

    final asDonor = await _db.collection('requests').where('matched_donor_id', isEqualTo: _uid).get();
    for (final doc in asDonor.docs) {
      await ChatService.instance.deleteMyMessages(doc.id).catchError((_) {});
      if (doc.data()['status'] == 'matched' && !Backend.donationConfirmed(doc.data())) {
        await Backend.instance.releaseMatch(doc.id);
      } else {
        await doc.reference.update({'matched_donor_name': 'Deleted user', 'matched_donor_username': FieldValue.delete(), 'matched_donor_phone': FieldValue.delete(), 'matched_donor_deleted': true, 'last_message': FieldValue.delete()});
      }
    }

    await PushService.instance.unregisterDevice();
    // Delete in bounded pages while our own authentication still exists.
    for (final entry in {'support_submissions': 'reporter_uid', 'support_replies': 'to_uid'}.entries) {
      while (true) {
        final page = await _db.collection(entry.key).where(entry.value, isEqualTo: _uid).limit(200).get();
        if (page.docs.isEmpty) break;
        final batch = _db.batch();
        for (final doc in page.docs) { batch.delete(doc.reference); }
        await batch.commit();
      }
    }
    final username = (await _db.collection('donors').doc(_uid).get()).data()?['username'] as String?;
    final removal = _db.batch();
    if (username != null) removal.delete(_db.collection('usernames').doc(username));
    removal.delete(_db.collection('donors_public').doc(_uid));
    removal.delete(_db.collection('donors').doc(_uid));
    Backend.instance.leaving = true;
    try {
      await removal.commit();
      // The sign-in account goes last (deleteMyAuthAccount). If this step
      // fails the user can simply retry: every step above is safe to repeat.
      await Backend.instance.deleteMyAuthAccount();
    } catch (_) {
      Backend.instance.leaving = false;
      rethrow;
    }
    await Backend.instance.signOut();
  }
}
