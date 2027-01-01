import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/backend.dart' show firstWordOf;
import '../services/emergency_contact_service.dart';
import '../services/indian_mobile.dart';
import '../services/phone_privacy.dart';
import '../theme/app_colors.dart';
import '../widgets/loading_button.dart';
import '../widgets/rb_ui.dart';
import '../widgets/state_card.dart';
import '../widgets/rb_icon.dart';

/// The person to call if something goes wrong during a donation: saved on this
/// phone only, and called only by the button here, which the page says.
class EmergencyContactScreen extends StatefulWidget {
  const EmergencyContactScreen({super.key});

  @override
  State<EmergencyContactScreen> createState() => _EmergencyContactScreenState();
}

class _EmergencyContactScreenState extends State<EmergencyContactScreen> {
  final _service = EmergencyContactService();

  final _nameController = TextEditingController();
  final _relationshipController = TextEditingController();
  final _phoneController = TextEditingController();

  bool _loading = true;
  bool _saving = false;
  bool _editing = false;
  String? _nameError;
  String? _phoneError;
  EmergencyContact? _contact;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _relationshipController.dispose();
    _phoneController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final contact = await _service.load();
    if (!mounted) return;
    setState(() {
      _contact = contact;
      _loading = false;
      _editing = contact == null;
      if (contact != null) {
        _nameController.text = contact.name;
        _relationshipController.text = contact.relationship;
      }
    });
  }

  Future<void> _save() async {
    final name = _nameController.text.trim();
    final phone = _phoneController.text.trim();

    setState(() {
      _nameError = name.isEmpty ? 'Enter a name' : null;
      _phoneError = phone.isEmpty && _contact == null
          ? 'Enter a phone number'
          : phone.isEmpty
              ? null
          : (phone.length != 10 || !RegExp(r'^[0-9]+$').hasMatch(phone))
              ? 'Enter a valid 10-digit number'
              : null;
    });
    if (_nameError != null || _phoneError != null) return;

    setState(() => _saving = true);
    final contact = EmergencyContact(
      name: name,
      relationship: _relationshipController.text.trim(),
      // Left empty while editing = keep the saved number (never re-shown).
      phone: phone.isEmpty ? _contact!.phone : phone,
    );
    await _service.save(contact);
    if (!mounted) return;
    setState(() {
      _contact = contact;
      _saving = false;
      _editing = false;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Emergency contact saved')),
    );
  }

  /// Opens the phone's own dialler with the number; the person presses call there.
  Future<void> _call() async {
    final opened = await launchUrl(Uri(scheme: 'tel', path: '+91${_contact!.phone}'), mode: LaunchMode.externalApplication).catchError((_) => false);
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Couldn’t open that on this phone.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.warmPageBackground,
      body: SafeArea(
        child: Column(
          children: [
            SizedBox(
              height: 52,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: IconButton(
                      tooltip: 'Back',
                      icon: const RbIcon(RbGlyph.back, color: AppColors.textPrimaryWarm),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 48),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('Emergency contact', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: AppColors.textPrimaryWarm)),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                  : SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
                      child: _editing ? _form() : _summary(),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _summary() {
    final contact = _contact!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border.all(color: AppColors.cardBorderWarm),
            borderRadius: BorderRadius.circular(18),
            boxShadow: const [
              BoxShadow(color: AppColors.shadowCard, blurRadius: 10, offset: Offset(0, 3)),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: const BoxDecoration(color: AppColors.primaryLightTint, shape: BoxShape.circle),
                    alignment: Alignment.center,
                    child: const RbIcon(RbGlyph.person, size: 22, color: AppColors.primary),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          contact.name,
                          style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600, color: AppColors.textPrimaryWarm),
                        ),
                        if (contact.relationship.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(
                            contact.relationship,
                            style: const TextStyle(fontSize: 12.5, color: AppColors.textMuted),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Container(height: 1, color: AppColors.dividerWarm),
              const SizedBox(height: 16),
              Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(color: AppColors.dividerWarm, borderRadius: BorderRadius.circular(10)),
                    alignment: Alignment.center,
                    child: const RbIcon(RbGlyph.phone, size: 15, color: AppColors.textSecondary),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    maskPhone(contact.phone),
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppColors.textPrimaryWarm),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        ElevatedButton(onPressed: _call, child: Text('Call ${firstWordOf(contact.name)}', maxLines: 1, overflow: TextOverflow.ellipsis)),
        const SizedBox(height: 10),
        OutlinedButton(
          onPressed: () => setState(() => _editing = true),
          child: const Text('Edit contact'),
        ),
        const SizedBox(height: 20),
        _localNote(),
      ],
    );
  }

  Widget _form() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_contact == null) ...[
          StateCard.empty(
            title: 'No emergency contact yet',
            icon: RbGlyph.phone,
          ),
          const SizedBox(height: 4),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              'The person you would call if something goes wrong during a donation.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary, height: 1.5),
            ),
          ),
          const SizedBox(height: 22),
        ],
        RbField(
          'Full name',
          TextField(
            controller: _nameController,
            textCapitalization: TextCapitalization.words,
            decoration: InputDecoration(hintText: 'e.g. Meera Sharma', errorText: _nameError),
          ),
        ),
        const SizedBox(height: 16),
        RbField(
          'Relationship',
          TextField(
            controller: _relationshipController,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(hintText: 'e.g. Sister (optional)'),
          ),
        ),
        const SizedBox(height: 16),
        RbField(
          'Phone number',
          TextField(
            controller: _phoneController,
            keyboardType: TextInputType.phone,
            inputFormatters: const [IndianMobileFormatter()],
            decoration: InputDecoration(
              hintText: _contact == null ? '10-digit number' : 'New number, or leave empty to keep ${maskPhone(_contact!.phone)}',
              errorText: _phoneError,
            ),
          ),
        ),
        const SizedBox(height: 24),
        LoadingButton(
          label: 'Save contact',
          isLoading: _saving,
          onPressed: _save,
        ),
        if (_contact != null) ...[
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _saving ? null : () => setState(() => _editing = false),
            style: OutlinedButton.styleFrom(foregroundColor: AppColors.textSecondary),
            child: const Text('Cancel'),
          ),
        ],
        const SizedBox(height: 20),
        _localNote(),
      ],
    );
  }

  Widget _localNote() => Container(
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: AppColors.dividerWarm,
          borderRadius: BorderRadius.circular(14),
        ),
        child: const Text(
          'Saved on this phone only, until you log out. Nobody else can see it, and that includes Rakta Bandhan. We never call them for you: use the Call button.',
          style: TextStyle(fontSize: 12, color: AppColors.textSecondary, height: 1.5),
        ),
      );
}
