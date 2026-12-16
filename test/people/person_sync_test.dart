// The sync and the money, person by person (made-up people and banks).
import 'package:aupp/people/spaces.dart';
import 'package:aupp/dinzo/daily-money.dart';
import 'package:aupp/dinzo/dinzo-config.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-sync-engine.dart';
import 'package:aupp/dinzo/dinzo-taxes.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/person-sync.dart';
import 'package:aupp/people/person-wallets.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import '../helpers/test_database.dart';

DinzoTransaction tx(String id, String account, {double amount = 10}) =>
    DinzoTransaction(
      id: id,
      date: '2026-12-05',
      type: 'DEBIT',
      amount: amount,
      description: 'LOJA $id',
      accountId: account,
    );

final accounts = [
  DinzoAccount(id: 'a1', type: 'BANK', title: 'Conta', balance: 1000),
  DinzoAccount(id: 'a2', type: 'BANK', title: 'Conta', balance: 300),
  DinzoAccount(id: 'a3', type: 'CREDIT', title: 'Cartão', balance: 100),
];

void main() {
  late Person ana;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await TestDatabaseHelper.setupTestDatabase();
    ConnectionsCache.use([
      const DinzoConnection(
        id: 'c1',
        connectorName: 'Nubank',
        accountIds: ['a1'],
      ),
      const DinzoConnection(
        id: 'c2',
        connectorName: 'Nubank',
        accountIds: ['a2', 'a3'],
      ),
    ]);
    ana = await People.add('Ana');
    await People.setConnectionOwner('c2', ana.id);
  });

  test('a transaction lands in its owner\'s wallet', () async {
    final hers = await PersonWallets.ensure(ana.id);
    final mine = await PersonWallets.defaultOf(People.mainId);
    final engine = DinzoSyncEngine(
      config: DinzoConfig(startDate: DateTime(2026, 12, 1)),
      accounts: accounts,
      categories: const [],
      defaultWalletId: mine.id,
      personOf: PersonSync.personOf,
      defaultWalletOf: {ana.id: hers.id!},
    );
    final plan = engine.plan(
      transactions: [tx('t1', 'a1'), tx('t2', 'a2')],
      linkedRecords: const [],
      from: DateTime(2026, 12, 1),
      to: DateTime(2026, 12, 31),
    );
    final wallets = {
      for (final i in plan.items) i.transaction!.id: i.desired!.walletId,
    };
    expect(wallets, {'t1': mine.id, 't2': hers.id});
  });

  test('a locked install only sees its person', () async {
    await Spaces.setHere([ana.id]);
    final visible = PersonSync.visibleTransactions([
      tx('t1', 'a1'),
      tx('t2', 'a2'),
    ]);
    expect(visible.map((t) => t.id), ['t2']);
    DinzoSnapshot snapshot(String account) => DinzoSnapshot(
      title: 'x',
      value: -10,
      date: '2026-12-05',
      accountId: account,
    );
    Record linked(String account) => Record(
      -10,
      'x',
      null,
      DateTime.utc(2026, 12, 5),
      dinzoId: 'd-$account',
      dinzoSnapshot: DinzoLink(snapshot(account), snapshot(account))
          .toJsonString(),
    );
    expect(
      PersonSync.visibleRecords([linked('a1'), linked('a2')])
          .map((r) => r.dinzoId),
      ['d-a2'],
    );
    await Spaces.setHere([People.mainId, ana.id]);
    expect(PersonSync.visibleTransactions([tx('t1', 'a1')]), hasLength(1));
  });

  test('money per person', () {
    expect(
      DailyMoney.balances(accounts, const [], person: People.mainId).money,
      1000,
    );
    expect(DailyMoney.balances(accounts, const [], person: ana.id).money, 200);
    expect(DailyMoney.balances(accounts, const []).money, 1200);
  });

  test('two people with the same bank keep their positions apart', () {
    final mine = DinzoInvestment.fromJson({
      'id': 'i1',
      'asset_key': 'k',
      'name': 'CDB',
      'type': 'FIXED_INCOME',
      'balance': 50,
      'broker': 'Nubank',
      'broker_connection': 'c1',
    });
    final hers = DinzoInvestment.fromJson({
      'id': 'i2',
      'asset_key': 'k',
      'name': 'CDB',
      'type': 'FIXED_INCOME',
      'balance': 70,
      'broker': 'Nubank',
      'broker_connection': 'c2',
    });
    expect(People.ownerOfPosition(mine), People.mainId);
    expect(People.ownerOfPosition(hers), ana.id);
    expect(
      DailyMoney.positionsOf([mine, hers], ana.id).map((i) => i.raw['id']),
      ['i2'],
    );
  });

  test('adjustments never mix', () async {
    await PersonWallets.ensure(ana.id);
    final now = DateTime(2026, 12, 10);
    await DailyMoney.reconcile(0, now: now);
    await DailyMoney.reconcile(0, person: ana.id, now: now);
    await DailyMoney.reconcile(80, now: now);
    await DailyMoney.reconcile(50, person: ana.id, now: now);
    final db = (await SqliteDatabase.instance.database)!;
    final rows = await db.rawQuery(
      "SELECT dinzo_id, value, wallet_id FROM records "
      "WHERE dinzo_id LIKE 'livre:ajuste:%' ORDER BY dinzo_id",
    );
    expect(rows.map((r) => r['dinzo_id']), [
      'livre:ajuste:2026-12',
      'livre:ajuste:${ana.id}:2026-12',
    ]);
    expect(rows.map((r) => r['value']), [80, 50]);
    expect(rows[1]['wallet_id'], (await PersonWallets.toInvestOf(ana.id))!.id);
    expect(await DailyMoney.adjustedSince(), DateTime(2026, 12));
    expect(await DailyMoney.adjustedSince(person: ana.id), DateTime(2026, 12));
    expect(DailyMoney.adjustmentId(People.mainId, now), 'livre:ajuste:2026-12');
  });

  test('the first sync of a new person', () async {
    final before = await ServiceConfig.database.getWalletsBalanceAsOf(
      DateTime(2026, 12, 10),
    );
    await DailyMoney.reconcile(
      DailyMoney.balances(accounts, const [], person: ana.id).money,
      person: ana.id,
      spendable: 200,
      now: DateTime(2026, 12, 10),
    );
    final hers = await PersonWallets.defaultOf(ana.id);
    final wallets = await ServiceConfig.database.getWalletsBalanceAsOf(
      DateTime(2026, 12, 10),
    );
    double balanceOf(int? id) {
      final w = wallets.firstWhere((w) => w.id == id);
      return w.balance ?? w.initialAmount;
    }

    expect(balanceOf(hers.id), 200);
    expect(balanceOf((await PersonWallets.toInvestOf(ana.id))!.id), 0);
    for (final w in before) {
      expect(balanceOf(w.id), w.balance ?? w.initialAmount);
    }
  });

  test('money is split by person only when whose is known', () {
    DinzoInvestment position(String? connection) => DinzoInvestment.fromJson({
      'id': 'i', 'asset_key': 'k', 'name': 'CDB', 'type': 'FIXED_INCOME',
      'balance': 10, 'broker': 'Nubank',
      'broker_connection': ?connection,
    });
    expect(DailyMoney.canSplit([position('c1')]), isTrue);
    // A position whose connection is not known could be anyone's.
    expect(DailyMoney.canSplit([position(null)]), isFalse);
    ConnectionsCache.use(const []);
    expect(DailyMoney.canSplit(const []), isFalse);
  });

  test('one person: always', () async {
    await People.remove(ana.id);
    ConnectionsCache.use(const []);
    expect(DailyMoney.canSplit(const []), isTrue);
  });
}
