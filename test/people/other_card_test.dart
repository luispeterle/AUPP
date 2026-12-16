// A purchase on someone else's card (an additional card): the card owner
// sees it with a tag and a note line, the buyer sees it faded and outside
// her totals (made-up people and banks).
import 'package:aupp/dinzo/dinzo-config.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-sync-engine.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/people/other-cards.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/person-sync.dart';
import 'package:aupp/people/person-view.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz;

DinzoTransaction purchase({String account = 'k1', String? card = '5678'}) =>
    DinzoTransaction(
      id: 'p-$account-$card',
      date: '2026-12-05',
      type: 'DEBIT',
      amount: 40,
      description: 'LOJA',
      accountId: account,
      cardNumber: card,
    );

void main() {
  late Person ana;
  final mine = Wallet('Conta', id: 1, isDefault: true);

  setUpAll(() {
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    ConnectionsCache.use([
      const DinzoConnection(id: 'c1', accountIds: ['k1']),
      const DinzoConnection(id: 'c2', accountIds: ['a2']),
    ]);
    ana = await People.add('Ana');
    await People.setConnectionOwner('c2', ana.id);
    PersonView.useWallets([
      mine,
      Wallet('Carteira de Ana', id: 3, isDefault: true, person: ana.id),
    ]);
  });

  DinzoSyncEngine engine() => DinzoSyncEngine(
    config: DinzoConfig(startDate: DateTime(2026, 12, 1)),
    accounts: [DinzoAccount(id: 'k1', type: 'CREDIT', title: 'Cartão')],
    categories: const [],
    defaultWalletId: 1,
    personOf: PersonSync.personOf,
    buyerOf: PersonSync.buyerNameOf,
  );

  Record linked({String? description, bool withFinal = true}) {
    final snapshot = DinzoSnapshot(
      title: 'Loja',
      value: -40,
      date: '2026-12-05',
      walletId: 1,
      accountId: 'k1',
      cardFinal: withFinal ? '5678' : null,
    );
    return Record(
      -40,
      'Loja',
      null,
      DateTime.utc(2026, 12, 5, 12),
      walletId: 1,
      dinzoId: 'p1',
      description: description,
      dinzoSnapshot: DinzoLink(snapshot, snapshot).toJsonString(),
    );
  }

  test('owner gets the tag and the note line', () async {
    expect(engine().syncedTagsFor(purchase()), isNot(contains(People.otherPersonTag)));
    await People.setCardUser('k1', '5678', ana.id);
    expect(engine().syncedTagsFor(purchase()), contains(People.otherPersonTag));
    expect(
      engine().descriptionFor(purchase()),
      'No banco: LOJA\nCartão final 5678\nCompra de: Ana',
    );
    expect(
      engine().syncedTagsFor(purchase(card: '1111')),
      isNot(contains(People.otherPersonTag)),
    );
  });

  test('unmarking removes both', () {
    expect(
      DinzoSyncEngine.notesWithBankName(
        'minha nota\nNo banco: LOJA\nCartão final 5678\nCompra de: Ana',
        purchase(),
      ),
      'minha nota\nNo banco: LOJA\nCartão final 5678',
    );
    expect(engine().syncedTagsFor(purchase()), isNot(contains(People.otherPersonTag)));
  });

  test('the snapshot keeps the card final', () {
    final s = DinzoSnapshot(
      title: 'x',
      value: 1,
      date: '2026-12-05',
      cardFinal: '5678',
    );
    expect(DinzoSnapshot.fromJsonString(s.toJsonString())!.cardFinal, '5678');
  });

  test('buyer sees it faded and outside the totals', () async {
    await People.setCardUser('k1', '5678', ana.id);
    await PersonView.set(ana.id);
    final shown = PersonView.filter([linked()]);
    expect(shown, hasLength(1));
    expect(shown.single.otherCardView, isTrue);
    expect(shown.single.countsTowardTotals, isFalse);
    expect(shown.single.countsAsExpense, isFalse);
    expect(shown.single.description, contains('No cartão de: Eu'));
  });

  test('together and the owner show it once, as it is', () async {
    await People.setCardUser('k1', '5678', ana.id);
    for (final view in [null, People.mainId]) {
      await PersonView.set(view);
      final shown = PersonView.filter([linked()]);
      expect(shown, hasLength(1));
      expect(shown.single.otherCardView, isFalse);
    }
  });

  test('old snapshot reads the final from the note', () async {
    await People.setCardUser('k1', '5678', ana.id);
    final old = linked(
      description: 'No banco: X\nCartão final 5678',
      withFinal: false,
    );
    expect(PersonView.buyerOf(old), ana.id);
    expect(PersonView.buyerOf(linked(withFinal: false)), isNull);
  });

  test('locked install keeps them out of the database', () async {
    await People.setCardUser('k1', '5678', ana.id);
    await People.lock(ana.id);
    final all = [
      purchase(),
      purchase(card: '1111'),
      purchase(account: 'a2', card: null),
    ];
    expect(PersonSync.visibleTransactions(all).map((t) => t.accountId), ['a2']);
    final others = PersonSync.otherCardTransactions(all);
    expect(others.map((t) => t.cardNumber), ['5678']);
    final records = OtherCards.toRecords(others);
    expect(records.single.otherCardView, isTrue);
    expect(records.single.id, isNull);
    expect(records.single.tags, contains(People.otherPersonTag));
    expect(records.single.description, 'No cartão de: Eu');
    expect(records.single.value, -40);
  });
}
