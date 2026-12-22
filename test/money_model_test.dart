import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:aupp/dinzo/daily-money.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-taxes.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/services/crypto-quote-service.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz;

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'UTC';
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    SpacePrefs.inMemoryForTesting();
  });

  group('the money of a coin', () {
    test(
      'a coin is worth its last quote, or the ratio of its currency',
      () async {
        await ServiceConfig.sharedPreferences!.setString(
          PreferencesKeys.cryptoQuotesMain,
          jsonEncode({'BTC': 400000.0}),
        );
        expect(CryptoQuoteService.priceInMain('btc'), 400000.0);
        expect(CryptoQuoteService.priceInMain('XMR'), isNull);
      },
    );
  });

  group('everyday banks', () {
    DinzoInvestment position(String type, String broker, double balance) =>
        DinzoInvestment(
          assetKey: '$type$broker',
          name: 'Ativo',
          type: type,
          balance: balance,
          broker: broker,
          movements: const [],
        );

    test('what an everyday bank holds is money, whatever it is', () {
      expect(
        DailyMoney.parkedIn([
          position('FIXED_INCOME', 'Nubank', 1000),
          position('EQUITY', 'Nubank', 700),
          position('MUTUAL_FUND', 'C6', 50),
          position('FIXED_INCOME', 'BTG', 400),
        ]),
        1750,
      );
    });

    test(
      'a product can go against its bank, and the rest follows it',
      () async {
        DinzoInvestment product(String type, String? subType, String broker) =>
            DinzoInvestment.fromJson({
              'asset_key': '$type$subType$broker',
              'name': 'Ativo',
              'type': type,
              'sub_type': subType,
              'balance': 100,
              'broker': broker,
            });
        final cdb = product('FIXED_INCOME', 'CDB', 'Nubank');
        final stock = product('EQUITY', 'STOCK', 'Nubank');
        final fund = product('MUTUAL_FUND', null, 'Nubank');
        final atRico = product('EQUITY', 'STOCK', 'Rico');
        expect(DailyMoney.isMoney(stock), isTrue);
        expect(DailyMoney.isMoney(atRico), isFalse);

        await DailyBanks.chooseProduct('Nubank', 'Ações', false);
        expect(DailyMoney.isMoney(stock), isFalse);
        expect(DailyMoney.isMoney(fund), isTrue);
        expect(DailyBanks.isException('Nubank', 'Ações'), isTrue);
        expect(DailyBanks.isException('Nubank', 'CDB'), isFalse);

        // The bank changes what follows it; the exception keeps its side.
        await DailyBanks.choose('Nubank', false);
        expect(DailyMoney.isMoney(cdb), isFalse);
        expect(DailyMoney.isMoney(stock), isFalse);
        expect(DailyBanks.isException('Nubank', 'Ações'), isFalse);

        // Choosing what the bank is takes the exception away.
        await DailyBanks.choose('Nubank', true);
        await DailyBanks.chooseProduct('Nubank', 'Ações', true);
        expect(DailyBanks.isException('Nubank', 'Ações'), isFalse);
        await DailyBanks.chooseProduct('Nubank', 'Fundo', false);
        await DailyBanks.followBank('Nubank');
        expect(DailyMoney.parkedIn([cdb, stock, fund, atRico]), 300);
      },
    );

    test('every choice tells the open pages', () async {
      final before = DailyBanks.revision.value;
      await DailyBanks.choose('Nubank', false);
      await DailyBanks.chooseProduct('Nubank', 'Ações', true);
      await DailyBanks.followBank('Nubank');
      expect(DailyBanks.revision.value, before + 3);
    });

    test('the user decides, against what each bank usually is', () async {
      expect(DailyBanks.isDaily('Nubank'), isTrue);
      expect(DailyBanks.isDaily('BTG'), isFalse);
      await DailyBanks.choose('BTG', true);
      await DailyBanks.choose('Nubank', false);
      expect(DailyBanks.isDaily('BTG'), isTrue);
      expect(DailyBanks.isDaily('Nubank'), isFalse);
      expect(DailyMoney.isMoney(position('FIXED_INCOME', 'BTG', 1)), isTrue);
    });

    test("money in a broker's account is money to invest", () async {
      final balances = DailyMoney.balances(
        [
          DinzoAccount(
            id: '1',
            type: 'BANK',
            title: 'x',
            balance: 10,
            connectorName: 'Nubank',
          ),
          DinzoAccount(
            id: '2',
            type: 'BANK',
            title: 'y',
            balance: 99,
            connectorName: 'BTG Pactual',
          ),
          DinzoAccount(id: '3', type: 'BANK', title: 'z', balance: 5),
          DinzoAccount(
            id: '4',
            type: 'CREDIT',
            title: 'c',
            balance: 3,
            connectorName: 'BTG Pactual',
          ),
        ],
        [position('FIXED_INCOME', 'Nubank', 100)],
      );
      expect(balances.bank, 15);
      expect(balances.atBrokers, 99);
      expect(balances.cardDebt, 3);
      expect(balances.money, 211);
      // The first sync starts the Conta corrente at the everyday accounts.
      expect(balances.complete, isTrue);
    });

    test('a card without a balance leaves the totals incomplete', () {
      final balances = DailyMoney.balances([
        DinzoAccount(
          id: '1',
          type: 'BANK',
          title: 'x',
          balance: 10,
          connectorName: 'Nubank',
        ),
        DinzoAccount(
          id: '2',
          type: 'CREDIT',
          title: 'c',
          connectorName: 'C6 Bank',
        ),
        // Not in the totals anyway: no balance is no loss.
        DinzoAccount(
          id: '3',
          type: 'BANK',
          title: 'y',
          connectorName: 'BTG Pactual',
        ),
        DinzoAccount(id: '4', type: 'CREDIT', title: 'd', archived: true),
      ], const []);
      expect(balances.complete, isFalse);
      expect(balances.unknown, ['C6 Bank']);
    });
  });
}
