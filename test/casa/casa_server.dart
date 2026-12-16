// The real home server (server/casa) for the tests: built once, started on
// a free port with copies of the given databases and an invented user, and
// logged in. Sets CasaClient.instance.
import 'dart:convert';
import 'dart:io';

import 'package:aupp/casa/casa-client.dart';
import 'package:aupp/hybrid_sync/login-crypto.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/database/sqlite-migration-service.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class StartedCasa {
  StartedCasa(this.base, this.token, this.dir, this._process);

  final Uri base;
  final String token;

  /// Where the server keeps its data: `bancos/<space>.db`.
  final Directory dir;
  final Process _process;

  String fileOf(String space) => '${dir.path}/bancos/$space.db';

  Future<void> stop() async {
    await CasaClient.instance?.close();
    CasaClient.instance = null;
    _process.kill();
    await _process.exitCode;
    await dir.delete(recursive: true);
  }
}

/// A new, empty database the way the app creates one, at [path].
Future<void> createAppDatabase(String path) async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final db = await databaseFactory.openDatabase(
    path,
    options: OpenDatabaseOptions(
      version: SqliteDatabase.version,
      onCreate: SqliteMigrationService.onCreate,
    ),
  );
  await db.close();
}

/// Starts the server with a copy of each `space → database file`.
/// With [password], the user's `auth` is the one the server derives from it
/// (the login of the app); without, the fixed `abc`.
Future<StartedCasa> startCasaServer(
  Map<String, String> databases, {
  String? password,
}) async {
  final auth = password == null
      ? 'abc'
      : LoginKeys.derive('teste', password).auth;
  final build = await Process.run('cargo', [
    'build',
    '--manifest-path',
    'server/casa/Cargo.toml',
  ]);
  if (build.exitCode != 0) throw StateError('${build.stderr}');
  final dir = await Directory.systemTemp.createTemp('casa-teste');
  await Directory('${dir.path}/bancos').create();
  for (final MapEntry(key: space, value: file) in databases.entries) {
    await File(file).copy('${dir.path}/bancos/$space.db');
  }
  await File('${dir.path}/usuarios.json').writeAsString(
    jsonEncode({
      'teste': {
        'auth': sha256.convert(utf8.encode(auth)).toString(),
        'scopes': databases.keys.toList(),
      },
    }),
  );
  final socket = await ServerSocket.bind('127.0.0.1', 0);
  final port = socket.port;
  await socket.close();
  final process = await Process.start(
    'server/casa/target/debug/aupp-casa',
    [],
    environment: {
      'AUPP_DADOS': dir.path,
      'AUPP_PORTA': '$port',
      'RUST_LOG': 'warn',
    },
  );
  process.stderr.transform(utf8.decoder).listen(stderr.write);
  final base = Uri.parse('http://127.0.0.1:$port');
  http.Response? login;
  for (var i = 0; i < 50 && login == null; i++) {
    try {
      login = await http.post(
        base.replace(path: '/v1/login'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'user': 'teste', 'auth': auth, 'device': 'app'}),
      );
    } on SocketException {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
  final token = jsonDecode(login!.body)['token'] as String;
  CasaClient.instance = CasaClient(base, () => token, device: 'Teste');
  return StartedCasa(base, token, dir, process);
}
