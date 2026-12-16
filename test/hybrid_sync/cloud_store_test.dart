// The sync server as the app sees it: reads with an etag, conditional
// writes, and refusals as exceptions (a local stand-in for the Worker).
import 'dart:convert';
import 'dart:io';

import 'package:aupp/hybrid_sync/sync-store.dart';
import 'package:flutter_test/flutter_test.dart';

/// Same answers as server/sync: files per space, etags, 412 and 401/403.
class FakeServer {
  late HttpServer server;
  final files = <String, (String, String)>{};
  final seen = <HttpHeaders>[];
  var counter = 0;
  String token = 'tok';
  bool online = true;

  String get url => 'http://${server.address.host}:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(handle);
  }

  Future<void> handle(HttpRequest req) async {
    seen.add(req.headers);
    final res = req.response;
    if (!online) {
      await res.detachSocket().then((s) => s.destroy());
      return;
    }
    final auth = req.headers.value('authorization');
    if (auth != 'Bearer $token') {
      res.statusCode = auth == 'Bearer outro' ? 403 : 401;
      res.write('{"error":"denied"}');
      return res.close();
    }
    final parts = req.uri.pathSegments;
    if (parts.length == 4 && req.method == 'GET') {
      res.write(jsonEncode({
        'files': [
          for (final name in files.keys) {'name': name},
        ],
      }));
      return res.close();
    }
    final name = Uri.decodeComponent(parts[4]);
    switch (req.method) {
      case 'GET':
        final f = files[name];
        if (f == null) {
          res.statusCode = 404;
        } else {
          res.headers.set('ETag', f.$2);
          res.write(f.$1);
        }
      case 'PUT':
        final body = await utf8.decoder.bind(req).join();
        final ifMatch = req.headers.value('if-match');
        final ifNone = req.headers.value('if-none-match');
        final current = files[name];
        final ok = ifMatch != null
            ? current?.$2 == ifMatch
            : ifNone == '*' && current == null;
        if (!ok) {
          res.statusCode = ifMatch == null && ifNone == null ? 428 : 412;
        } else {
          final etag = '"e${++counter}"';
          files[name] = (body, etag);
          res.headers.set('ETag', etag);
          res.write(jsonEncode({'etag': etag}));
        }
      case 'DELETE':
        files.remove(name);
        res.statusCode = 204;
    }
    await res.close();
  }
}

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
}
