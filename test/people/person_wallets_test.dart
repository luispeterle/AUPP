// Each person has her own default wallet.

import 'package:aupp/people/spaces.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/person-wallets.dart';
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

  test('personOf', () async {
    expect(PersonWallets.personOf(Wallet('X')), People.mainId);
    expect(PersonWallets.personOf(Wallet('X', person: ana.id)), ana.id);
    await Spaces.setHere([ana.id]);
    await Spaces.runInSpace(ana.id, TestDatabaseHelper.setupTestDatabase);
    // On an install of hers only, the wallets with no person are hers.
    expect(PersonWallets.personOf(Wallet('X')), ana.id);
  });
}
