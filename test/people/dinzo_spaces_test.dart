// The Dinzo into one database per person: each transaction into its
// owner's, her purchases on his card travel in her database, and moving a
// connection empties it from the old owner (made-up people and data).
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-sync-engine.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/people/other-cards.dart';
import 'package:aupp/people/owner-move.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/person-sync.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import '../helpers/test_database.dart';

DinzoTransaction tx(String id, String account, {String? card}) =>
    DinzoTransaction(
      id: id,
      date: '2026-12-05',
      type: 'DEBIT',
      amount: 10,
      description: 'LOJA $id',
      accountId: account,
      cardNumber: card,
    );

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
    ConnectionsCache.use([
      const DinzoConnection(id: 'c1', accountIds: ['a1', 'k1']),
      const DinzoConnection(id: 'c2', accountIds: ['a2']),
    ]);
    ana = await People.add('Ana');
    await People.setConnectionOwner('c2', ana.id);
    for (final space in Spaces.here) {
      await Spaces.runInSpace(space, () async {
        await TestDatabaseHelper.setupTestDatabase();
        await SpacePrefs.load();
      });
    }
  });

  test('a new person gets her own space', () async {
    expect(Spaces.here, ['eu', ana.id]);
    await People.remove(ana.id);
    expect(Spaces.here, ['eu']);
  });

  test('each space imports only its own transactions', () async {
    final all = [tx('t1', 'a1'), tx('t2', 'a2')];
    expect(
      (await Spaces.runInSpace('eu', () async => PersonSync.visibleTransactions(all)))
          .map((t) => t.id),
      ['t1'],
    );
    expect(
      (await Spaces.runInSpace(ana.id, () async => PersonSync.visibleTransactions(all)))
          .map((t) => t.id),
      ['t2'],
    );
  });

  test('the install sees every space it holds', () {
    expect(PersonSync.installSees('a1'), isTrue);
    expect(PersonSync.installSees('a2'), isTrue);
  });

  test('her purchases on his card travel in her database', () async {
    await People.setCardUser('k1', '5678', ana.id);
    await Spaces.runInSpace(ana.id, () async {
      final others = PersonSync.otherCardTransactions([
        tx('c-1', 'k1', card: '5678'),
        tx('c-2', 'k1', card: '1111'),
      ]);
      expect(others.map((t) => t.id), ['c-1']);
      await OtherCards.update(others, DateTime(2026, 12, 1), DateTime(2026, 12, 31));
      expect(SpacePrefs.getString(OtherCards.key), contains('c-1'));
      expect(OtherCards.last.single.otherCardView, isTrue);
    });
    await Spaces.runInSpace('eu', () async {
      expect(SpacePrefs.getString(OtherCards.key), isNull);
    });
  });

  test('moving a connection empties it from the old owner', () async {
    await Spaces.runInSpace(ana.id, () async {
      final snapshot = DinzoSnapshot(
        title: 'x', value: -10, date: '2026-12-05', accountId: 'a2',
      );
      await ServiceConfig.database.addRecord(Record(
        -10, 'dela', null, DateTime.utc(2026, 12, 5), walletId: 1,
        dinzoId: 't2',
        dinzoSnapshot: DinzoLink(snapshot, snapshot).toJsonString(),
      ));
      await ServiceConfig.database.addRecord(Record(
        -5, 'à mão', null, DateTime.utc(2026, 12, 5), walletId: 1,
      ));
    });
    final moved = await OwnerMove.connection('c2', People.mainId);
    expect(moved, 1);
    expect(People.ownerOfAccount('a2'), People.mainId);
    final left = await Spaces.runInSpace(ana.id, () async =>
        (await ServiceConfig.database.getAllRecords()).map((r) => r!.title).toList());
    expect(left, ['à mão']);
    expect(OwnerMove.fullSyncPending('eu'), isTrue);
  });
}
