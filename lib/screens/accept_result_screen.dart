import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/backend.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_text_styles.dart';
import '../widgets/two_person_connection.dart';
import 'match_contact_screen.dart';
import '../widgets/rb_icon.dart';

enum AcceptOutcome { success, claimed, blocked }

/// Result of a real Backend.instance.acceptRequest() call (success/claimed),
/// or of the frontend's own single-active-match guard (blocked) — see
/// RequestDetailScreen. No new backend logic here, just presenting the
/// outcome already determined there.
///
/// The success case is one of the app's emotional-peak "Matched" moments
/// per Rakta Bandhan Mobile's isAcceptResult/acceptSuccess reference — same
/// ember/ring/two-avatar grammar as Donor Found and Match Contact. Claimed
/// and blocked stay on the quiet cream ground, matching that same reference.
class AcceptResultScreen extends StatelessWidget {
  final AcceptOutcome outcome;
  final String? activeRequestId;

  /// The accepted request, followed live. Tests bring their own.
  @visibleForTesting
  final Stream<Map<String, dynamic>?>? request;

  const AcceptResultScreen({super.key, required this.outcome, this.activeRequestId, this.request});

  void _goHome(BuildContext context) => Navigator.of(context).popUntil((route) => route.isFirst);

  @override
  Widget build(BuildContext context) {
    if (outcome == AcceptOutcome.success) return _SuccessConnection(requestId: activeRequestId!, request: request);

    return Scaffold(
      backgroundColor: AppColors.warmPageBackground,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 30),
            child: Column(
              children: [
                if (outcome == AcceptOutcome.claimed) ..._claimed(context),
                if (outcome == AcceptOutcome.blocked) ..._blocked(context),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _claimed(BuildContext context) => [
        Container(
          width: 64,
          height: 64,
          decoration: const BoxDecoration(color: AppColors.primaryLightTint, shape: BoxShape.circle),
          alignment: Alignment.center,
          child: const RbIcon(RbGlyph.closeCircle, size: 28, color: AppColors.primary),
        ),
        const SizedBox(height: 16),
        const Text('No longer open', textAlign: TextAlign.center, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w500, color: AppColors.textPrimaryWarm)),
        const SizedBox(height: 8),
        const Text(
          'Another donor accepted it first, or it was cancelled. Thank you for being ready to help.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13.5, color: AppColors.textSecondary, height: 1.5),
        ),
        const SizedBox(height: 22),
        SizedBox(width: double.infinity, child: OutlinedButton(onPressed: () => _goHome(context), child: const Text('Back to home'))),
      ];

  List<Widget> _blocked(BuildContext context) => [
        Container(
          width: 64,
          height: 64,
          decoration: const BoxDecoration(color: AppColors.warmAmberBg, shape: BoxShape.circle),
          alignment: Alignment.center,
          child: const RbIcon(RbGlyph.alert, size: 28, color: AppColors.warmAmberText),
        ),
        const SizedBox(height: 16),
        const Text('You already have an active match', textAlign: TextAlign.center, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w500, color: AppColors.textPrimaryWarm)),
        const SizedBox(height: 8),
        const Text(
          'You can only hold one active match at a time. Finish or cancel your current match before accepting a new request.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13.5, color: AppColors.textSecondary, height: 1.5),
        ),
        const SizedBox(height: 22),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            onPressed: () => Navigator.pushReplacement(
              context,
              MaterialPageRoute(builder: (context) => MatchContactScreen(requestId: activeRequestId!)),
            ),
            child: const Text('View my active match'),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(width: double.infinity, child: OutlinedButton(onPressed: () => _goHome(context), child: const Text('Back to home'))),
      ];
}

class _SuccessConnection extends StatefulWidget {
  final String requestId;
  final Stream<Map<String, dynamic>?>? request;

  const _SuccessConnection({required this.requestId, this.request});

  @override
  State<_SuccessConnection> createState() => _SuccessConnectionState();
}

class _SuccessConnectionState extends State<_SuccessConnection> {
  late final Stream<Map<String, dynamic>?> _request = widget.request ?? Backend.instance.requestStream(widget.requestId);

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AppTheme.systemBarsOnDark,
      child: Scaffold(
        backgroundColor: AppColors.gradientEmberStart,
        body: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment(-0.25, -1),
              end: Alignment(0.25, 1),
              colors: [AppColors.gradientEmberStart, AppColors.gradientEmberMid, AppColors.gradientEmberEnd],
              stops: [0, 0.68, 1],
            ),
          ),
          child: SafeArea(
            child: StreamBuilder<Map<String, dynamic>?>(
              stream: _request,
              builder: (context, requestSnap) {
                if (requestSnap.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white));
                }
                // Accepted either way; without a connection only the details are missing.
                final request = requestSnap.data ?? {};
                // The donor may be about to leave for the hospital: say so here, at once.
                final cancelled = request['status'] == 'cancelled' || (requestSnap.data == null && !requestSnap.hasError);
                final bloodGroup = request['blood_group'] as String? ?? '';
                final units = request['units_needed'] ?? 1;
                final location = Backend.shortPlace(request['location_label'] as String?, fallback: 'the requester');
                // requester_name is denormalized onto the request doc at
                // creation (see Backend.createRequest) specifically so this
                // screen never needs to read donors/{requester_uid} directly
                // — under firestore.rules that doc is owner/admin-only.
                final name = request['requester_name'] as String? ?? 'the requester';
                final initials = name.trim().isEmpty || name == 'the requester'
                    ? '?'
                    : initialsOf(name.trim());

                return CustomScrollView(
                  slivers: [
                    // The picture takes what is left; on a small phone with large text the page scrolls.
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: Column(
                        children: [
                          const SizedBox(height: 48),
                          Expanded(
                            child: Stack(
                              children: [
                                const SizedBox(width: double.infinity, height: 200),
                                if (!cancelled) Positioned.fill(child: TwoPersonConnection(leftLabel: 'You', rightInitials: initials)),
                              ],
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 28),
                            child: Column(
                              children: [
                                Text(cancelled ? 'Request cancelled' : "You're connected", style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, letterSpacing: 0.1, color: AppColors.onEmberEyebrow)),
                                const SizedBox(height: 12),
                                Text(
                                  '${name == 'the requester' ? 'The requester' : name} ${cancelled ? 'no longer needs this donation' : 'is\nexpecting you'}',
                                  textAlign: TextAlign.center,
                                  style: AppTextStyles.display(fontSize: 28, color: AppColors.onEmberStrong, height: 1.2),
                                ),
                                if (request.isNotEmpty) ...[
                                  const SizedBox(height: 12),
                                  Text(
                                    cancelled ? 'Thank you for stepping up.' : '$bloodGroup · $units unit${units == 1 ? '' : 's'} · $location',
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(fontSize: 13.5, color: AppColors.onEmberMuted, height: 1.6),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 24),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(28, 0, 28, 20),
                            child: SizedBox(
                              width: double.infinity,
                              child: ElevatedButton(
                                style: ElevatedButton.styleFrom(backgroundColor: AppColors.warmPageBackground, foregroundColor: AppColors.gradientEmberMid),
                                onPressed: () => cancelled
                                    ? Navigator.of(context).popUntil((route) => route.isFirst)
                                    : Navigator.pushReplacement(
                                        context,
                                        MaterialPageRoute(builder: (context) => MatchContactScreen(requestId: widget.requestId)),
                                      ),
                                child: Text(cancelled ? 'Back to home' : 'View contact details', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
