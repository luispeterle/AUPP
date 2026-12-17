// With the home server, what the Dinzo said (positions, the dashboard, the
// connections) comes from the copies the server keeps in the space's
// space_prefs, not from files on this device.
import 'dart:convert';
import 'dart:io';

import 'package:aupp/api/api-sql.dart';
import 'package:aupp/dashboard/dashboard-data.dart';
import 'package:aupp/investments/investments-cache.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:flutter_test/flutter_test.dart';

import 'api_server.dart';

void main() {
  late StartedApi servidor;
  late Directory dir;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('api-copias');
    await createAppDatabase('${dir.path}/eu.db');
    servidor = await startApiServer({'eu': '${dir.path}/eu.db'});
  });

  tearDownAll(() async {
    await servidor.stop();
    await dir.delete(recursive: true);
  });

  test(
    'positions, dashboard and connections come from the server copies',
    () async {
      final db = ApiSql.forSpace('eu');
      Future<void> put(String key, Object value) =>
          db.insert('space_prefs', {'key': key, 'value': jsonEncode(value)});
      await put('dinzo:carteira', {
        'investments': [
          {
            'id': 'i1',
            'asset_key': 'k',
            'name': 'CDB X',
            'type': 'FIXED_INCOME',
            'balance': 10.5,
          },
        ],
        'history': [],
        'income': [],
        'bankBalance': 1000,
        'cardDebt': 200.0,
        'accounts': [],
        'balancesComplete': true,
        'fetchedAt': '2026-12-16T10:00:00.000000',
      });
      await put('dinzo:painel', {
        'bills': {},
        'accounts': [],
        'subscriptions': [],
        'me': {},
        'fetchedAt': '2026-12-16T10:00:00.000000',
      });
      await put('dinzo:conexoes', [
        {
          'id': 'c1',
          'connector_name': 'Nubank',
          'status': 'UPDATED',
          'accounts': [
            {'id': 'nu'},
          ],
        },
      ]);
      await SpacePrefs.load();
      final snapshot = await InvestmentsCache.load();
      expect(snapshot!.investments.single.name, 'CDB X');
      expect(snapshot.bankBalance, 1000);
      expect(
        (await DashboardCache.load())!.fetchedAt,
        DateTime.parse('2026-12-16T10:00:00.000000'),
      );
      expect((await ConnectionsCache.load()).single.accountIds, ['nu']);
    },
  );
}
