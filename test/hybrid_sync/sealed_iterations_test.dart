// New snapshots derive their key with 600 000 iterations and say so; the
// ones sealed before still open (made-up content).
import 'dart:convert';
import 'dart:typed_data';

import 'package:aupp/hybrid_sync/hybrid-sync-core.dart';
import 'package:flutter_test/flutter_test.dart';

SnapshotHeader header() => SnapshotHeader(
  rev: 'r1',
  chain: const [],
  device: 'Computador',
  at: DateTime.utc(2026, 12, 16),
  dbVersion: 38,
  compat: 22,
  appVersion: '1.0.0',
  payload: payloadDatabase,
);

void main() {
  final salt = Uint8List.fromList(List.generate(16, (i) => i));
  final plain = Uint8List.fromList(utf8.encode('conteúdo'));

  test('old snapshots still open', () {
    final key = deriveKey((password: 'senha antiga', salt: salt));
    final sealed = SealedSnapshot.parse(
      sealSnapshot((plain: plain, header: header(), key: key, salt: salt)),
    );
    expect(sealed.iterations, legacyIterations);
    expect(openSnapshot(sealed.openWith(key)), plain);
  });

  test('new snapshots use 600000 and say so', () {
    final key = deriveKeyIterated((
      password: 'chave nova',
      salt: salt,
      iterations: currentIterations,
    ));
    final text = sealSnapshotIterated((
      plain: plain,
      header: header(),
      key: key,
      salt: salt,
    ), currentIterations);
    expect(jsonDecode(text)['iter'], 600000);
    final sealed = SealedSnapshot.parse(text);
    expect(sealed.iterations, 600000);
    expect(openSnapshot(sealed.openWith(key)), plain);
    // The old count does not open it.
    final weak = deriveKey((password: 'chave nova', salt: salt));
    expect(() => openSnapshot(sealed.openWith(weak)), throwsA(anything));
  });

  test('a generated key has 256 bits', () {
    final a = generateSpaceKey();
    final b = generateSpaceKey();
    expect(a, matches(RegExp(r'^[A-Z2-7]{52}$')));
    expect(a, isNot(b));
  });

  test('the readable header carries nothing else', () {
    expect(header().toJson().keys.toSet(), {
      'rev',
      'chain',
      'device',
      'at',
      'dbVersion',
      'compat',
      'appVersion',
      'payload',
    });
  });

  test('an absurd iteration count is refused', () {
    final key = deriveKey((password: 'x', salt: salt));
    final json = jsonDecode(
      sealSnapshot((plain: plain, header: header(), key: key, salt: salt)),
    ) as Map<String, dynamic>;
    json['iter'] = 2000000000;
    expect(() => SealedSnapshot.parse(jsonEncode(json)), throwsFormatException);
    json['iter'] = 1000;
    expect(() => SealedSnapshot.parse(jsonEncode(json)), throwsFormatException);
  });
}
