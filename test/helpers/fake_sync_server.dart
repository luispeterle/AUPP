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

  /// Reads answered 304: the app already had that version.
  var notModified = 0;
  late HttpServer server;
  final files = <String, (String, String)>{};
  final seen = <HttpHeaders>[];
  var counter = 0;
  String token = 'tok';
  List<String> spaces = ['eu'];

  /// Who can log in: what the password derives, the scopes and the wrapped
  /// space keys (as the Worker's USERS).
  final users = <String, ({String auth, List<String> scopes, Map<String, String> keys})>{};
  var loggedOut = 0;

  /// Names the server keeps (a backup younger than 90 days): 409 on delete.
  Set<String> keep = {};

  /// Writes as another device would: a new version. Files are kept by
  /// `<space>/<name>`, as in R2.
  void put(String name, String text, {String space = 'eu'}) =>
      files['$space/$name'] = (text, '"e${++counter}"');

  /// A space's file, or null.
  (String, String)? file(String name, {String space = 'eu'}) =>
      files['$space/$name'];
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
    if (req.method == 'POST' && req.uri.path == '/v1/login') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final user = users[body['user']];
      if (user == null || user.auth != body['auth']) {
        res.statusCode = 401;
        res.write('{"error":"denied"}');
        return res.close();
      }
      res.write(jsonEncode({
        'token': token,
        'scopes': user.scopes,
        'keys': user.keys,
        'expires': '2027-01-15T00:00:00.000Z',
      }));
      return res.close();
    }
    if (req.method == 'POST' && req.uri.path == '/v1/logout') {
      loggedOut++;
      res.statusCode = 204;
      return res.close();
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
    final space = parts[2];
    if (!spaces.contains(space)) {
      res.statusCode = 403;
      res.write('{"error":"denied"}');
      return res.close();
    }
    if (parts.length == 4 && req.method == 'GET') {
      res.write(jsonEncode({
        'files': [
          for (final key in files.keys)
            if (key.startsWith('$space/')) {'name': key.substring(space.length + 1)},
        ],
      }));
      return res.close();
    }
    final name = '$space/${Uri.decodeComponent(parts[4])}';
    switch (req.method) {
      case 'GET':
        final f = files[name];
        if (f == null) {
          res.statusCode = 404;
        } else if (req.headers.value('If-None-Match') == f.$2) {
          // As the Worker: the version the app has, nothing again.
          res.statusCode = 304;
          res.headers.set('ETag', f.$2);
          notModified++;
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
        if (keep.contains(name.substring(name.indexOf('/') + 1))) {
          res.statusCode = 409;
        } else {
          files.remove(name);
          res.statusCode = 204;
        }
    }
    await res.close();
  }
}

