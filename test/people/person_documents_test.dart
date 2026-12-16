// Each person's names and documents: a Pix between her own accounts is
// "Entre contas", one between the two people is not (made-up people).
import 'package:aupp/dinzo/dinzo-config.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-sync-engine.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/person-sync.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

DinzoTransaction pix(String account, String to) => DinzoTransaction(
  id: '$account-$to',
  date: '2026-12-05',
  type: 'DEBIT',
  amount: 50,
  description: 'Transferência enviada pelo Pix|$to',
  accountId: account,
);

void main() {
  late Person ana;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    ConnectionsCache.use([
      const DinzoConnection(id: 'c1', accountIds: ['a1']),
      const DinzoConnection(id: 'c2', accountIds: ['a2', 'a3']),
    ]);
    ana = await People.add('Ana');
    await People.setConnectionOwner('c2', ana.id);
    await People.setDocuments(ana.id, ['Ana Lima', '123.456']);
  });

  DinzoSyncEngine engine() => DinzoSyncEngine(
    config: DinzoConfig(
      startDate: DateTime(2026, 12, 1),
      selfIdentifiers: ['Bruno Souza'],
    ),
    accounts: [
      for (final id in ['a1', 'a2', 'a3'])
        DinzoAccount(id: id, type: 'BANK', title: 'Conta'),
    ],
    categories: const [],
    defaultWalletId: 1,
    personOf: PersonSync.personOf,
    identifiersOf: PersonSync.identifiersOf,
  );

  test('her Pix to herself is between her own accounts', () {
    expect(engine().isOwnTransfer(pix('a2', 'Ana Lima')), isTrue);
  });

  test('a Pix between the two people is not', () {
    expect(engine().isOwnTransfer(pix('a1', 'Ana Lima')), isFalse);
    expect(engine().isOwnTransfer(pix('a2', 'Bruno Souza')), isFalse);
  });

  test('his stay his', () {
    expect(engine().isOwnTransfer(pix('a1', 'Bruno Souza')), isTrue);
  });

  test('kept with the people, and gone with the person', () async {
    expect(People.documentsOf(ana.id), ['Ana Lima', '123.456']);
    await People.remove(ana.id);
    expect(People.documentsOf(ana.id), isEmpty);
  });
}
