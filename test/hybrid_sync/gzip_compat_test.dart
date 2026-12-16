// The snapshots are compressed with package:archive now (it runs in the
// browser): what the apps before sent (dart:io gzip) still opens, and the
// other way around.
import 'dart:io' show gzip;
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart' show GZipDecoder, GZipEncoder;
import 'package:flutter_test/flutter_test.dart';

void main() {
  final random = Random(7);
  final data = Uint8List.fromList([
    for (var i = 0; i < 200000; i++) i % 7 == 0 ? random.nextInt(256) : 65,
  ]);

  test('what the old app compressed opens', () {
    expect(const GZipDecoder().decodeBytes(gzip.encode(data)), data);
  });

  test('what this app compresses opens in the old one', () {
    expect(gzip.decode(const GZipEncoder().encode(data)), data);
  });
}
