import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter_test/flutter_test.dart';
import 'package:rakta_bandhan/services/live_merge.dart';

/// Regression guard for "Bad state: Stream has already been listened to":
/// leaving the Near you tab and coming back listens to the same stream again.
void main() {
  test('one broken entry is left out, the rest of the list stays', () {
    const entries = [{'lat': 13.0}, {'lat': 'abc'}, {'lat': 12.9}];
    expect([for (final e in entries) ?orNull(() => e['lat'] as num)], [13.0, 12.9]);
  });

  late Map<String, StreamController<List<int>>> sources;
  late int opened;

  Stream<List<int>> merged() => mergeCellStreams<int>(
        cells: const ['a', 'b'],
        idOf: (n) => '$n',
        open: (cell) {
          opened++;
          return sources.putIfAbsent(cell, () => StreamController<List<int>>.broadcast()).stream;
        },
      );

  setUp(() {
    sources = {};
    opened = 0;
  });

  test('listening again after cancelling works and reopens the sources', () async {
    final stream = merged();

    final first = <List<int>>[];
    var sub = stream.listen(first.add);
    sources['a']!.add([1, 2]);
    sources['b']!.add([]);
    await Future<void>.delayed(Duration.zero);
    expect(first.last, [1, 2]);
    await sub.cancel();

    // Same Stream object, listened to a second time (a tab switch).
    final second = <List<int>>[];
    sub = stream.listen(second.add);
    expect(opened, 4, reason: 'both cells are opened again');
    sources['a']!.add([]);
    sources['b']!.add([2, 3]);
    await Future<void>.delayed(Duration.zero);
    expect(second.last, [2, 3], reason: 'nothing stale from the first listen');
    await sub.cancel();
  });

  test('cells are merged and deduplicated by id', () async {
    final out = <List<int>>[];
    final sub = merged().listen(out.add);
    sources['a']!.add([1, 2]);
    sources['b']!.add([2, 3]);
    await Future<void>.delayed(Duration.zero);
    expect(out.last, [1, 2, 3]);
    await sub.cancel();
  });

  test('two listeners at once share one set of sources', () async {
    final stream = merged();
    final a = stream.listen((_) {});
    final b = stream.listen((_) {});
    expect(opened, 2);
    await a.cancel();
    await b.cancel();
  });

  test('a failing cell reaches the listener', () async {
    final errors = <Object>[];
    final sub = merged().listen((_) {}, onError: errors.add);
    sources['a']!.addError(StateError('permission-denied'));
    sources['b']!.add([]);
    await Future<void>.delayed(Duration.zero);
    expect(errors, hasLength(1));
    await sub.cancel();
  });

  test('nothing is said before every cell has answered', () async {
    final out = <List<int>>[];
    final sub = merged().listen(out.add);
    sources['a']!.add([]);
    await Future<void>.delayed(Duration.zero);
    expect(out, isEmpty, reason: '"No requests near you" after one of the cells would be a guess');
    sources['b']!.add([]);
    await Future<void>.delayed(Duration.zero);
    expect(out, [<int>[]]);
    await sub.cancel();
  });

  test('a failing cell does not hide what the others have, and may recover', () async {
    final out = <List<int>>[];
    final errors = <Object>[];
    final sub = merged().listen(out.add, onError: errors.add);
    sources['a']!.addError(StateError('unavailable'));
    sources['b']!.add([3]);
    await Future<void>.delayed(Duration.zero);
    expect(out, [[3]]);
    expect(errors, isEmpty);
    sources['a']!.add([1]);
    await Future<void>.delayed(Duration.zero);
    expect(out.last, unorderedEquals([1, 3]));
    await sub.cancel();
  });

  // Opened without internet, Messages, Yours and Near you said there was
  // nothing, with a critical request nearby.
  group('answered: an empty list from the phone\'s own memory', () {
    late StreamController<(List<int>, bool)> live;
    late List<List<int>> out;
    late List<Object> errors;
    late StreamSubscription<(List<int>, bool)> sub;
    const patience = Duration(milliseconds: 40);

    setUp(() {
      live = StreamController();
      out = [];
      errors = [];
      sub = answered(live.stream, (s) => s.$1.isEmpty && s.$2, patience: patience).listen((s) => out.add(s.$1), onError: errors.add);
    });
    tearDown(() => sub.cancel());

    test('is "no connection", not "nothing there"; the list follows once online', () async {
      live.add((const [], true));
      await Future<void>.delayed(patience * 3);
      expect(out, isEmpty);
      expect(errors.single, isA<FirebaseException>().having((e) => e.code, 'code', 'unavailable'));
      live.add((const [7], false));
      await Future<void>.delayed(Duration.zero);
      expect(out, [[7]]);
    });

    test('is not mentioned when the server answers in time', () async {
      live.add((const [], true));
      live.add((const [], false));
      await Future<void>.delayed(patience * 3);
      expect(errors, isEmpty);
      expect(out, [<int>[]]);
    });

    test('is believed once the server has answered: no error when the internet drops later', () async {
      live.add((const [], false));
      live.add((const [], true));
      await Future<void>.delayed(patience * 3);
      expect(errors, isEmpty);
    });

    test('is not needed when the phone remembers something', () async {
      live.add((const [1], true));
      await Future<void>.delayed(patience * 3);
      expect(out, [[1]]);
      expect(errors, isEmpty);
    });
  });
}
