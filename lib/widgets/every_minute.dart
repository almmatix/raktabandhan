import 'dart:async';

import 'package:flutter/widgets.dart';

/// Builds the page again every minute and when the app comes back, so that
/// "9 min ago" doesn't stand still while nothing else changes.
mixin EveryMinute<T extends StatefulWidget> on State<T> {
  late final Timer _minute;
  late final AppLifecycleListener _back;

  @override
  void initState() {
    super.initState();
    _minute = Timer.periodic(const Duration(minutes: 1), (_) => setState(() {}));
    _back = AppLifecycleListener(onResume: () => setState(() {}));
  }

  @override
  void dispose() {
    _minute.cancel();
    _back.dispose();
    super.dispose();
  }
}
