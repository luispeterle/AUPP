// The QR that sets up a device: server, its token and the space key in one
// read (made-up values).
import 'package:aupp/hybrid_sync/sync-pairing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('reads server, token and key', () {
    final p = SyncPairing.parse(
      'aupp-sync:1?u=https%3A%2F%2Fsync.example&t=tok_abc-123&k=ABCDEFGHIJKLMNOPQRSTUVWXYZ234567ABCDEFGHIJKLMNOPQRST',
    );
    expect(p!.url, 'https://sync.example');
    expect(p.token, 'tok_abc-123');
    expect(p.key, 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567ABCDEFGHIJKLMNOPQRST');
  });

  test('anything else is not a pairing', () {
    expect(SyncPairing.parse('00020126...'), isNull);
    expect(SyncPairing.parse('aupp-sync:1?u=https%3A%2F%2Fx&t=a'), isNull);
    expect(SyncPairing.parse('aupp-sync:1?u=http%3A%2F%2Fx&t=a&k=b'), isNull);
  });

  test('writes what it reads', () {
    final text = SyncPairing.encode(
      url: 'https://sync.example',
      token: 't',
      key: 'k',
    );
    final p = SyncPairing.parse(text)!;
    expect((p.url, p.token, p.key), ('https://sync.example', 't', 'k'));
  });
}
