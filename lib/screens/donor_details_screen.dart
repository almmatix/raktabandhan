import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import '../services/backend.dart';
import 'create_request_screen.dart';
import '../theme/app_colors.dart';
import '../theme/app_text_styles.dart';
import '../theme/app_theme.dart';
import '../widgets/blood_group_droplet.dart';
import '../widgets/identity_disc.dart';
import '../widgets/rb_ui.dart';
import '../widgets/rb_icon.dart';

/// Pre-match donor discovery screen — the final artifact's "Donor details"
/// section: "built around trust and disclosure". Deliberately has no
/// call or message actions — contact details are only real once a request is
/// accepted (see MatchContactScreen). Showing them here would be
/// fabricating access to sensitive donor information the donor hasn't
/// agreed to share yet.
///
/// Everything shown comes from the donor's public listing (`donors_public`):
/// group, availability, verification, neighbourhood and `updated_at`. There
/// is no donation count — other donors' fulfilled requests aren't readable
/// under the rules, so any count here would be invented.
class DonorDetailsScreen extends StatefulWidget {
  final String donorId;
  final String name;
  final String initials;
  final String bloodGroup;
  final bool isVerified;
  final double? distanceKm;
  final bool isAvailable;

  /// Opened from a match: this donor already accepted, so there is no
  /// "request" action.
  final bool matched;

  const DonorDetailsScreen({
    super.key,
    required this.donorId,
    required this.name,
    required this.initials,
    required this.bloodGroup,
    required this.isVerified,
    required this.distanceKm,
    required this.isAvailable,
    this.matched = false,
  });

  @override
  State<DonorDetailsScreen> createState() => _DonorDetailsScreenState();
}

class _DonorDetailsScreenState extends State<DonorDetailsScreen> {
  /// The public listing: neighbourhood name and when it was last updated.
  /// Contact details are never read here.
  late final Future<Map<String, dynamic>?> _public = FirebaseFirestore.instance.collection('donors_public').doc(widget.donorId).get().then((s) => s.data());

  String _updatedLabel(Timestamp? updatedAt) {
    if (updatedAt == null) return '';
    final diff = DateTime.now().difference(updatedAt.toDate());
    if (diff.inHours < 24) return 'Profile updated today';
    if (diff.inDays < 7) return 'Profile updated ${diff.inDays}d ago';
    if (diff.inDays < 60) return 'Profile updated ${(diff.inDays / 7).floor()}w ago';
    return 'Profile updated ${(diff.inDays / 30).floor()} months ago';
  }

