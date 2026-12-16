// Logs this computer in on the sync server and sends its data there, without
// opening the app (over SSH): the same code as "Servidor e integrações" →
// Entrar → "Enviar para o servidor", on this install's real files. Not part of
// the suite (no _test in the name). Run with:
//
//   AUPP_SERVER=https://... AUPP_USER=luis AUPP_USERS_FILE=private/web_users.txt \
//     flutter test test/tools/server_upload.dart
//
// The password is read from AUPP_USERS_FILE (`<user>=<password>` lines). The
// vault here is a stand-in: the next time the app opens it asks to log in
// again, and finds the data already in step with the server.
import 'dart:convert';
import 'dart:io';

import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;

void main() {
  final env = Platform.environment;
  final server = env['AUPP_SERVER'];
  final user = env['AUPP_USER'];
  final usersFile = env['AUPP_USERS_FILE'];
  final home = env['HOME']!;
  final support = '$home/.local/share/app.aupp';

  test('log in and send this computer\'s data', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => switch (call.method) {
        'getApplicationDocumentsDirectory' => '$home/Documents',
        'getTemporaryDirectory' => Directory.systemTemp.path,
        _ => support,
      },
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/package_info'),
      (call) async => {
        'appName': 'AUPP',
        'packageName': 'app.aupp',
        'version': '1.15.14',
        'buildNumber': '1',
      },
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('aupp/app'),
      (call) async => null,
    );
    FlutterSecureStorage.setMockInitialValues({});

    final file = File('$support/shared_preferences.json');
    final saved = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    SharedPreferences.setMockInitialValues({
      for (final e in saved.entries)
        if (e.key.startsWith('flutter.'))
          e.key.substring(8): e.value is List
              ? (e.value as List).cast<String>()
              : e.value as Object,
    });
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Secrets.load();
    SqliteDatabase.setDatabaseForTesting(null);
    SqliteDatabase.onOpened = SpacePrefs.fill;
    SqliteDatabase.onDatabaseChanged = HybridSync.noteDatabaseWrite;

    final password = [
      for (final line in await File(usersFile!).readAsLines())
        if (line.startsWith('$user=')) line.substring(user!.length + 1),
    ].single;
    // ignore: avoid_print
    print('Espaços: ${Spaces.here}');
    final error = await HybridSync.login(
      url: server!,
      user: user!,
      password: password,
    );
    // ignore: avoid_print
    print('Login: ${error ?? 'ok'}; aguardando envio: ${HybridSync.awaitingUpload}');
    expect(error, isNull);
    if (HybridSync.awaitingUpload.isNotEmpty) {
      final sent = await HybridSync.uploadLocal();
      // ignore: avoid_print
      print('Envio: ${sent ?? 'ok'}');
      expect(sent, isNull);
    }
    // ignore: avoid_print
    print('Último evento: ${HybridSync.lastEvent.value}');

    // What the app keeps between starts, back to its file; the session's
    // token and keys were only in the stand-in vault.
    final prefs = ServiceConfig.sharedPreferences!;
    final out = <String, dynamic>{
      for (final e in saved.entries)
        if (!e.key.startsWith('flutter.')) e.key: e.value,
      for (final key in prefs.getKeys()) 'flutter.$key': prefs.get(key),
    };
    final partial = File('${file.path}.tmp');
    await partial.writeAsString(jsonEncode(out), flush: true);
    await partial.rename(file.path);
    await SqliteDatabase.closeAll();
  }, timeout: const Timeout(Duration(minutes: 5)),
      skip: server == null ? 'Needs AUPP_SERVER' : false);
}
