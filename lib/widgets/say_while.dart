import 'package:flutter/material.dart';

import '../services/backend.dart';

/// For something sent from a sheet that has closed: says at once that it is on
/// its way, then how it went. Without internet a phone needs ten seconds to be
/// sure of that. True when it went through; [done] is then said, if given.
Future<bool> sayWhile(BuildContext context, String busy, Future<void> Function() send, {String? done, required String failed}) async {
  final messenger = ScaffoldMessenger.of(context);
  void say(String text, {Duration duration = const Duration(seconds: 4)}) {
    messenger.clearSnackBars();
    messenger.showSnackBar(SnackBar(content: Text(text), duration: duration));
  }

  say(busy, duration: const Duration(seconds: 30));
  try {
    await send();
  } catch (e) {
    say(Backend.actionError(e, failed));
    return false;
  }
  done == null ? messenger.clearSnackBars() : say(done);
  return true;
}
