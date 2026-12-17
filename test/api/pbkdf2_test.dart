// PBKDF2-HMAC-SHA256 of our own (the library one took 10 s for 600k rounds):
// the same bytes as the standard and as before, so every file still opens.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:aupp/api/pbkdf2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';

String hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Uint8List library(Uint8List password, Uint8List salt, int rounds, int length) =>
    (PBKDF2KeyDerivator(
      HMac(SHA256Digest(), 64),
    )..init(Pbkdf2Parameters(salt, rounds, length))).process(password);

void main() {
  final p = Uint8List.fromList(utf8.encode('password'));
  final s = Uint8List.fromList(utf8.encode('salt'));

  test('the standard vectors', () {
    expect(
      hex(pbkdf2Sha256(p, s, 1, 32)),
      '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b',
    );
    expect(
      hex(pbkdf2Sha256(p, s, 2, 32)),
      'ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43',
    );
    expect(
      hex(pbkdf2Sha256(p, s, 4096, 32)),
      'c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a',
    );
  });

  test('the same bytes as the library, for any password and salt', () {
    final random = Random(3);
    Uint8List bytes(int n) =>
        Uint8List.fromList(List.generate(n, (_) => random.nextInt(256)));
    for (final length in [0, 1, 31, 64, 65, 100]) {
      final password = bytes(length);
      final salt = bytes(16 + length % 7);
      expect(
        pbkdf2Sha256(password, salt, 1000, 32),
        library(password, salt, 1000, 32),
      );
    }
    expect(pbkdf2Sha256(p, s, 10, 64), library(p, s, 10, 64));
  });

  test('600 thousand rounds in a few seconds at most', () {
    final watch = Stopwatch()..start();
    pbkdf2Sha256(p, s, 600000, 32);
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });
}
