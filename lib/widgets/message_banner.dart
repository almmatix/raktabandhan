import 'dart:async';

import 'package:flutter/material.dart';
import '../services/backend.dart';
import 'package:flutter/services.dart';

import '../theme/app_colors.dart';
import 'brand_glyph.dart';
import 'identity_disc.dart';
import 'rb_icon.dart';

/// Top-of-screen banner — the in-app stand-in for a push notification while
/// the app is open: a person's message, or a [notice] from Rakta Bandhan,
/// which has no face and can't be replied to. Slides down (220ms ease-out), leaves
/// faster than it came (160ms), dismisses itself after [_visibleFor], and a
/// flick upward dismisses it immediately. Tapping opens the conversation.
class MessageBanner {
  MessageBanner._();

  static OverlayEntry? _current;
  static const _visibleFor = Duration(seconds: 4);

  static void _drop() {
    _current?.remove();
    _current = null;
  }

  /// Before a call page opens: an old banner or bar at the bottom would cover
  /// its buttons.
  static void clearNotes(BuildContext context) {
    _drop();
    ScaffoldMessenger.of(context).clearSnackBars();
  }

  static void show(
    BuildContext context, {
    required String name,
    required String text,
    required VoidCallback onOpen,
    bool notice = false,
    String? action = 'Reply',
  }) {
    _drop();
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    HapticFeedback.lightImpact();
    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => _Banner(
        name: name,
        text: text,
        notice: notice,
        action: action,
        onOpen: onOpen,
        onGone: () {
          if (identical(_current, entry)) _current = null;
          entry.remove();
        },
      ),
    );
    _current = entry;
    overlay.insert(entry);
  }
}

class _Banner extends StatefulWidget {
  final String name;
  final String text;
  final bool notice;
  final String? action;
  final VoidCallback onOpen;
  final VoidCallback onGone;

  const _Banner({required this.name, required this.text, required this.notice, required this.action, required this.onOpen, required this.onGone});

  @override
  State<_Banner> createState() => _BannerState();
}

class _BannerState extends State<_Banner> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
    reverseDuration: const Duration(milliseconds: 160),
  );
  Timer? _timer;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    _c.forward();
    _timer = Timer(MessageBanner._visibleFor, _dismiss);
  }

  Future<void> _dismiss() async {
    if (_leaving) return;
    _leaving = true;
    _timer?.cancel();
    await _c.reverse();
    widget.onGone();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _c.dispose();
    super.dispose();
  }

  String get _initials {
    final t = widget.name.trim();
    if (t.isEmpty) return '?';
    return initialsOf(t);
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final curve = CurvedAnimation(parent: _c, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 430),
            child: AnimatedBuilder(
              animation: curve,
              builder: (context, child) => Opacity(
                opacity: curve.value,
                child: Transform.translate(offset: Offset(0, reduce ? 0 : -24 * (1 - curve.value)), child: child),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
                child: GestureDetector(
                  onTap: () {
                    _dismiss();
                    widget.onOpen();
                  },
                  onVerticalDragEnd: (d) {
                    if ((d.primaryVelocity ?? 0) < -100) _dismiss();
                  },
                  child: Material(
                    type: MaterialType.transparency,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(12, 11, 14, 11),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: AppColors.warmBorder),
                        boxShadow: const [BoxShadow(color: AppColors.shadowHero, blurRadius: 24, offset: Offset(0, 8))],
                      ),
                      child: Row(
                        children: [
                          widget.notice ? const BrandGlyph(icon: RbGlyph.bell, size: 38) : IdentityDisc(initials: _initials, size: 38),
                          const SizedBox(width: 11),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(widget.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.ink)),
                                const SizedBox(height: 1),
                                Text(widget.text, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13.5, color: AppColors.ink2, height: 1.3)),
                              ],
                            ),
                          ),
                          if (widget.action case final action?) ...[
                            const SizedBox(width: 8),
                            Text(action, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.brandRed)),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
