import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

/// Live results in which "nothing" is an answer of the server.
///
/// A phone that starts without internet gets an empty list from its own
/// memory, and the app said "No requests near you" while there was one. An
/// answer that is [unsure] is held back; if no sure one follows within
/// [patience] the listener gets the same error as for a lost connection. The
/// list follows by itself once the server answers, and stays from then on.
Stream<T> answered<T>(Stream<T> live, bool Function(T) unsure, {Duration patience = const Duration(seconds: 3)}) {
  var sure = false;
  Timer? waiting;
  return live.transform(StreamTransformer<T, T>.fromHandlers(
    handleData: (value, sink) {
      waiting?.cancel();
      sure = sure || !unsure(value);
      if (sure) return sink.add(value);
      waiting = Timer(patience, () => sink.addError(FirebaseException(plugin: 'cloud_firestore', code: 'unavailable')));
    },
    handleError: (error, stack, sink) {
      waiting?.cancel();
      sink.addError(error, stack);
    },
    handleDone: (sink) {
      waiting?.cancel();
      sink.close();
    },
  ));
}

/// What [read] makes of one entry, or nothing if that entry is broken. Other
/// people write these, and one of them must not empty the whole list.
R? orNull<R>(R? Function() read) {
  try {
    return read();
  } catch (_) {
    return null;
  }
}

extension AnsweredQuery on Query<Map<String, dynamic>> {
  /// [snapshots] for a list on the screen, see [answered].
  Stream<QuerySnapshot<Map<String, dynamic>>> answers() =>
      answered(snapshots(includeMetadataChanges: true), (s) => s.docs.isEmpty && s.metadata.isFromCache);
}

/// Merges several live lists (one per geohash cell, or one per role) into a
/// single deduped list, once each of them has answered. One that fails doesn't
/// hide what the others have; with nothing to show, its error is passed on.
///
/// The result is a **broadcast** stream that opens its per-cell sources again
/// every time it gains its first listener. That matters: a screen that leaves
/// and comes back (the Near you / Yours tabs) listens again, and a
/// single-subscription stream throws "Bad state: Stream has already been
/// listened to" the second time, which blanked the Request tab.
Stream<List<T>> mergeCellStreams<T>({
  required Iterable<String> cells,
  required Stream<List<T>> Function(String cell) open,
  required String Function(T item) idOf,
}) {
  late final StreamController<List<T>> controller;
  final latest = <String, List<T>>{};
  final failed = <String, Object>{};
  var subs = <StreamSubscription<List<T>>>[];

  void emit() {
    if (!cells.every((c) => latest.containsKey(c) || failed.containsKey(c))) return;
    final seen = <String>{};
    final merged = <T>[];
    for (final items in latest.values) {
      for (final item in items) {
        if (seen.add(idOf(item))) merged.add(item);
      }
    }
    if (merged.isEmpty && failed.isNotEmpty) return controller.addError(failed.values.first);
    controller.add(merged);
  }

  controller = StreamController<List<T>>.broadcast(
    onListen: () {
      for (final cell in cells) {
        subs.add(open(cell).listen((items) {
          latest[cell] = items;
          failed.remove(cell);
          emit();
        }, onError: (Object error) {
          failed[cell] = error;
          emit();
        }));
      }
    },
    onCancel: () async {
      // Swap the list out before cancelling, so a listener that returns at
      // once starts from a clean slate instead of inheriting stale cells.
      final old = subs;
      subs = [];
      latest.clear();
      failed.clear();
      await Future.wait(old.map((s) => s.cancel()));
    },
  );
  return controller.stream;
}
