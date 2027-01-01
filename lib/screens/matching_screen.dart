import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/backend.dart';
import '../services/nearby_donors.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../widgets/confirm_sheet.dart';
import '../widgets/radar_search.dart';
import '../widgets/replace_screen.dart';
import 'cancel_confirm_screen.dart';
import 'donor_found_screen.dart';
import 'no_donor_found_screen.dart';
import 'tracking_screen.dart';
import '../widgets/rb_icon.dart';

/// Matching / searching — the final artifact's ember-field emotional-peak
/// state. Everything shown here is real: the request document itself
/// (watched live, so a real donor accepting elsewhere navigates this screen
/// forward on its own), the count of currently-available compatible donors,
/// elapsed real time since the request was raised, and — once the push
/// function writes it — `notified_count`, how many donors it alerted. There
/// are no ladder/escalation stages, so none are shown. The screen moves on
/// only when the request's own status does, never by this phone's clock.
class MatchingScreen extends StatefulWidget {
  final String requestId;
  final String bloodGroup;
  final String urgency;

  const MatchingScreen({super.key, required this.requestId, required this.bloodGroup, required this.urgency});

  @override
  State<MatchingScreen> createState() => _MatchingScreenState();
}

class _MatchingScreenState extends State<MatchingScreen> {
  StreamSubscription<Map<String, dynamic>?>? _requestSub;
  Timer? _countTimer;
  bool _countStarted = false;
  Timer? _tick;

  Map<String, dynamic>? _request;
  int? _compatibleAvailableCount;
  /// Set by the nearby-donor push function once it has alerted donors.
  int? _notifiedCount;
  bool _navigated = false;
  bool _cancelling = false;
  bool _searchPhaseOver = false;
  Timer? _searchPhaseTimer;

