// One page for the accounts, the banks and whose each connection is
// (made-up people and banks).
import 'package:aupp/people/spaces.dart';
import 'package:aupp/accounts/accounts-page.dart';
import 'package:aupp/dashboard/dashboard-data.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import '../helpers/test_database.dart';

Map<String, dynamic> account(
  String id,
  String type,
  String connector, {
  List<String> finals = const [],
}) => {
  'id': id,
  'type': type,
  'title': type == 'CREDIT' ? 'Cartão $connector' : 'Conta $connector',
  'balance': 10,
  'card_finals': finals,
  'open_finance': {'connected': true, 'connector_name': connector},
};

void main() {
  late Person ana;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
    await initializeDateFormatting('pt_BR', null);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    ServiceConfig.currencyLocale = const Locale('pt', 'BR');
    ServiceConfig.currencyNumberFormat = null;
    ServiceConfig.currencyNumberFormatWithoutGrouping = null;
    await TestDatabaseHelper.setupTestDatabase();
    ConnectionsCache.use([
      const DinzoConnection(
        id: 'c1',
        connectorName: 'Banco Azul',
        accountIds: ['a1'],
      ),
      const DinzoConnection(
        id: 'c2',
        connectorName: 'Banco Verde',
        accountIds: ['a2', 'k2'],
      ),
    ]);
    DashboardCache.use(
      DashboardData(
        accounts: [
          account('a1', 'BANK', 'Banco Azul'),
          account('a2', 'BANK', 'Banco Verde'),
          account('k2', 'CREDIT', 'Banco Verde', finals: ['1111', '2222']),
        ],
        subscriptions: const [],
        fetchedAt: DateTime(2026, 12, 15),
      ),
    );
    ana = await People.add('Ana');
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> open(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(500, 2400));
    await tester.pumpWidget(const MaterialApp(home: AccountsPage()));
    await settle(tester);
  }

  testWidgets('moving a connection to another person', (tester) async {
    await open(tester);
    final menu = find.descendant(
      of: find.widgetWithText(Card, 'Banco Verde'),
      matching: find.byTooltip('Dono'),
    );
    await tester.tap(menu);
    await settle(tester);
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<String>, 'Ana'));
    await settle(tester);
    expect(People.ownerOfAccount('a2'), ana.id);
    expect(People.ownerOfAccount('a1'), People.mainId);
  });

  testWidgets('choosing who uses a card final', (tester) async {
    await open(tester);
    await tester.tap(find.text('Banco Verde'));
    await settle(tester);
    await tester.tap(
      find.descendant(
        of: find.widgetWithText(ListTile, 'Final 2222'),
        matching: find.byTooltip('Quem usa'),
      ),
    );
    await settle(tester);
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<String>, 'Ana'));
    await settle(tester);
    expect(People.userOfCard('k2', '2222'), ana.id);
    expect(People.userOfCard('k2', '1111'), People.mainId);
  });

  testWidgets('an install of one person has no view switch', (tester) async {
    await open(tester);
    expect(find.byType(SegmentedButton<String>), findsOneWidget);
    await Spaces.setHere([ana.id]);
    await tester.runAsync(
      () => Spaces.runInSpace(ana.id, TestDatabaseHelper.setupTestDatabase),
    );
    await tester.pumpWidget(const SizedBox());
    await open(tester);
    expect(find.byType(SegmentedButton<String>), findsNothing);
  });

  testWidgets('new connection badge', (tester) async {
    await open(tester);
    expect(find.text('nova'), findsNWidgets(2));
    await tester.runAsync(() async {
      await People.setConnectionOwner('c1', People.mainId);
      await People.setConnectionOwner('c2', People.mainId);
    });
    await tester.pumpWidget(const SizedBox());
    await open(tester);
    expect(find.text('nova'), findsNothing);
  });
}
