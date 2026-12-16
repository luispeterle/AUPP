// Bills and totals computed here from the raw Dinzo data, the same numbers
// the Dinzo's overview gives (made-up cards and amounts).
import 'package:aupp/dashboard/dashboard-data.dart';
import 'package:aupp/dashboard/computed-totals.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

String day(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

void main() {
  final today = DateTime.now();
  final soon = day(today.add(const Duration(days: 5)));
  final late = day(today.add(const Duration(days: 40)));
  final past = day(today.subtract(const Duration(days: 3)));
  late Person ana;

  Map<String, dynamic> bill(String due, double amount, {double? left}) => {
    'due_date': due,
    'amount': amount,
    'amount_due': left ?? amount,
    'amount_is_estimate': true,
    'status': 'aberta',
  };

  Map<String, dynamic> card(String id, String connector) => {
    'id': id,
    'type': 'CREDIT',
    'title': 'Cartão $id',
    'open_finance': {'connected': true, 'connector_name': connector},
  };

  DashboardData data() => DashboardData(
    accounts: [card('k1', 'Banco A'), card('k2', 'Banco B')],
    bills: {
      'k1': [bill(soon, 1375.36), bill(past, 900), bill(late, 50)],
      'k2': [bill(soon, 1353.36), bill(soon, 10, left: 0)],
    },
    subscriptions: [
      {'merchant_name': 'Streaming', 'amount': 20, 'status': 'CONFIRMED',
          'account_id': 'k1'},
      {'merchant_name': 'Academia', 'amount': 90, 'status': 'CONFIRMED',
          'account_id': 'k2'},
    ],
    fetchedAt: today,
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    ConnectionsCache.use([
      const DinzoConnection(id: 'c1', accountIds: ['k1']),
      const DinzoConnection(id: 'c2', accountIds: ['k2']),
    ]);
    ana = await People.add('Ana');
    await People.setConnectionOwner('c2', ana.id);
  });

  test('bills match what the overview would say', () {
    final bills = data().upcomingBills();
    expect(bills.map((b) => b.amount), [1375.36, 1353.36]);
    expect(bills.first.connector, 'Banco A');
    expect(data().openBillsTotal(), closeTo(2728.72, 0.001));
  });

  test('bills per person', () {
    expect(data().openBillsTotal(person: ana.id), 1353.36);
    expect(data().openBillsTotal(person: People.mainId), 1375.36);
  });

  test('old cache still opens', () {
    final old = DashboardData.fromJson({
      'overview': {
        'open_bills_total': 2728.72,
        'next_bills': [
          {
            'card_account_id': 'k1',
            'description': 'Fatura',
            'amount': 1375.36,
            'due_date': soon,
            'amount_is_estimate': true,
          },
          {
            'card_account_id': 'k2',
            'description': 'Fatura',
            'amount': 1353.36,
            'due_date': soon,
            'amount_is_estimate': false,
          },
        ],
      },
      'accounts': [card('k1', 'Banco A'), card('k2', 'Banco B')],
      'subscriptions': [],
      'fetchedAt': today.toIso8601String(),
    });
    expect(old.upcomingBills().map((b) => b.amount), [1375.36, 1353.36]);
    expect(old.upcomingBills().last.isEstimate, isFalse);
    final again = DashboardData.fromJson(old.toJson());
    expect(again.openBillsTotal(), closeTo(2728.72, 0.001));
  });

  test('card debt and bank balance', () {
    final accounts = [
      DinzoAccount(id: 'b1', type: 'BANK', title: 'A', balance: 100),
      DinzoAccount(id: 'b2', type: 'BANK', title: 'B', balance: 50,
          excludeFromTotals: true),
      DinzoAccount(id: 'b3', type: 'BANK', title: 'C', balance: 70,
          archived: true),
      DinzoAccount(id: 'b4', type: 'BANK', title: 'D'),
      DinzoAccount(id: 'k1', type: 'CREDIT', title: 'E', balance: 300),
      DinzoAccount(id: 'k2', type: 'CREDIT', title: 'F', balance: 20),
    ];
    expect(ComputedTotals.bankBalance(accounts), 100);
    expect(ComputedTotals.cardDebt(accounts), 320);
  });

  test('subscriptions per person', () {
    expect(
      data().activeSubscriptions(person: ana.id).map((s) => s.name),
      ['Academia'],
    );
    expect(data().activeSubscriptions().map((s) => s.name),
        ['Streaming', 'Academia']);
  });
}
