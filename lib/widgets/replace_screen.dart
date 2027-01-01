import 'package:flutter/material.dart';

/// Puts [next] in the place of the screen of [context], wherever that sits by
/// now: a sheet opened on it closes, but a call or a chat on top stays.
void replaceScreen(BuildContext context, Widget next) {
  final navigator = Navigator.of(context);
  final mine = ModalRoute.of(context)!;
  navigator.popUntil((route) => route == mine || route is! PopupRoute);
  final route = MaterialPageRoute<void>(builder: (_) => next);
  mine.isCurrent ? navigator.pushReplacement(route) : navigator.replace(oldRoute: mine, newRoute: route);
}
