// Marking a connection as someone else's, and taking that person out, leave
// the numbers right (made-up people and banks).
import 'package:aupp/dinzo/daily-money.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-sync-engine.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/people/owner-change.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/person-wallets.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import '../helpers/test_database.dart';

void main() {
  final now = DateTime(2026, 12, 10);
  final accounts = [
    DinzoAccount(id: 'a1', type: 'BANK', title: 'Conta', balance: 1000),
    DinzoAccount(id: 'a2', type: 'BANK', title: 'Conta', balance: 300),
  ];

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
  });

  Future<void> linked(String id, String account, int wallet, double value) {
    final snapshot = DinzoSnapshot(
      title: id,
      value: value,
      date: '2026-12-05',
      walletId: wallet,
      accountId: account,
    );
    return ServiceConfig.database.addRecord(
      Record(
        value,
        id,
        null,
        DateTime.utc(2026, 12, 5, 12),
        walletId: wallet,
        dinzoId: id,
        dinzoSnapshot: DinzoLink(snapshot, snapshot).toJsonString(),
      ),
    );
  }

  Future<Map<String, double>> balances() async => {
    for (final w in await ServiceConfig.database.getWalletsBalanceAsOf(now))
      w.name: w.balance ?? w.initialAmount,
  };

  late int mine;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await TestDatabaseHelper.setupTestDatabase();
    ConnectionsCache.use([
      const DinzoConnection(id: 'c1', accountIds: ['a1']),
      const DinzoConnection(id: 'c2', accountIds: ['a2']),
    ]);
    mine = (await ServiceConfig.database.getDefaultWallet())!.id!;
    await ServiceConfig.database.addWallet(
      Wallet(Wallet.toInvestName, kind: WalletKind.toInvest),
    );
    await linked('salario', 'a1', mine, 1200);
    await linked('mercado', 'a2', mine, -100);
    // Everything was the main person's: her money is the two accounts.
    await DailyMoney.reconcile(1300, now: now);
  });

  test('her wallets start at her accounts', () async {
    final ana = await People.add('Ana');
    final moved = await OwnerChange.connection(
      'c2',
      ana.id,
      accounts: accounts,
      now: now,
    );
    expect(moved, 1);
    final hers = await PersonWallets.defaultOf(ana.id);
    final after = await balances();
    expect(after[hers.name], 300);
    expect(after['Para investir de Ana'], 0);
    final db = (await SqliteDatabase.instance.database)!;
    final adjustments = await db.rawQuery(
      "SELECT dinzo_id FROM records WHERE dinzo_id LIKE 'livre:ajuste:p-%'",
    );
    expect(adjustments, isEmpty);
  });

  test('back to the main person and out: as it was', () async {
    final before = await balances();
    final ana = await People.add('Ana');
    await OwnerChange.connection('c2', ana.id, accounts: accounts, now: now);
    await OwnerChange.connection(
      'c2',
      People.mainId,
      accounts: accounts,
      now: now,
    );
    await OwnerChange.removePerson(ana.id, accounts: accounts, now: now);
    expect(People.all.map((p) => p.id), [People.mainId]);
    expect(await balances(), before);
    final db = (await SqliteDatabase.instance.database)!;
    expect(
      await db.rawQuery("SELECT 1 FROM wallets WHERE person IS NOT NULL"),
      isEmpty,
    );
  });

  test('taking a person out gives her records back first', () async {
    final before = await balances();
    final ana = await People.add('Ana');
    await OwnerChange.connection('c2', ana.id, accounts: accounts, now: now);
    await OwnerChange.removePerson(ana.id, accounts: accounts, now: now);
    expect(await balances(), before);
  });

  test('the giver\'s default wallet drops by the connection\'s money', () async {
    final before = await balances();
    final ana = await People.add('Ana');
    await OwnerChange.connection('c2', ana.id, accounts: accounts, now: now);
    final after = await balances();
    // a2 had 300: that much leaves the main default wallet, and nothing
    // goes through his adjustment.
    expect(after['Conta corrente'], closeTo(before['Conta corrente']! - 300, 0.001));
    expect(after[Wallet.toInvestName], closeTo(before[Wallet.toInvestName]!, 0.001));
  });

  test('the install lock is chosen only before any data', () async {
    final ana = await People.add('Ana');
    // setUp brought records from the Dinzo: the lock is fixed.
    expect(await OwnerChange.canChangeLock(), isFalse);
    await expectLater(OwnerChange.setLock(ana.id), throwsStateError);
    expect(People.locked, isNull);
    final before = await balances();
    expect(await balances(), before);
  });

  test('a fresh install can be locked, and unlocked', () async {
    await TestDatabaseHelper.setupTestDatabase();
    final ana = await People.add('Ana');
    expect(await OwnerChange.canChangeLock(), isTrue);
    await OwnerChange.setLock(ana.id);
    expect(People.locked, ana.id);
    await OwnerChange.setLock(null);
    expect(People.locked, isNull);
  });
}
