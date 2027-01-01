import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

@immutable
class EmergencyContact {
  final String name;
  final String relationship;
  final String phone;

  const EmergencyContact({
    required this.name,
    required this.relationship,
    required this.phone,
  });
}

/// The person to tell if something goes wrong during a donation. Kept on this
/// phone only (owner's decision M3) and gone at log-out (Backend.signOut).
class EmergencyContactService {
  static const _kName = 'rb_ec_name';
  static const _kRelationship = 'rb_ec_relationship';
  static const _kPhone = 'rb_ec_phone';
  static const keys = [_kName, _kRelationship, _kPhone];

  Future<EmergencyContact?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString(_kName);
    final phone = prefs.getString(_kPhone);
    if (name == null || phone == null) return null;
    return EmergencyContact(
      name: name,
      relationship: prefs.getString(_kRelationship) ?? '',
      phone: phone,
    );
  }

  Future<void> save(EmergencyContact contact) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kName, contact.name);
    await prefs.setString(_kRelationship, contact.relationship);
    await prefs.setString(_kPhone, contact.phone);
  }
}