  @override
  Widget build(BuildContext context) {
    final firstName = widget.name.trim().split(RegExp(r'\s+')).first;
    final km = widget.distanceKm;
    return Scaffold(
      backgroundColor: AppColors.warmPageBackground,
      appBar: AppBar(
        backgroundColor: AppColors.warmPageBackground,
        elevation: 0,
        leading: IconButton(
          tooltip: 'Back',
          icon: const RbIcon(RbGlyph.back, color: AppColors.textPrimaryWarm),
          onPressed: () => Navigator.pop(context),
        ),
        title: const Text('Donor profile', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: AppColors.textPrimaryWarm)),
        centerTitle: false,
      ),
      bottomNavigationBar: widget.matched ? null : SafeArea(
        minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.isAvailable) ...[
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => CreateRequestScreen(like: {'blood_group': widget.bloodGroup}))),
                  child: Text('Ask nearby donors for ${widget.bloodGroup}'),
                ),
              ),
              const SizedBox(height: 8),
              const Text('This goes to all compatible donors nearby, not only this donor.',
                  textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: AppColors.ink2, height: 1.35)),
            ] else
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
                decoration: BoxDecoration(color: AppColors.sand, borderRadius: BorderRadius.circular(AppTheme.controlRadius)),
                child: Text('$firstName isn’t accepting requests right now', textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: AppColors.ink2)),
              ),
          ],
        ),
      ),
      body: FutureBuilder<Map<String, dynamic>?>(
        future: _public,
        builder: (context, snapshot) {
          final pub = snapshot.data;
          final area = (pub?['area'] as String?)?.trim();
          final updatedAt = pub?['updated_at'] as Timestamp?;
          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            children: [
              RbCard(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
                child: Column(
                  children: [
                    // Profile photos are private to their owner, so other
                    // people always see the initials disc.
                    IdentityDisc(
                      initials: widget.initials,
                      size: 88,
                      isPublic: true,
                      bloodGroup: widget.bloodGroup,
                    ),
                    const SizedBox(height: 14),
                    Text(widget.name, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.display(fontSize: 25, color: AppColors.ink, height: 1.15)),
                    FutureBuilder(
                      future: _public,
                      builder: (context, snap) {
                        final username = snap.data?['username'] as String?;
                        if (username == null) return const SizedBox.shrink();
                        return Padding(padding: const EdgeInsets.only(top: 4), child: Text('@$username', textAlign: TextAlign.center, style: const TextStyle(fontSize: 14, color: AppColors.ink2)));
                      },
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        RbChip(
                          widget.isVerified ? 'ID checked' : 'Not yet verified',
                          icon: widget.isVerified ? RbGlyph.verified : RbGlyph.shield,
                          tone: widget.isVerified ? RbTone.success : RbTone.neutral,
                        ),
                        if (widget.matched)
                          const RbChip('Accepted your request', icon: RbGlyph.connect, tone: RbTone.red)
                        else
                        RbChip(
                          widget.isAvailable ? 'Available now' : 'Not available',
                          icon: widget.isAvailable ? RbGlyph.checkCircle : RbGlyph.clock,
                          tone: widget.isAvailable ? RbTone.success : RbTone.neutral,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _statTile(
                      BloodGroupDroplet(label: widget.bloodGroup, size: 34, fontSize: 11.5, serif: true),
                      'Blood group',
                    ),
                    const SizedBox(width: 10),
                    _statTile(
                      Text(km == null ? '—' : km < 1 ? '< 1' : (km < 10 ? km.toStringAsFixed(1) : '${km.round()}'), style: AppTextStyles.display(fontSize: 24, color: AppColors.ink, height: 1.2)),
                      km == null ? 'Distance unknown' : 'km away',
                    ),
                  ],
                ),
              ),
              const RbSectionLabel('About this donor'),
              RbListGroup(
                children: [
                  RbRow(
                    icon: RbGlyph.pin,
                    title: snapshot.connectionState == ConnectionState.waiting
                        ? 'Loading area…'
                        : (area == null || area.isEmpty ? 'Area not shared' : 'Approx. area: $area'),
                    subtitle: 'Shown to about 1 km — never an exact address',
                  ),
                  RbRow(
                    icon: RbGlyph.droplet,
                    title: '${widget.bloodGroup} donor',
                    subtitle: 'Can give to ${[for (final e in bloodCompatibility.entries) if (e.value.contains(widget.bloodGroup)) e.key].join(', ')}',
                  ),
                  if (updatedAt != null)
                    RbRow(icon: RbGlyph.clock, tone: RbTone.neutral, title: _updatedLabel(updatedAt)),
                ],
              ),
              const RbSectionLabel('Privacy'),
              RbCard(
                color: AppColors.goldTint,
                child: const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    RbIcon(RbGlyph.shield, size: 18, color: AppColors.goldDeep),
                    SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Phone numbers are never shown. Once a donor accepts your request you can message and call each other inside the app.',
                        style: TextStyle(fontSize: 13.5, color: AppColors.goldDeepest, height: 1.5),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _statTile(Widget value, String label) {
    return Expanded(
      child: Container(
        constraints: const BoxConstraints(minHeight: 92),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(color: Colors.white, border: Border.all(color: AppColors.warmBorder), borderRadius: BorderRadius.circular(AppTheme.controlRadius)),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            value,
            const SizedBox(height: 4),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, color: AppColors.ink2)),
          ],
        ),
      ),
    );
  }
}
