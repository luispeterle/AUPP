// Two devices against a real Worker (wrangler dev, never production): one
// writes a record, the other, open and listening to the notices, must have
// it in a moment. Each device is its own process, with its own throwaway
// folder. Not part of the suite (no _test in the name). Run both at once:
//
//   AUPP_SERVER=http://127.0.0.1:8799 AUPP_TOKEN=tok-ensaio AUPP_SIGNALS=<dir> \
//     AUPP_ROLE=ouve flutter test test/tools/notice_e2e.dart
//   (same with AUPP_ROLE=grava)
import 'dart:io';

import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/hybrid_sync/sync-notices.dart';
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

const password = 'senha comprida do ensaio de avisos 2026';

Future<void> insertRecord(String title) async {
  final db = (await SqliteDatabase.instance.database)!;
  await db.insert('records', {
    'datetime': DateTime.now().millisecondsSinceEpoch,
    'value': -1.0,
    'title': title,
    'category_name': 'Ensaio',
    'category_type': 0,
    'wallet_id': 1,
  });
  HybridSync.noteDatabaseWrite();
}

Future<bool> hasRecord(String title) async {
  final db = (await SqliteDatabase.instance.database)!;
  final rows = await db.query('records', where: 'title = ?', whereArgs: [title]);
  return rows.isNotEmpty;
}

Future<void> waitFor(File file) async {
  while (!await file.exists()) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  final env = Platform.environment;
  final server = env['AUPP_SERVER'];
  final role = env['AUPP_ROLE'];

  test('notice between two devices', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
    final tmp = await Directory.systemTemp.createTemp('aupp_ensaio_$role');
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
    final signals = Directory(env['AUPP_SIGNALS']!);
    final created = File('${signals.path}/criado');
    final listening = File('${signals.path}/ouvindo');
    final sentAt = File('${signals.path}/gravado');
    final done = File('${signals.path}/chegou');

    if (role == 'grava') {
      // First device: its data makes the file on the server.
      await insertRecord('primeiro');
      expect(
        await HybridSync.configureServer(url: server!, token: env['AUPP_TOKEN']!, newPassword: password),
        isNull,
      );
      await HybridSync.check();
      await created.writeAsString('ok');
      await waitFor(listening);
      final at = DateTime.now();
      await sentAt.writeAsString('${at.microsecondsSinceEpoch}');
      await insertRecord('aviso-ensaio-${env['AUPP_RUN']}');
      await waitFor(done);
      final arrived = int.parse(await done.readAsString());
      // ignore: avoid_print
      print('CHEGOU NO OUTRO APARELHO EM ${(arrived - at.microsecondsSinceEpoch) / 1000} ms');
    } else {
      await waitFor(created);
      expect(
        await HybridSync.configureServer(url: server!, token: env['AUPP_TOKEN']!, newPassword: password),
        isNull,
      );
      expect(await hasRecord('primeiro'), isTrue);
      SyncNotices.start();
      // Connected before saying so.
      await Future<void>.delayed(const Duration(seconds: 1));
      await listening.writeAsString('ok');
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      while (!await hasRecord('aviso-ensaio-${env['AUPP_RUN']}')) {
        if (DateTime.now().isAfter(deadline)) {
          await done.writeAsString('0');
          fail('Não chegou em 30 s');
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await done.writeAsString('${DateTime.now().microsecondsSinceEpoch}');
      SyncNotices.stop();
    }
    await SqliteDatabase.closeAll();
  }, timeout: const Timeout(Duration(minutes: 3)), skip: server == null ? 'Needs AUPP_SERVER' : false);
}
