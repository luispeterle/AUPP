import 'dart:convert';
import 'dart:io';

import 'package:aupp/services/backup-directory-service.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' show basename, join;
import 'package:path_provider/path_provider.dart';

/// Another device wrote first (412): read, join and send again.
class SyncConflict implements Exception {
  @override
  String toString() => 'SyncConflict';
}

/// The server answered with an error, or did not answer as expected. An
/// [IOException], like no network, so callers treat both the same.
class SyncHttpException implements IOException {
  final String message;
  SyncHttpException(this.message);
  @override
  String toString() => message;
}

/// The server refused this device's token (401/403).
class SyncDenied implements Exception {
  @override
  String toString() => 'SyncDenied';
}

/// Where the sealed snapshots and the daily backups live: a folder
/// ([FolderStore], kept in sync by Syncthing) or the sync server
/// ([CloudStore]). Only sealed text goes through it.
abstract class SyncStore {
  /// The file and its version, or null when there is none.
  Future<({String text, String? etag})?> read(String name);

  /// Writes [text]. With [ifMatch], only over that version; with [create],
  /// only if there is no file; with neither, whatever is there. Returns the
  /// new version. Throws [SyncConflict] when the condition fails.
  Future<String?> write(
    String name,
    String text, {
    String? ifMatch,
    bool create = false,
  });

  Future<List<String>> list();

  Future<void> delete(String name);
}

/// A folder: a path on desktop, a SAF tree [uri] on Android. Syncthing
/// replaces files atomically; there are no versions ([write] ignores the
/// conditions and returns null).
class FolderStore implements SyncStore {
  final String path;
  final String? uri;

  FolderStore({required this.path, this.uri});

  @override
  Future<({String text, String? etag})?> read(String name) async {
    final uri = this.uri;
    if (uri != null) {
      final dir = await getTemporaryDirectory();
      final staged = File(join(dir.path, 'hybrid_sync_read.tmp'));
      try {
        final found = await BackupDirectoryService.readBackupFile(
          uri,
          name,
          staged.path,
        );
        return found ? (text: await staged.readAsString(), etag: null) : null;
      } finally {
        if (await staged.exists()) await staged.delete();
      }
    }
    final file = File(join(path, name));
    return await file.exists()
        ? (text: await file.readAsString(), etag: null)
        : null;
  }

  @override
  Future<String?> write(
    String name,
    String text, {
    String? ifMatch,
    bool create = false,
  }) async {
    final uri = this.uri;
    if (uri != null) {
      final dir = await getTemporaryDirectory();
      final staged = File(join(dir.path, 'hybrid_sync_write.tmp'));
      await staged.writeAsString(text, flush: true);
      try {
        final ok = await BackupDirectoryService.writeBackupFile(
          uri,
          name,
          staged.path,
        );
        if (!ok) throw StateError('Could not write into the sync folder');
      } finally {
        if (await staged.exists()) await staged.delete();
      }
      return null;
    }
    final partial = File(join(path, '.$name.tmp'));
    await partial.writeAsString(text, flush: true);
    await partial.rename(join(path, name));
    return null;
  }

  @override
  Future<List<String>> list() async {
    final uri = this.uri;
    if (uri != null) {
      return [
        for (final entry in await BackupDirectoryService.listBackupFiles(uri))
          entry.name,
      ];
    }
    final dir = Directory(path);
    if (!await dir.exists()) return const [];
    return [
      await for (final entry in dir.list())
        if (entry is File) basename(entry.path),
    ];
  }

  @override
  Future<void> delete(String name) async {
    final uri = this.uri;
    if (uri != null) {
      await BackupDirectoryService.deleteBackupFile(uri, name);
    } else {
      await File(join(path, name)).delete();
    }
  }
}

/// The sync server (server/sync): files of one [space], read and written
/// with this device's [token]. Every write is conditional, so a device that
/// read an old version never overwrites a newer one. Over `package:http`,
/// which works on a device and in the browser.
class CloudStore implements SyncStore {
  final String baseUrl;
  final String token;
  final String space;
  final String? accessId;
  final String? accessSecret;
  final http.Client _client;

  static const _connectTimeout = Duration(seconds: 20);
  static const _timeout = Duration(seconds: 60);

  /// The version of each file last read or written here: the same device
  /// rewrites the same backup all day without reading it first.
  final Map<String, String> _etags = {};

  /// The text of each file read here, with its version in [_etags]: a read
  /// of the same version gets 304 and nothing comes again.
  final Map<String, String> _texts = {};

