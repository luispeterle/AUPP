// The screens show one person, or everyone (made-up people and banks).
import 'package:aupp/accounts/money-accounts.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/person-view.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:aupp/wallets/bank-balances-page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Person ana;
  final mine = Wallet('Conta', id: 1, isDefault: true);
  final trip = Wallet('Caixinha', id: 2);
  late Wallet hers;

  Record record(String title, int wallet) =>
      Record(-10, title, null, DateTime.utc(2026, 12, 5), walletId: wallet);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    ConnectionsCache.use([
      const DinzoConnection(id: 'c2', accountIds: ['a2']),
    ]);
    ana = await People.add('Ana');
    await People.setConnectionOwner('c2', ana.id);
    hers = Wallet('Carteira de Ana', id: 3, isDefault: true, person: ana.id);
    PersonView.useWallets([mine, trip, hers]);
  });

  final records = [
    record('meu', 1),
    record('caixinha', 2),
    record('dela', 3),
  ];

  test('default view is the main person', () {
    expect(PersonView.current, People.mainId);
    expect(PersonView.filter(records).map((r) => r.title), ['meu', 'caixinha']);
  });

  test('filters by the wallet\'s owner', () async {
    await PersonView.set(ana.id);
    expect(PersonView.current, ana.id);
    expect(PersonView.filter(records).map((r) => r.title), ['dela']);
    await PersonView.set(null);
    expect(PersonView.current, isNull);
    expect(PersonView.filter(records), hasLength(3));
  });

  test('the Extrato and the totals follow the view', () async {
    await PersonView.set(ana.id);
    expect(MoneyAccounts.shown(records).map((r) => r.title), ['dela']);
    expect(
      MoneyAccounts.withoutTransfers(records).map((r) => r.title),
      ['dela'],
    );
  });

  test('changing the view reloads the screens', () async {
    final before = MoneyAccounts.changes.value;
    await PersonView.set(ana.id);
    expect(MoneyAccounts.changes.value, greaterThan(before));
  });

  test('locked install ignores the saved view', () async {
    await ServiceConfig.sharedPreferences!.setString(
      PreferencesKeys.personView,
      People.mainId,
    );
    await People.lock(ana.id);
    expect(PersonView.current, ana.id);
    expect(PersonView.choosable, isFalse);
  });

  test('wallets and accounts of the view', () async {
    await PersonView.set(ana.id);
    expect(PersonView.includesWallet(hers), isTrue);
    expect(PersonView.includesWallet(trip), isFalse);
    expect(PersonView.includesAccount('a2'), isTrue);
    expect(PersonView.includesAccount('a1'), isFalse);
    await PersonView.set(null);
    expect(PersonView.includesWallet(trip), isTrue);
    expect(PersonView.includesAccount('a1'), isTrue);
  });

  test('one person and no lock: nothing to choose', () async {
    await People.remove(ana.id);
    expect(PersonView.choosable, isFalse);
    expect(PersonView.filter(records), hasLength(3));
  });

  test('two people with the same bank are two banks', () async {
    ConnectionsCache.use([
      const DinzoConnection(id: 'c1', connectorName: 'Nubank',
          accountIds: ['a1']),
      const DinzoConnection(id: 'c2', connectorName: 'Nubank',
          accountIds: ['a2']),
    ]);
    final accounts = [
      for (final id in ['a1', 'a2'])
        DinzoAccount.fromJson({
          'id': id,
          'type': 'BANK',
          'title': 'Conta',
          'balance': 10,
          'open_finance': {'connector_name': 'Nubank'},
        }),
    ];
    await PersonView.set(null);
    final together = BankHoldings.group(accounts, const []);
    expect(together, hasLength(2));
    expect(together.map((b) => b.title).toSet(), {'Nubank · Eu', 'Nubank · Ana'});
    await PersonView.set(ana.id);
    final hers = BankHoldings.group(accounts, const []);
    expect(hers.single.accounts.single.id, 'a2');
    expect(hers.single.title, 'Nubank');
  });

  test('a wallet by its id', () async {
    await PersonView.set(ana.id);
    expect(PersonView.includesWalletId(3), isTrue);
    expect(PersonView.includesWalletId(1), isFalse);
    expect(PersonView.includesWalletId(null), isFalse);
    await PersonView.set(null);
    expect(PersonView.includesWalletId(1), isTrue);
  });
}
