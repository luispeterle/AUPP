// Each person has her own default wallet and wallet to invest (schema 38).
import 'dart:io';

import 'package:aupp/people/spaces.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/person-wallets.dart';
import 'package:aupp/services/database/sqlite-migration-service.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../helpers/test_database.dart';

void main() {
  late Person ana;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await TestDatabaseHelper.setupTestDatabase();
    ana = await People.add('Ana');
  });

  test('upgrades a version 37 database', () async {
    final dir = await Directory.systemTemp.createTemp('aupp_person_wallets_');
    final path = '${dir.path}/movements.db';
    final old = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 37,
        onCreate: (db, version) async {
          await SqliteMigrationService.onCreate(db, version);
          // The wallets table as version 37 had it.
          await db.execute('DROP TABLE wallets');
          await db.execute('''
            CREATE TABLE wallets (
              id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, color TEXT,
              icon INTEGER, icon_emoji TEXT, initial_amount REAL DEFAULT 0,
              is_archived INTEGER DEFAULT 0, is_default INTEGER DEFAULT 0,
              is_predefined INTEGER DEFAULT 0, sort_order INTEGER DEFAULT 0,
              kind TEXT NOT NULL DEFAULT 'normal')''');
          await db.insert('wallets', {'name': 'Conta', 'is_default': 1});
          await db.insert('wallets', {'name': 'Viagem', 'initial_amount': 50});
          await db.insert('wallets', {'name': 'Investir', 'kind': 'toInvest'});
        },
      ),
    );
    await old.close();

    final db = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 38,
        onUpgrade: SqliteMigrationService.onUpgrade,
      ),
    );
    final rows = await db.query('wallets', orderBy: 'id');
    expect(rows.map((r) => r['person']), [null, null, null]);
    expect(rows.map((r) => r['initial_amount']), [0, 50, 0]);
    await db.close();
    await dir.delete(recursive: true);
  });

  test('each person has her own default wallet', () async {
    final main = await ServiceConfig.database.getDefaultWallet();
    final first = await PersonWallets.ensure(ana.id);
    final again = await PersonWallets.ensure(ana.id);
    expect(again.id, first.id);
    expect(first.name, 'Carteira de Ana');
    expect(first.person, ana.id);
    expect(
      (await ServiceConfig.database.getDefaultWallet(person: ana.id))!.id,
      first.id,
    );
    expect((await ServiceConfig.database.getDefaultWallet())!.id, main!.id);
    expect(
      (await ServiceConfig.database.getDefaultWallet(person: People.mainId))!
          .id,
      main.id,
    );
    final wallets = await ServiceConfig.database.getAllWallets();
    expect(wallets.where((w) => w.person == ana.id), hasLength(2));
  });

  test('choosing the default wallet keeps the other person\'s', () async {
    final hers = await PersonWallets.ensure(ana.id);
    final other = await ServiceConfig.database.addWallet(Wallet('Outra'));
    await ServiceConfig.database.setDefaultWallet(other);
    expect((await ServiceConfig.database.getDefaultWallet())!.id, other);
    expect(
      (await ServiceConfig.database.getDefaultWallet(person: ana.id))!.id,
      hers.id,
    );
  });

  test('to invest per person', () async {
    final mine = await ServiceConfig.database.addWallet(
      Wallet('Para investir', kind: WalletKind.toInvest),
    );
    await PersonWallets.ensure(ana.id);
    expect((await PersonWallets.toInvestOf(People.mainId))!.id, mine);
    final hers = await PersonWallets.toInvestOf(ana.id);
    expect(hers!.name, 'Para investir de Ana');
    expect(hers.id, isNot(mine));
  });

  test('personOf', () async {
    expect(PersonWallets.personOf(Wallet('X')), People.mainId);
    expect(PersonWallets.personOf(Wallet('X', person: ana.id)), ana.id);
    await Spaces.setHere([ana.id]);
    await Spaces.runInSpace(ana.id, TestDatabaseHelper.setupTestDatabase);
    expect(PersonWallets.personOf(Wallet('X')), ana.id);
    // On an install of hers only, the wallets with no person are hers.
    expect(
      (await PersonWallets.defaultOf(ana.id)).id,
      (await ServiceConfig.database.getDefaultWallet())!.id,
    );
  });
}
