// A local stand-in for the sync server (server/sync): files per space,
// etags, 412 on a stale write, 401/403 for a wrong token.
import 'dart:convert';
import 'dart:io';

/// Same answers as server/sync: files per space, etags, 412 and 401/403.
class FakeServer {
  /// Called once before the next PUT is handled: another device writing in
  /// between.
  Future<void> Function()? beforePut;
  var requests = 0;
  late HttpServer server;
  final files = <String, (String, String)>{};
  final seen = <HttpHeaders>[];
  var counter = 0;
  String token = 'tok';
  List<String> spaces = ['eu'];

  /// Names the server keeps (a backup younger than 90 days): 409 on delete.
  Set<String> keep = {};

  /// Writes as another device would: a new version.
  void put(String name, String text) =>
      files[name] = (text, '"e${++counter}"');
  bool online = true;

  String get url => 'http://${server.address.host}:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(handle);
  }

  Future<void> handle(HttpRequest req) async {
    requests++;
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
    if (parts.length == 2 && parts[1] == 'spaces') {
      res.write(jsonEncode({'spaces': spaces}));
      return res.close();
    }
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
        final hook = beforePut;
        beforePut = null;
        if (hook != null) await hook();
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
        if (keep.contains(name)) {
          res.statusCode = 409;
        } else {
          files.remove(name);
          res.statusCode = 204;
        }
    }
    await res.close();
  }
}

