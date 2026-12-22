// The real home server (server/api) for the tests: built once, started on
// a free port with copies of the given databases and an invented user, and
// logged in. Sets ApiClient.instance.
import 'dart:convert';
import 'dart:io';

import 'package:aupp/api/api-client.dart';
import 'package:aupp/api/login-crypto.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class StartedApi {
  StartedApi._(this.dir, this._password, this._process, this.base, this.token);

  Uri base;
  String token;

  /// Where the server keeps its data: `bancos/<space>.db`.
  final Directory dir;
  final String _password;
  Process _process;

  String fileOf(String space) => '${dir.path}/bancos/$space.db';

  /// The spaces it serves.
  Set<String> get spaces => {
    for (final f in Directory('${dir.path}/bancos').listSync())
      if (f.path.endsWith('.db')) f.uri.pathSegments.last.replaceAll('.db', ''),
  };

  /// A new, empty [space] for `teste`: the server opens its databases when
  /// it starts, so it starts again with the same data.
  Future<void> addSpace(String space) async {
    _process.kill();
    await _process.exitCode;
    await createAppDatabase(fileOf(space));
    final file = File('${dir.path}/usuarios.json');
    final users = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    (users['teste']['scopes'] as List).add(space);
    await file.writeAsString(jsonEncode(users));
    final (process, base, token) = await _launch(dir, _password);
    _process = process;
    this.base = base;
    this.token = token;
  }

  /// Runs [work] logged in as the owner of [space] (each person writes only
  /// in her own space; `teste` owns the first one).
  Future<T> asOwnerOf<T>(String space, Future<T> Function() work) async {
    final user = 'dono-$space';
    final file = File('${dir.path}/usuarios.json');
    final users = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    if (!users.containsKey(user)) {
      users[user] = {
        'auth': authHash(user, 'abc'),
        'scopes': [space],
      };
      await file.writeAsString(jsonEncode(users));
    }
    final token = await _login(base, user, 'abc');
    final saved = ApiClient.instance;
    ApiClient.instance = ApiClient(base, () => token, device: 'Teste');
    try {
      return await work();
    } finally {
      await ApiClient.instance?.close();
      ApiClient.instance = saved;
    }
  }

  Future<void> stop() async {
    await ApiClient.instance?.close();
    ApiClient.instance = null;
    _process.kill();
    await _process.exitCode;
    await dir.delete(recursive: true);
  }
}

/// The schema version the server knows (`bancos::VERSAO`).
int get schemaVersion => int.parse(
  RegExp(r'pub const VERSAO: i64 = (\d+);')
      .firstMatch(File('server/api/src/bancos.rs').readAsStringSync())![1]!,
);

/// A new, empty database of the server's schema at [path]; the server adds
/// what every space has when it opens it.
Future<void> createAppDatabase(String path) async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final schema = File('server/api/tests/esquema_v$schemaVersion.sql')
      .readAsStringSync();
  final db = await databaseFactory.openDatabase(path);
  await db.execute(schema);
  await db.execute('PRAGMA user_version = $schemaVersion');
  await db.close();
}

final _hashes = <String, String>{};

/// What `usuarios.json` keeps for [user] with [password] (the PBKDF2 is
/// slow: once per pair).
String authHash(String user, String password) => _hashes.putIfAbsent(
  '$user\n$password',
  () => sha256.convert(utf8.encode(LoginKeys.auth(user, password))).toString(),
);

/// Starts the server with a copy of each `space → database file`, the user
/// `teste` with [password] and [otherUsers] (each with the password `abc`
/// unless it says its `auth`).
Future<StartedApi> startApiServer(
  Map<String, String> databases, {
  String password = 'abc',
  Map<String, Map<String, Object?>> otherUsers = const {},
  List<String> moreScopes = const [],
}) async {
  final dir = await Directory.systemTemp.createTemp('api-teste');
  await Directory('${dir.path}/bancos').create();
  for (final MapEntry(key: space, value: file) in databases.entries) {
    await File(file).copy('${dir.path}/bancos/$space.db');
  }
  await File('${dir.path}/usuarios.json').writeAsString(
    jsonEncode({
      'teste': {
        'auth': authHash('teste', password),
        'scopes': [...databases.keys, ...moreScopes],
      },
      for (final MapEntry(key: user, value: entry) in otherUsers.entries)
        user: {'auth': authHash(user, 'abc'), ...entry},
    }),
  );
  final (process, base, token) = await _launch(dir, password);
  return StartedApi._(dir, password, process, base, token);
}

var _built = false;

/// Starts the server on [dir] and logs `teste` in; sets ApiClient.instance.
Future<(Process, Uri, String)> _launch(Directory dir, String password) async {
  // The test binding answers every request with 400: this one is real.
  HttpOverrides.global = null;
  if (!_built) {
    final build = await Process.run('cargo', [
      'build',
      '--manifest-path',
      'server/api/Cargo.toml',
    ]);
    if (build.exitCode != 0) throw StateError('${build.stderr}');
    _built = true;
  }
  final socket = await ServerSocket.bind('127.0.0.1', 0);
  final port = socket.port;
  await socket.close();
  final process = await Process.start(
    'server/api/target/debug/aupp-api',
    [],
    environment: {
      'AUPP_DADOS': dir.path,
      // No real keys: the scheduler never spends the Dinzo's quota here.
      'AUPP_SEGREDOS': '${dir.path}/segredos',
      'AUPP_PORTA': '$port',
      'RUST_LOG': 'warn',
    },
  );
  process.stderr.transform(utf8.decoder).listen(stderr.write);
  final base = Uri.parse('http://127.0.0.1:$port');
  final token = await _login(base, 'teste', password);
  await ApiClient.instance?.close();
  ApiClient.instance = ApiClient(base, () => token, device: 'Teste');
  return (process, base, token);
}

/// Logs [user] in, waiting for the server to answer; its token.
Future<String> _login(Uri base, String user, String password) async {
  http.Response? login;
  for (var i = 0; i < 50 && login == null; i++) {
    try {
      login = await http.post(
        base.replace(path: '/v1/login'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'user': user, 'password': password, 'device': 'app'}),
      );
    } on SocketException {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
  return jsonDecode(login!.body)['token'] as String;
}