  CloudStore(
    String baseUrl,
    this.token,
    this.space, {
    this.accessId,
    this.accessSecret,
    http.Client? client,
  }) : baseUrl = baseUrl.replaceAll(RegExp(r'/+$'), ''),
       _client = client ?? http.Client();

  Uri _uri([String? name]) => Uri.parse(
    '$baseUrl/v1/s/$space/files${name == null ? '' : '/${Uri.encodeComponent(name)}'}',
  );

  Future<http.Response> _send(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    String? body,
  }) async {
    final request = http.Request(method, uri)
      ..headers['Authorization'] = 'Bearer $token'
      ..headers.addAll(headers);
    if (accessId != null && accessSecret != null) {
      request.headers['CF-Access-Client-Id'] = accessId!;
      request.headers['CF-Access-Client-Secret'] = accessSecret!;
    }
    if (body != null) {
      request.headers['Content-Type'] = 'application/octet-stream';
      request.bodyBytes = utf8.encode(body);
    }
    final http.Response response;
    try {
      final streamed = await _client.send(request).timeout(_connectTimeout);
      response = await http.Response.fromStream(streamed).timeout(_timeout);
    } on http.ClientException catch (e) {
      // No network, a dropped connection: an IOException, as before.
      throw SyncHttpException('Sem conexão: ${e.message}');
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw SyncDenied();
    }
    return response;
  }

  @override
  Future<({String text, String? etag})?> read(String name) async {
    final known = _texts.containsKey(name) ? _etags[name] : null;
    final res = await _send(
      'GET',
      _uri(name),
      headers: {if (known != null) 'If-None-Match': known},
    );
    if (res.statusCode == 304 && known != null) {
      return (text: _texts[name]!, etag: known);
    }
    if (res.statusCode == 404) {
      _texts.remove(name);
      return null;
    }
    if (res.statusCode != 200) {
      throw SyncHttpException('Servidor respondeu ${res.statusCode}');
    }
    final etag = res.headers['etag'];
    final text = utf8.decode(res.bodyBytes);
    if (etag != null) {
      _etags[name] = etag;
      _texts[name] = text;
    }
    return (text: text, etag: etag);
  }

  @override
  Future<String?> write(
    String name,
    String text, {
    String? ifMatch,
    bool create = false,
  }) async {
    if (ifMatch == null && !create) {
      // Whatever is there (a daily backup): over the version known here, or
      // create it; read it only when that was not the one there.
      final known = _etags[name];
      try {
        return await write(name, text, ifMatch: known, create: known == null);
      } on SyncConflict {
        final current = await read(name);
        return write(name, text, ifMatch: current?.etag, create: current == null);
      }
    }
    final res = await _send(
      'PUT',
      _uri(name),
      headers: {if (ifMatch != null) 'If-Match': ifMatch else 'If-None-Match': '*'},
      body: text,
    );
    if (res.statusCode == 412) throw SyncConflict();
    if (res.statusCode != 200) {
      throw SyncHttpException('Servidor respondeu ${res.statusCode}');
    }
    final etag = res.headers['etag'];
    if (etag != null) _etags[name] = etag;
    // What was sent is what that version holds; without a version, read
    // it again next time.
    if (etag != null && _texts.containsKey(name)) {
      _texts[name] = text;
    } else {
      _texts.remove(name);
    }
    return etag;
  }

  @override
  Future<List<String>> list() async {
    final res = await _send('GET', _uri());
    if (res.statusCode != 200) {
      throw SyncHttpException('Servidor respondeu ${res.statusCode}');
    }
    final json = jsonDecode(utf8.decode(res.bodyBytes)) as Map;
    return [
      for (final f in (json['files'] as List? ?? const []))
        if (f is Map && f['name'] is String) f['name'] as String,
    ];
  }

  /// A backup the server keeps (409, younger than 90 days) stays there.
  @override
  Future<void> delete(String name) async {
    await _send('DELETE', _uri(name));
    _etags.remove(name);
    _texts.remove(name);
  }

  /// The spaces this device's token may use.
  static Future<List<String>> spaces(
    String baseUrl,
    String token, {
    http.Client? client,
  }) async {
    final store = CloudStore(baseUrl, token, '_', client: client);
    try {
      final res = await store._send(
        'GET',
        Uri.parse('${store.baseUrl}/v1/spaces'),
      );
      final json = jsonDecode(utf8.decode(res.bodyBytes)) as Map;
      return [
        for (final s in (json['spaces'] as List? ?? const []))
          if (s is String) s,
      ];
    } finally {
      store.close();
    }
  }

  void close() => _client.close();
}
