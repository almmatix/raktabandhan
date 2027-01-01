import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Drops taps for a moment after a page, sheet or dialog opens. Without it the
/// second half of a double tap lands on whatever the first one opened: it
/// called the requester, or closed a form that had only just come up.
///
/// One for the whole app: an observer of its navigator, wrapped around it.
class TapGuard extends NavigatorObserver {
  /// A little over the longest gap Android still counts as a double tap
  /// (300 ms), from the moment the page is there to see: a slow phone may need
  /// that long only to draw it.
  static const window = Duration(milliseconds: 350);

  Timer? _timer;
  bool _drawing = false;
  bool get _closed => _drawing || (_timer?.isActive ?? false);

  void _close() {
    _drawing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _drawing = false;
      _timer?.cancel();
      _timer = Timer(window, () {});
    });
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute == null) return;
    _close();
    // Else the keyboard comes up by itself when they return to this page.
    if (route is PageRoute) FocusManager.instance.primaryFocus?.unfocus();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _close();

  Widget around(Widget child) => _TapGuard(this, child: child);
}

/// Decides at the touch itself, so nothing is rebuilt and a screen reader's
/// own "activate" is never held back.
class _TapGuard extends SingleChildRenderObjectWidget {
  final TapGuard guard;

  const _TapGuard(this.guard, {required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderTapGuard(guard);

  @override
  void updateRenderObject(BuildContext context, _RenderTapGuard renderObject) => renderObject.guard = guard;
}

class _RenderTapGuard extends RenderProxyBox {
  TapGuard guard;

  _RenderTapGuard(this.guard);

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) => guard._closed || super.hitTest(result, position: position);
}
