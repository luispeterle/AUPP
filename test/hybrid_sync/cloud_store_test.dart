// The sync server as the app sees it: reads with an etag, conditional
// writes, and refusals as exceptions (a local stand-in for the Worker).
import 'package:aupp/hybrid_sync/sync-store.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_sync_server.dart';

void main() {
  late FakeServer fake;
  late CloudStore store;

  setUp(() async {
    fake = FakeServer();
    await fake.start();
    store = CloudStore(fake.url, 'tok', 'eu');
  });

  tearDown(() => fake.server.close(force: true));

  test('missing is null; reads text and etag', () async {
    expect(await store.read('a.enc'), isNull);
    final etag = await store.write('a.enc', 'um', create: true);
    final read = await store.read('a.enc');
    expect(read!.text, 'um');
    expect(read.etag, etag);
  });

  test('create sends If-None-Match *, write sends If-Match', () async {
    final first = await store.write('a.enc', 'um', create: true);
    expect(fake.seen.last.value('if-none-match'), '*');
    await store.write('a.enc', 'dois', ifMatch: first);
    expect(fake.seen.last.value('if-match'), first);
    expect((await store.read('a.enc'))!.text, 'dois');
  });

  test('a stale etag is SyncConflict', () async {
    final first = await store.write('a.enc', 'um', create: true);
    await store.write('a.enc', 'dois', ifMatch: first);
    expect(
      () => store.write('a.enc', 'três', ifMatch: first),
      throwsA(isA<SyncConflict>()),
    );
    expect(
      () => store.write('a.enc', 'de novo', create: true),
      throwsA(isA<SyncConflict>()),
    );
  });

  test('401 and 403 are SyncDenied', () async {
    expect(
      () => CloudStore(fake.url, 'errado', 'eu').read('a.enc'),
      throwsA(isA<SyncDenied>()),
    );
    expect(
      () => CloudStore(fake.url, 'outro', 'eu').list(),
      throwsA(isA<SyncDenied>()),
    );
  });

  test('lists names and deletes', () async {
    await store.write('a.enc', '1', create: true);
    await store.write('b.enc', '2', create: true);
    expect((await store.list()).toSet(), {'a.enc', 'b.enc'});
    await store.delete('a.enc');
    expect(await store.list(), ['b.enc']);
  });

  test('a write without a condition overwrites (backups)', () async {
    await store.write('backup.enc', '1', create: true);
    await store.write('backup.enc', '2');
    expect((await store.read('backup.enc'))!.text, '2');
  });

  test('sends the token, never a key', () async {
    await store.read('a.enc');
    expect(fake.seen.last.value('authorization'), 'Bearer tok');
  });

  test('rewriting the same backup needs no read', () async {
    await store.write('backup.enc', '1');
    final before = fake.seen.length;
    await store.write('backup.enc', '2');
    final methods = fake.seen.sublist(before);
    expect(methods, hasLength(1));
    expect(methods.single.value('if-match'), isNotNull);
    expect((await store.read('backup.enc'))!.text, '2');
  });

  test('a kept backup is left as it is', () async {
    fake.keep = {'velho.enc'};
    await store.write('velho.enc', '1', create: true);
    await store.delete('velho.enc');
    expect(fake.files.containsKey('velho.enc'), isTrue);
  });
}
