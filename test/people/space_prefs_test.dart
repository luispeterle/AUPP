// What is the person's own (lots typed by hand, the Extrato's wallets, the
// paper money wallet, the budget plan) lives in her database (made-up data).
import 'dart:io';

import 'package:aupp/investments/asset-lots.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/database/sqlite-migration-service.dart';
import 'package:aupp/services/preferences-backup-service.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../helpers/test_database.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Spaces.setHere(['eu', 'p-12345678']);
    for (final space in Spaces.here) {
      await Spaces.runInSpace(space, () async {
        await TestDatabaseHelper.setupTestDatabase();
        await SpacePrefs.load();
      });
    }
  });

  test('upgrades 38 to 39 moving the values into the database', () async {
    final dir = await Directory.systemTemp.createTemp('space_prefs_');
    final path = '${dir.path}/movements.db';
    final old = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 38,
        onCreate: (db, version) async {
          await SqliteMigrationService.onCreate(db, version);
          await db.execute('DROP TABLE space_prefs');
        },
      ),
    );
    await old.close();
    await ServiceConfig.sharedPreferences!.setString(
      PreferencesKeys.budgetPlan,
      '{"x":1}',
    );
    await ServiceConfig.sharedPreferences!.setStringList(
      PreferencesKeys.totalWallets,
      ['Conta', 'Papel'],
    );
    final db = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 39,
        onUpgrade: SqliteMigrationService.onUpgrade,
      ),
    );
    final rows = {
      for (final r in await db.query('space_prefs'))
        r['key'] as String: r['value'] as String?,
    };
    expect(rows[PreferencesKeys.budgetPlan], '{"x":1}');
    expect(rows[PreferencesKeys.totalWallets], '["Conta","Papel"]');
    expect(
      ServiceConfig.sharedPreferences!.getString(PreferencesKeys.budgetPlan),
      isNull,
    );
    await db.close();
    await dir.delete(recursive: true);
  });

  test('each space has its own lots', () async {
    await Spaces.runInSpace('eu', () async {
      await AssetLots.save('BTC', [
        AssetLot(day: DateTime(2026, 1, 5), quantity: 0.01, cost: 500),
      ]);
    });
    await Spaces.runInSpace('p-12345678', () async {
      expect(AssetLots.all, isEmpty);
      await AssetLots.save('XMR', [
        AssetLot(day: DateTime(2026, 2, 1), quantity: 1, cost: 900),
      ]);
    });
    await Spaces.runInSpace('eu', () async {
      expect(AssetLots.all.keys, ['BTC']);
    });
  });

  test('a cleared value stays cleared', () async {
    await SpacePrefs.setString(PreferencesKeys.cashWallet, 'Papel');
    await SpacePrefs.setString(PreferencesKeys.cashWallet, null);
    expect(SpacePrefs.getString(PreferencesKeys.cashWallet), isNull);
    await SpacePrefs.load();
    expect(SpacePrefs.getString(PreferencesKeys.cashWallet), isNull);
  });

  test('not in the synced preferences, but in the JSON backup', () async {
    await SpacePrefs.setString(PreferencesKeys.cashWallet, 'Papel');
    final synced = PreferencesBackupService.exportPreferences(
      ServiceConfig.sharedPreferences!,
    );
    expect(synced.containsKey(PreferencesKeys.cashWallet), isFalse);
    final backup = PreferencesBackupService.exportPreferences(
      ServiceConfig.sharedPreferences!,
      withSpace: true,
    );
    expect(backup[PreferencesKeys.cashWallet], 'Papel');
  });
}
