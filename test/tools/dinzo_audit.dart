// Compares a copy of the real data with everything the Dinzo has, by the
// app's own rules (a full sync planned, never applied), and writes what
// differs to audit.json next to the copy. Read only on the Dinzo side; the
// real files are never touched. The name has no _test on purpose: it is not
// part of the suite. Run by scripts/dinzo-audit.sh.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:aupp/dashboard/computed-totals.dart';
import 'package:aupp/dashboard/dashboard-data.dart';
import 'package:aupp/dinzo/dinzo-api.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-sync-engine.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/services/total-wallets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;

void main() {
  final copy = Platform.environment['AUPP_CHECK_DIR'];

  test('the real data against the Dinzo', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // The test binding answers every request with 400: this one talks to
    // the Dinzo for real.
    HttpOverrides.global = null;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => copy,
        );
    final saved =
        jsonDecode(await File('$copy/shared_preferences.json').readAsString())
            as Map<String, dynamic>;
    SharedPreferences.setMockInitialValues({
      for (final e in saved.entries)
        if (e.key.startsWith('flutter.') &&
            e.key != 'flutter.databaseFolderPath')
          e.key.substring(8): e.value is List
              ? (e.value as List).cast<String>()
              : e.value as Object,
    });
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    SqliteDatabase.setDatabaseForTesting(null);

    final prepared = await DinzoSyncService.prepare(
      full: true,
      refreshBanks: false,
    );

    Map<String, Object?> tx(DinzoPlanItem i) => i.transaction == null
        ? {}
        : {
            'tx': i.transaction!.id,
            'tx_date': i.transaction!.date,
            'tx_amount': i.transaction!.amount,
            'tx_type': i.transaction!.type,
            'tx_desc': i.transaction!.description,
            'tx_account': i.transaction!.accountId,
          };
    Map<String, Object?> rec(DinzoPlanItem i) => i.existing == null
        ? {}
        : {
            'record': i.existing!.id,
            'record_title': i.existing!.title,
            'record_value': i.existing!.value,
            'record_date': DinzoSnapshot.ofRecord(i.existing!).date,
            'record_wallet': i.existing!.walletId,
          };
    final b = prepared.balances;
    final wallets = await ServiceConfig.database.getAllWallets();
    // What the wallet to invest should hold, by DailyMoney.reconcile's rule:
    // the Dinzo money less what the other wallets claim.
    final defaultId = (await ServiceConfig.database.getDefaultWallet())?.id;
    double? toInvest;
    var claimed = 0.0;
    for (final w in wallets) {
      if (w.isInvestmentReserve && !w.isArchived && toInvest == null) {
        toInvest = w.balance ?? w.initialAmount;
      } else if (w.id == defaultId || !TotalWallets.includes(w, defaultId)) {
        claimed += w.balance ?? w.initialAmount;
      }
    }
    final totals = await _totals(prepared.accounts);
    await File('$copy/audit.json').writeAsString(
      const JsonEncoder.withIndent(' ').convert({
        'transactions': prepared.transactions.length,
        'linked_records': prepared.linkedRecords.length,
        'from': prepared.from.toIso8601String(),
        'to': prepared.to.toIso8601String(),
        'balances': {
          'money': b.money,
          'bank': b.bank,
          'at_brokers': b.atBrokers,
          'parked': b.parked,
          'in_transit': b.inTransit,
          'card_debt': b.cardDebt,
          'unknown': b.unknown,
        },
        'totais': totals,
        'to_invest': toInvest,
        'to_invest_expected': b.money - claimed,
        'wallets': [
          for (final w in wallets)
            {
              'id': w.id,
              'name': w.name,
              'kind': w.kind.name,
              'person': w.person,
              'archived': w.isArchived,
              'balance': w.balance,
            },
        ],
        'items': [
          for (final i in prepared.plan.items)
            if (i.kind != DinzoPlanKind.unchanged)
              {
                'kind': i.kind.name,
                'skip': i.skipReason?.name,
                'selected': i.selected,
                ...tx(i),
                ...rec(i),
                if (i.desired != null)
                  'desired': {
                    'title': i.desired!.title,
                    'value': i.desired!.value,
                    'date': i.desired!.date,
                    'category': i.desired!.categoryName,
                    'wallet': i.desired!.walletId,
                  },
              },
        ],
      }),
    );
    await (await SqliteDatabase.instance.database)?.close();
  }, skip: copy == null ? 'Needs AUPP_CHECK_DIR' : false,
      timeout: const Timeout(Duration(minutes: 10)));
}

/// The overview's totals against the ones the app computes from the raw data
/// (ComputedTotals, DashboardData): each with the Dinzo's, the app's and
/// whether they match to the cent.
Future<Map<String, Object?>> _totals(List<DinzoAccount> accounts) async {
  final api = DinzoApi(DinzoSyncService.apiKey!);
  try {
    final overview = await api.overview();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final bills = <String, List<Map<String, dynamic>>>{
      for (final a in accounts)
        if (a.isCreditCard && !a.archived)
          a.id: await api.cardBills(
            a.id,
            today,
            today.add(const Duration(days: DashboardData.billsDays)),
          ),
    };
    final data = DashboardData(
      accounts: [for (final a in accounts) a.raw],
      bills: bills,
      subscriptions: const [],
      fetchedAt: now,
    );
    Map<String, Object?> compare(Object? dinzo, Object? app) => {
      'dinzo': dinzo,
      'app': app,
      'bate': dinzo is num && app is num
          ? (dinzo - app).abs() < 0.005
          : jsonEncode(dinzo) == jsonEncode(app),
    };
    String bill(String card, String due, num amount) =>
        '$card $due ${amount.toStringAsFixed(2)}';
    final dinzoBills = [
      for (final b in (overview['next_bills'] as List)
          .cast<Map<String, dynamic>>())
        bill(b['card_account_id'] as String, b['due_date'] as String,
            b['amount'] as num),
    ]..sort();
    final appBills = [
      for (final b in data.upcomingBills())
        bill(b.cardAccountId,
            b.dueDate.toIso8601String().substring(0, 10), b.amount),
    ]..sort();
    return {
      'open_bills_total': compare(
        overview['open_bills_total'],
        data.openBillsTotal(),
      ),
      'next_bills': compare(dinzoBills, appBills),
      'card_debt': compare(
        overview['card_debt'],
        ComputedTotals.cardDebt(accounts),
      ),
      'bank_balance': compare(
        overview['bank_balance'],
        ComputedTotals.bankBalance(accounts),
      ),
    };
  } finally {
    api.close();
  }
}
