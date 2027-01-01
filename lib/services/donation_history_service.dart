import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'backend.dart';

@immutable
class DonationRecord {
  final String hospital;
  final String date;
  final String bloodGroup;

  const DonationRecord({required this.hospital, required this.date, required this.bloodGroup});
}

abstract class DonationHistoryService {
  Future<List<DonationRecord>> fetchHistory();
}

const _months = [
  '', 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// "1 Jan 2027", the one way the app writes a date with its year.
String shortDate(DateTime d) => '${d.day} ${_months[d.month]} ${d.year}';

/// Real `donation_history` query. The records carry the place and the donor's
/// own blood group; very old ones lack the place, which their request has.
class FirestoreDonationHistoryService implements DonationHistoryService {
  final _db = FirebaseFirestore.instance;

  @override
  Future<List<DonationRecord>> fetchHistory() async {
    final uid = Backend.instance.currentUser?.uid;
    if (uid == null) return [];

    final historySnap = await _db
        .collection('donation_history')
        .where('donor_id', isEqualTo: uid)
        .orderBy('donation_date', descending: true)
        .get();

    final records = <DonationRecord>[];
    for (final doc in historySnap.docs) {
      final data = doc.data();
      final date = (data['donation_date'] as Timestamp?)?.toDate();
      final requestId = data['request_id'] as String?;
      var hospital = data['hospital'] as String? ?? '';
      final bloodGroup = data['blood_group'] as String? ?? '';
      // Older records only point at the request — look the place up there. Its
      // blood group is the patient's, so that one is never taken from it.
      if (hospital.isEmpty && requestId != null) {
        try {
          final req = (await _db.collection('requests').doc(requestId).get()).data();
          hospital = req?['location_label'] as String? ?? '';
        } catch (_) {}
      }
      records.add(DonationRecord(
        hospital: Backend.shortPlace(hospital, fallback: 'Blood donation'),
        date: date == null ? '' : shortDate(date),
        bloodGroup: bloodGroup,
      ));
    }
    return records;
  }
}
