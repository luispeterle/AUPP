// Measures the sync with the real server, in a throwaway folder (never this
// computer's data, never writes to the server): a new device logging in and
// pulling everything, then a sync with nothing new. Not part of the suite.
//
//   AUPP_SERVER=https://... AUPP_USER=luis AUPP_USERS_FILE=private/web_users.txt \
//     flutter test test/tools/sync_timing.dart
import 'dart:io';

import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/people/space-prefs.dart';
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

  test('sync timing', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
    final tmp = await Directory.systemTemp.createTemp('aupp_medida');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tmp.path,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/package_info'),
      (call) async => {'appName': 'AUPP', 'packageName': 'x', 'version': '1', 'buildNumber': '1'},
    );
    messenger.setMockMethodCallHandler(const MethodChannel('aupp/app'), (call) async => null);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Secrets.load();
    SqliteDatabase.setDatabaseForTesting(null);
    SqliteDatabase.onOpened = SpacePrefs.fill;
    SqliteDatabase.onDatabaseChanged = HybridSync.noteDatabaseWrite;
    final user = env['AUPP_USER']!;
    final password = [
      for (final line in await File(env['AUPP_USERS_FILE']!).readAsLines())
        if (line.startsWith('$user=')) line.substring(user.length + 1),
    ].single;

    final watch = Stopwatch()..start();
    final error = await HybridSync.login(url: server!, user: user, password: password);
    final first = watch.elapsedMilliseconds;
    expect(error, isNull);
    watch.reset();
    await HybridSync.check();
    final again = watch.elapsedMilliseconds;
    watch.reset();
    await HybridSync.check();
    final third = watch.elapsedMilliseconds;
    // ignore: avoid_print
    print('Aparelho novo (login + puxar os dois bancos): ${first} ms');
    // ignore: avoid_print
    print('Sync sem nada novo: ${again} ms, de novo: ${third} ms');
    await HybridSync.logout();
    await SqliteDatabase.closeAll();
    await tmp.delete(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 5)), skip: server == null ? 'Needs AUPP_SERVER' : false);
}
