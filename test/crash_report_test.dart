import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rakta_bandhan/main.dart';

// The privacy policy: crash reports contain no names, numbers or locations.
void main() {
  test('a picture that does not load is not reported as a crash', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final before = FlutterError.onError;
    final seen = <FlutterErrorDetails>[];
    FlutterError.onError = seen.add;
    addTearDown(() => FlutterError.onError = before);
    MemoryImage(Uint8List.fromList([1, 2, 3])).resolve(ImageConfiguration.empty).addListener(ImageStreamListener((_, _) {}));
    for (var i = 0; i < 50 && seen.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    FlutterError.onError = before;
    expect(seen, isNotEmpty);
    expect(seen.where(isCrash), isEmpty);
    expect(isCrash(FlutterErrorDetails(exception: StateError('broken page'))), isTrue);
  });

  test('no web address goes into a crash report: a map picture’s says where somebody is', () {
    final sent = withoutAddresses('ClientException: Failed host lookup, uri=https://tile.example.org/17/94760/60600.png, again');
    expect(sent, isNot(contains('94760')));
    expect(sent, contains('Failed host lookup'));
  });
}
