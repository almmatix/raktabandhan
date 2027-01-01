// ignore_for_file: avoid_print
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:image_picker/image_picker.dart';

/// The phone's camera or gallery. Null when they chose nothing, or when it
/// couldn't be opened (no camera app, or switched off): that is then said here.
Future<XFile?> pickPhoto(BuildContext context, ImageSource source, {double? maxWidth, double? maxHeight, int? imageQuality}) async {
  try {
    return await ImagePicker().pickImage(source: source, maxWidth: maxWidth, maxHeight: maxHeight, imageQuality: imageQuality);
  } catch (e) {
    String now() => 'life=${SchedulerBinding.instance.lifecycleState} frames=${SchedulerBinding.instance.framesEnabled} scheduled=${SchedulerBinding.instance.hasScheduledFrame} a11y=${WidgetsBinding.instance.platformDispatcher.accessibilityFeatures}';
    print('DIAG caught $e mounted=${context.mounted} ${now()}');
    if (!context.mounted) return null;
    var n = 0;
    Timer.periodic(const Duration(milliseconds: 500), (t) {
      print('DIAG tick ${n++} ${now()}');
      if (n > 9) t.cancel();
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: _Diag(source == ImageSource.camera ? 'Couldn’t open the camera. Choose a photo from the gallery instead.' : 'Couldn’t open your photos. Please try again.'),
    )).closed.then((r) => print('DIAG closed $r'));
    return null;
  }
}

class _Diag extends StatelessWidget {
  final String text;
  const _Diag(this.text);
  @override
  Widget build(BuildContext context) {
    print('DIAG built route=${ModalRoute.of(context)?.settings} current=${ModalRoute.of(context)?.isCurrent} a11yNav=${MediaQuery.accessibleNavigationOf(context)}');
    return Text(text);
  }
}