  @override
  void initState() {
    super.initState();
    _searchPhaseTimer = Timer(const Duration(seconds: 15), () {
      if (mounted) setState(() => _searchPhaseOver = true);
    });
    _requestSub = Backend.instance.requestStream(widget.requestId).listen(_onRequestUpdate, onError: (_) {});

    // Real elapsed-time display and a real expiry check — no fixed-delay
    // simulation of an outcome.
    _tick = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) setState(() {});
      _follow();
    });
  }

  void _onRequestUpdate(Map<String, dynamic>? data) {
    if (!mounted) return;
    if (data == null) return;
    setState(() {
      _request = data;
      _notifiedCount = (data['notified_count'] as num?)?.toInt();
    });
    // Count compatible donors around the request's own location — bounded
    // query (NearbyDonors), started once the request doc gives us a point.
    final lat = (data['lat'] as num?)?.toDouble();
    final lng = (data['lng'] as num?)?.toDouble();
    if (!_countStarted && lat != null && lng != null) {
      _countStarted = true;
      final compatibleGroups = bloodCompatibility[widget.bloodGroup] ?? const <String>[];
      Future<void> refresh() async {
        try {
          final n = await NearbyDonors.countCompatible(lat, lng, compatibleGroups, except: Backend.instance.currentUser?.uid);
          if (mounted) setState(() => _compatibleAvailableCount = n);
        } catch (_) {}
      }
      refresh();
      // A count, not a live listener: refreshed once a minute is plenty for
      // "N donors nearby", and costs ~9 reads a minute instead of re-billing
      // every donor document that changes.
      _countTimer = Timer.periodic(const Duration(minutes: 1), (_) => refresh());
    }
    _follow();
  }

  /// Leaves this screen when the request moves on. Not while this phone's own
  /// cancel is on its way: a donor may have been faster.
  void _follow() {
    final request = _request;
    if (request == null || _cancelling || !mounted) return;
    switch (request['status']) {
      case 'matched':
        _goTo(DonorFoundScreen(requestId: widget.requestId));
      case 'fulfilled':
        _goTo(TrackingScreen(requestId: widget.requestId));
      case 'expired':
        _goTo(NoDonorFoundScreen(requestId: widget.requestId));
      case 'cancelled': // on another phone, or by the server, which says why
        _goTo(CancelConfirmScreen(note: requestOutcomeNote(request, forRequester: true)));
      default:
        Backend.instance.expireIfStale(widget.requestId, request);
    }
  }

  void _goTo(Widget next) {
    if (_navigated) return;
    _navigated = true;
    replaceScreen(context, next);
  }

  /// The request stays open and visible to donors — the requester just
  /// stops watching this screen. The live status is always one tap away
  /// under Request → My requests → Track status.
  void _keepWaitingInBackground() {
    _navigated = true;
    Navigator.of(context).popUntil((route) => route.isFirst);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Still searching. Follow it in the Request tab, under Yours.')),
    );
  }

  Future<void> _cancel() async {
    if (_cancelling) return;
    final confirmed = await ConfirmSheet.show(
      context,
      title: 'Cancel this request?',
      message: 'Donors will stop seeing it. Choose "Keep waiting" instead if you just want to leave this screen — the search carries on.',
      confirmLabel: 'Cancel request',
    );
    if (!confirmed || !mounted) return;
    setState(() => _cancelling = true);
    try {
      await Backend.instance.cancelRequest(widget.requestId);
      if (mounted) _goTo(const CancelConfirmScreen());
    } catch (e) {
      if (!mounted) return;
      setState(() => _cancelling = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(Backend.actionError(e, 'Could not cancel this request. Please try again.'))));
      _follow();
    }
  }

  @override
  void dispose() {
    _requestSub?.cancel();
    _countTimer?.cancel();
    _tick?.cancel();
    _searchPhaseTimer?.cancel();
    super.dispose();
  }

  String get _waitingLabel {
    final createdAt = (_request?['created_at'] as Timestamp?)?.toDate();
    if (createdAt == null) return 'Just now';
    final mins = DateTime.now().difference(createdAt).inMinutes;
    if (mins < 1) return 'Just now';
    if (mins < 60) return 'Waiting $mins min';
    return 'Waiting ${(mins / 60).floor()}h ${mins % 60}m';
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AppTheme.systemBarsOnDark,
      child: Scaffold(
        backgroundColor: AppColors.gradientMatchingStart,
        body: Container(
          width: double.infinity,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment(-0.3, -1),
              end: Alignment(0.3, 1),
              colors: [AppColors.gradientMatchingStart, AppColors.gradientMatchingEnd],
            ),
          ),
          child: SafeArea(
            child: Column(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 14),
                    child: Column(
                      children: [
                        const SizedBox(height: 10),
                        RadarSearch(bloodGroup: widget.bloodGroup, found: _compatibleAvailableCount, size: 228),
                        const SizedBox(height: 22),
                        Text(_searchPhaseOver ? 'Still waiting' : 'Searching', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, letterSpacing: 0.2, color: AppColors.onEmberEyebrow)),
                        const SizedBox(height: 10),
                        Text(
                          _searchPhaseOver ? "No match confirmed yet — this screen updates the moment a donor accepts" : 'Visible now to compatible donors nearby',
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AppColors.onEmberStrong, height: 1.35),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _compatibleAvailableCount == null
                              ? _waitingLabel
                              : '$_waitingLabel · $_compatibleAvailableCount compatible donor${_compatibleAvailableCount == 1 ? '' : 's'} available',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 11.5, color: Colors.white.withValues(alpha: 0.5)),
                        ),
                        if (_notifiedCount != null) ...[
                          const SizedBox(height: 12),
                          Text(
                            'We alerted $_notifiedCount donor${_notifiedCount == 1 ? '' : 's'} near you',
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: AppColors.onEmber),
                          ),
                          if (_notifiedCount == 0)
                            TextButton(
                              onPressed: () => _goTo(NoDonorFoundScreen(requestId: widget.requestId)),
                              child: const Text('See other ways to find blood', style: TextStyle(fontSize: 13, color: AppColors.onEmberAccent, decoration: TextDecoration.underline, decorationColor: AppColors.onEmberAccent)),
                            ),
                        ],
                        const SizedBox(height: 22),
                        Container(
                          width: double.infinity,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.05),
                            border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
                            borderRadius: BorderRadius.circular(18),
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: Column(
                            children: [
                              _stageRow('Request submitted', done: true, showDivider: true),
                              _stageRow('Waiting for a donor to accept', done: false, showSpinner: !_searchPhaseOver, showDivider: false),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(backgroundColor: AppColors.warmPageBackground, foregroundColor: AppColors.gradientEmberMid),
                        onPressed: _cancelling ? null : _keepWaitingInBackground,
                        icon: const RbIcon(RbGlyph.hourglass, size: 16),
                        label: const Text('Keep waiting in background'),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Your request stays live for donors. The Request tab updates the moment someone accepts.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 11.5, color: Colors.white.withValues(alpha: 0.5), height: 1.4),
                      ),
                      const SizedBox(height: 4),
                      TextButton(
                        onPressed: _cancelling ? null : _cancel,
                        child: Text(_cancelling ? 'Cancelling…' : 'Cancel this request', style: TextStyle(fontSize: 13, color: Colors.white.withValues(alpha: 0.55))),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _stageRow(String label, {required bool done, required bool showDivider, bool showSpinner = true}) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(border: showDivider ? Border(bottom: BorderSide(color: Colors.white.withValues(alpha: 0.06))) : null),
      child: Row(
        children: [
          if (done)
            Container(
              width: 22,
              height: 22,
              decoration: const BoxDecoration(color: Color.fromRGBO(90, 180, 110, 0.2), shape: BoxShape.circle),
              alignment: Alignment.center,
              child: const RbIcon(RbGlyph.check, size: 12, color: AppColors.onEmberSuccess),
            )
          else if (showSpinner)
            const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.onEmberAccent))
          else
            const RbIcon(RbGlyph.clock, size: 18, color: AppColors.onEmberAccent),
          const SizedBox(width: 10),
          Expanded(child: Text(label, style: TextStyle(fontSize: 13, color: Colors.white.withValues(alpha: 0.85)))),
        ],
      ),
    );
  }
}
