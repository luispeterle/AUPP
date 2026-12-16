// Changing a connection's owner takes its records along, and back (made-up
// people and banks).
import 'package:aupp/dinzo/dinzo-config.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-sync-engine.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/person-sync.dart';
import 'package:aupp/people/person-wallets.dart';
import 'package:aupp/people/reassign.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import '../helpers/test_database.dart';

void main() {
  late Person ana;
  late int mine;
  late int trip;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
  });

  Future<int> linked(String id, String account, int wallet) async {
    final snapshot = DinzoSnapshot(
      title: 'Loja $id',
      value: -10,
      date: '2026-12-05',
      walletId: wallet,
      accountId: account,
    );
    return ServiceConfig.database.addRecord(
      Record(
        -10,
        'Loja $id',
        null,
        DateTime.utc(2026, 12, 5, 12),
        walletId: wallet,
        dinzoId: id,
        dinzoSnapshot: DinzoLink(snapshot, snapshot).toJsonString(),
      ),
    );
  }

  Future<Map<String, int?>> walletsByDinzoId() async {
    final db = (await SqliteDatabase.instance.database)!;
    return {
      for (final r in await db.query('records', orderBy: 'dinzo_id'))
        if (r['dinzo_id'] != null) r['dinzo_id'] as String: r['wallet_id'] as int?,
    };
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await TestDatabaseHelper.setupTestDatabase();
    ConnectionsCache.use([
      const DinzoConnection(id: 'c1', accountIds: ['a1']),
      const DinzoConnection(id: 'c2', accountIds: ['a2']),
    ]);
    ana = await People.add('Ana');
    mine = (await ServiceConfig.database.getDefaultWallet())!.id!;
    trip = await ServiceConfig.database.addWallet(Wallet('Caixinha Viagem'));
    await linked('t1', 'a2', mine);
    await linked('t2', 'a2', mine);
    await linked('t3', 'a2', trip);
    await linked('t4', 'a1', mine);
  });

  test('moves what the sync put there and keeps what you moved', () async {
    await People.setConnectionOwner('c2', ana.id);
    final moved = await reassignOwners();
    final hers = (await PersonWallets.defaultOf(ana.id)).id;
    expect(moved, 2);
    expect(await walletsByDinzoId(), {
      't1': hers,
      't2': hers,
      't3': trip,
      't4': mine,
    });
    final db = (await SqliteDatabase.instance.database)!;
    final row = (await db.query(
      'records',
      where: 'dinzo_id = ?',
      whereArgs: ['t1'],
    )).single;
    final link = DinzoLink.fromJsonString(row['dinzo_snapshot'] as String)!;
    expect(link.applied.walletId, hers);
    expect(link.source.walletId, hers);
    final log = await db.query(
      'change_log',
      where: "target = 'records' AND action = 'Editou'",
    );
    expect(log, hasLength(2));
  });

  test('back and forth leaves it as it was', () async {
    final before = await walletsByDinzoId();
    await People.setConnectionOwner('c2', ana.id);
    await reassignOwners();
    await People.setConnectionOwner('c2', People.mainId);
    expect(await reassignOwners(), 2);
    expect(await walletsByDinzoId(), before);
  });

  test('the next sync proposes nothing for the moved records', () async {
    final tx = DinzoTransaction(
      id: 't9',
      date: '2026-12-05',
      type: 'DEBIT',
      amount: 10,
      description: 'Loja t9',
      accountId: 'a2',
    );
    DinzoSyncPlan planWith(List<Record> linked, int? hers) => DinzoSyncEngine(
      config: DinzoConfig(startDate: DateTime(2026, 12, 1)),
      accounts: [DinzoAccount(id: 'a2', type: 'BANK', title: 'Conta')],
      categories: const [],
      defaultWalletId: mine,
      personOf: PersonSync.personOf,
      defaultWalletOf: {ana.id: ?hers},
    ).plan(
      transactions: [tx],
      linkedRecords: linked,
      from: DateTime(2026, 12, 1),
      to: DateTime(2026, 12, 31),
    );
    // Imported while it was the main person's, as the sync does it.
    final created = planWith(const [], null).items.single;
    expect(created.desired!.walletId, mine);
    await ServiceConfig.database.addRecord(
      Record(
        created.desired!.value,
        created.desired!.title,
        null,
        DateTime.utc(2026, 12, 5, 12),
        walletId: mine,
        dinzoId: 't9',
        dinzoSnapshot: DinzoLink(
          created.source!,
          created.desired!,
        ).toJsonString(),
      ),
    );
    await People.setConnectionOwner('c2', ana.id);
    await reassignOwners();
    final hers = (await PersonWallets.defaultOf(ana.id)).id!;
    final records = (await ServiceConfig.database.getAllRecords())
        .whereType<Record>()
        .where((r) => r.dinzoId == 't9')
        .toList();
    expect(records.single.walletId, hers);
    expect(planWith(records, hers).items.single.kind, DinzoPlanKind.unchanged);
  });

  test('a record moved by hand stays, and the next sync leaves it', () async {
    final tx = DinzoTransaction(
      id: 't8',
      date: '2026-12-05',
      type: 'DEBIT',
      amount: 10,
      description: 'Loja t8',
      accountId: 'a2',
    );
    DinzoSyncPlan planWith(List<Record> linked, int? hers) => DinzoSyncEngine(
      config: DinzoConfig(startDate: DateTime(2026, 12, 1)),
      accounts: [DinzoAccount(id: 'a2', type: 'BANK', title: 'Conta')],
      categories: const [],
      defaultWalletId: mine,
      personOf: PersonSync.personOf,
      defaultWalletOf: {ana.id: ?hers},
    ).plan(
      transactions: [tx],
      linkedRecords: linked,
      from: DateTime(2026, 12, 1),
      to: DateTime(2026, 12, 31),
    );
    final created = planWith(const [], null).items.single;
    // Imported into the main default wallet, then moved by hand.
    await ServiceConfig.database.addRecord(
      Record(
        created.desired!.value,
        created.desired!.title,
        null,
        DateTime.utc(2026, 12, 5, 12),
        walletId: trip,
        dinzoId: 't8',
        dinzoSnapshot: DinzoLink(
          created.source!,
          created.desired!,
        ).toJsonString(),
      ),
    );
    await People.setConnectionOwner('c2', ana.id);
    await reassignOwners();
    final hers = (await PersonWallets.defaultOf(ana.id)).id!;
    final records = (await ServiceConfig.database.getAllRecords())
        .whereType<Record>()
        .where((r) => r.dinzoId == 't8')
        .toList();
    expect(records.single.walletId, trip);
    expect(planWith(records, hers).items.single.kind, DinzoPlanKind.unchanged);
  });
}
