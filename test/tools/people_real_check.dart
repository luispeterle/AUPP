// On a copy of the real data: pretends one of the real connections is
// someone else's, checks each person's numbers, gives it back, takes the
// person out and checks every wallet is as it was. Reads the Dinzo
// (connections and accounts); the real files are never touched. Not part of
// the suite (no _test). Run with:
//   AUPP_CHECK_DIR=<copy> AUPP_CONNECTOR="Mercado Pago" \
//     flutter test test/tools/people_real_check.dart
// where <copy> holds aupp/movements.db, shared_preferences.json and
// dinzo_investments.json copied from the real ones. Writes people.json there.
import 'dart:convert';
import 'dart:io';

import 'package:aupp/dinzo/daily-money.dart';
import 'package:aupp/dinzo/dinzo-api.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/investments/investments-cache.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/people/owner-change.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/person-view.dart';
import 'package:aupp/people/person-wallets.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;

void main() {
  final copy = Platform.environment['AUPP_CHECK_DIR'];
  final connector = Platform.environment['AUPP_CONNECTOR'] ?? 'Mercado Pago';

  test('a real connection as someone else\'s, and back', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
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

    final api = DinzoApi(DinzoSyncService.apiKey!);
    final connections = await api.connections();
    final accounts = await api.accounts();
    await ConnectionsCache.store(connections);
    // Where each position is, as a sync reads it.
    final positions = await InvestmentsCache.withBrokers(
      api,
      (await InvestmentsCache.load())?.investments ?? const [],
    );
    api.close();
    final target = connections.firstWhere(
      (c) => c.connectorName == connector && c.accountIds.isNotEmpty,
    );
    final now = DateTime.now();

    Future<Map<String, double>> wallets() async => {
      for (final w in await ServiceConfig.database.getWalletsBalanceAsOf(now))
        '${w.id} ${w.name}': w.balance ?? w.initialAmount,
    };
    Future<List<Record?>> records() => ServiceConfig.database.getAllRecords();

    // Everyone's money as of today first: what is compared is only what the
    // person changes.
    await OwnerChange.connection(
      target.id,
      People.mainId,
      accounts: accounts,
      positions: positions,
      now: now,
    );
    final before = await wallets();
    final all = (await records()).length;

    final test = await People.add('Pessoa de teste');
    final moved = await OwnerChange.connection(
      target.id,
      test.id,
      accounts: accounts,
      positions: positions,
      now: now,
    );
    await PersonView.refresh();
    final hers = await PersonWallets.defaultOf(test.id);
    final during = await wallets();
    final own = DailyMoney.balances(accounts, positions, person: test.id);
    await PersonView.set(test.id);
    final hersShown = PersonView.filter(await records()).length;
    await PersonView.set(People.mainId);
    final mineShown = PersonView.filter(await records()).length;
    await PersonView.set(null);
    final togetherShown = PersonView.filter(await records()).length;

    await OwnerChange.connection(
      target.id,
      People.mainId,
      accounts: accounts,
      positions: positions,
      now: now,
    );
    await OwnerChange.removePerson(
      test.id,
      accounts: accounts,
      positions: positions,
      now: now,
    );
    final after = await wallets();
    final differences = {
      for (final key in {...before.keys, ...after.keys})
        if (((before[key] ?? 0) - (after[key] ?? 0)).abs() >= 0.005)
          key: {'antes': before[key], 'depois': after[key]},
    };

    await File('$copy/people.json').writeAsString(
      const JsonEncoder.withIndent(' ').convert({
        'conexao': connector,
        'contas_da_conexao': target.accountIds.length,
        'movidos': moved,
        'dinheiro_dela': own.money,
        'carteira_dela': during['${hers.id} ${hers.name}'],
        'para_investir_dela': during.entries
            .where((e) => e.key.endsWith('Para investir de ${test.name}'))
            .map((e) => e.value)
            .firstOrNull,
        'lancamentos': {
          'todos': all,
          'dela': hersShown,
          'meus': mineShown,
          'juntos': togetherShown,
          'dela_mais_meus_igual_juntos': hersShown + mineShown == togetherShown,
        },
        'pessoas_depois': People.all.map((p) => p.name).toList(),
        'carteiras_diferentes_depois': differences,
        'volta_igual': differences.isEmpty,
      }),
    );
    await (await SqliteDatabase.instance.database)?.close();
  }, skip: copy == null ? 'Needs AUPP_CHECK_DIR' : false,
      timeout: const Timeout(Duration(minutes: 5)));
}
