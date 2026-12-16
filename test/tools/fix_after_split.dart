// One-off fix of 16/12/2026, without opening the app (over SSH): on a clean
// install of this computer, logs in, pulls both databases from the server,
// moves the records of her accounts back to her database, puts his December
// adjustment back at its value before the migration, and sends both.
// Not part of the suite (no _test in the name). Run with:
//
//   AUPP_SERVER=https://... AUPP_USER=luis AUPP_USERS_FILE=private/web_users.txt \
//   AUPP_HER=p-... AUPP_RECORDS=1,2,3 AUPP_HER_WALLET=21 \
//   AUPP_ADJUSTMENT=livre:ajuste:2026-12 AUPP_ADJUSTMENT_VALUE=670.18 \
//     flutter test test/tools/fix_after_split.dart
import 'dart:convert';
import 'dart:io';

import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/automatic-writes.dart';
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
  final home = env['HOME']!;
  final support = '$home/.local/share/app.aupp';

  test('fix the data after the split', () async {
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
    await Directory(support).create(recursive: true);
    final file = File('$support/shared_preferences.json');
    final saved = await file.exists()
        ? jsonDecode(await file.readAsString()) as Map<String, dynamic>
        : <String, dynamic>{};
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

    final user = env['AUPP_USER']!;
    final password = [
      for (final line in await File(env['AUPP_USERS_FILE']!).readAsLines())
        if (line.startsWith('$user=')) line.substring(user.length + 1),
    ].single;
    final error = await HybridSync.login(url: server!, user: user, password: password);
    // ignore: avoid_print
    print('Login: ${error ?? 'ok'}; espaços ${Spaces.here}');
    expect(error, isNull);
    // What came from the server goes in, as at the next start of the app.
    await AutomaticWrites.run(HybridSync.startup);

    final her = env['AUPP_HER']!;
    final ids = [for (final s in env['AUPP_RECORDS']!.split(',')) int.parse(s)];
    final herWallet = int.parse(env['AUPP_HER_WALLET']!);
    final now = DateTime.now().millisecondsSinceEpoch;
    final device = 'Computador (${Platform.localHostname})';
    final list = ids.join(',');

    final mine = (await Spaces.runInSpace('eu', () => SqliteDatabase.instance.database))!;
    final hers = (await Spaces.runInSpace(her, () => SqliteDatabase.instance.database))!;
    final rows = await mine.rawQuery('SELECT * FROM records WHERE id IN ($list)');
    final tags = await mine.rawQuery(
      'SELECT record_id, tag_name FROM records_tags WHERE record_id IN ($list)',
    );
    expect(rows.length, ids.length);
    final taken = await hers.rawQuery('SELECT id FROM records WHERE id IN ($list)');
    expect(taken, isEmpty);

    await hers.transaction((tx) async {
      for (final row in rows) {
        await tx.insert('records', {...row, 'wallet_id': herWallet});
        await tx.insert('change_log', {
          'at': now,
          'device': device,
          'action': 'Editou',
          'target': 'records',
          'title': row['title'],
          'before_values': jsonEncode({'wallet_id': row['wallet_id']}),
          'after_values': jsonEncode({'wallet_id': herWallet}),
        });
      }
      for (final t in tags) {
        await tx.insert('records_tags', t, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    });
    final adjustment = env['AUPP_ADJUSTMENT']!;
    final value = double.parse(env['AUPP_ADJUSTMENT_VALUE']!);
    final before = await mine.rawQuery(
      'SELECT id, value, title FROM records WHERE dinzo_id = ?',
      [adjustment],
    );
    expect(before, hasLength(1));
    await mine.transaction((tx) async {
      await tx.execute('DELETE FROM records_tags WHERE record_id IN ($list)');
      await tx.execute('DELETE FROM records WHERE id IN ($list)');
      for (final row in rows) {
        await tx.insert('change_log', {
          'at': now,
          'device': device,
          'action': 'Editou',
          'target': 'records',
          'title': row['title'],
          'before_values': jsonEncode({'wallet_id': row['wallet_id']}),
          'after_values': jsonEncode({'wallet_id': herWallet, 'espaco': her}),
        });
      }
      await tx.update('records', {'value': value}, where: 'id = ?', whereArgs: [before.single['id']]);
      await tx.insert('change_log', {
        'at': now,
        'device': device,
        'action': 'Editou',
        'target': 'records',
        'title': before.single['title'],
        'before_values': jsonEncode({'value': before.single['value']}),
        'after_values': jsonEncode({'value': value}),
      });
    });
    // Changes by hand: both go to the server now.
    for (final space in ['eu', her]) {
      await Spaces.runInSpace(space, () async => HybridSync.noteDatabaseWrite());
    }
    await HybridSync.flush();
    await HybridSync.check();
    // ignore: avoid_print
    print('Último evento: ${HybridSync.lastEvent.value}');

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
  }, timeout: const Timeout(Duration(minutes: 8)),
      skip: server == null ? 'Needs AUPP_SERVER' : false);
}
