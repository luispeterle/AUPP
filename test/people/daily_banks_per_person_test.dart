// What each bank holds as everyday money is chosen person by person: her
// Nubank does not follow his (made-up people and banks).
import 'package:aupp/dinzo/daily-money.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-taxes.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

DinzoAccount account(String id) => DinzoAccount.fromJson({
  'id': id,
  'type': 'BANK',
  'title': 'Conta',
  'open_finance': {'connector_name': 'Nubank'},
});

DinzoInvestment cdb(String connection) => DinzoInvestment.fromJson({
  'id': 'i-$connection',
  'asset_key': 'k',
  'name': 'CDB',
  'type': 'FIXED_INCOME',
  'sub_type': 'CDB',
  'balance': 100,
  'broker': 'Nubank',
  'broker_connection': connection,
});

void main() {
  late Person ana;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    SpacePrefs.inMemoryForTesting();
    ConnectionsCache.use([
      const DinzoConnection(
        id: 'c1',
        connectorName: 'Nubank',
        accountIds: ['a1'],
      ),
      const DinzoConnection(
        id: 'c2',
        connectorName: 'Nubank',
        accountIds: ['a2'],
      ),
    ]);
    ana = await People.add('Ana');
    await People.setConnectionOwner('c2', ana.id);
  });

  test('his choice is his: her Nubank starts as banks start', () async {
    await DailyBanks.choose('Nubank', false);
    await DailyBanks.chooseProduct('Nubank', 'CDB', true);
    expect(DailyBanks.holdsAccount(account('a1')), isFalse);
    expect(DailyBanks.holdsAccount(account('a2')), isTrue);
    expect(DailyMoney.isMoney(cdb('c1')), isTrue);
    expect(DailyMoney.isMoney(cdb('c2')), isTrue);
    expect(
      DailyBanks.isException(DailyBanks.keyFor('Nubank', ana.id), 'CDB'),
      isFalse,
    );
  });

  test('her choice is hers', () async {
    final hers = DailyBanks.keyFor('Nubank', ana.id);
    await DailyBanks.choose(hers, false);
    expect(DailyBanks.holdsAccount(account('a2')), isFalse);
    expect(DailyBanks.holdsAccount(account('a1')), isTrue);
    expect(DailyMoney.isMoney(cdb('c2')), isFalse);
    expect(DailyMoney.isMoney(cdb('c1')), isTrue);
  });

  test('the main person keeps the plain bank name', () {
    expect(DailyBanks.keyFor('Nubank', People.mainId), 'Nubank');
    expect(DailyBanks.keyFor('Nubank', ana.id), '${ana.id}|Nubank');
    // A broker stays a broker for anyone.
    expect(DailyBanks.isDaily(DailyBanks.keyFor('BTG', ana.id)), isFalse);
  });
}
