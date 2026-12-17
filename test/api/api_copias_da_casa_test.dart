// The server keeps in the owner's space the positions and connections of
// everyone, and in another person's only hers: the app reads them from its
// own home space, whatever space is on screen.
import 'dart:convert';
import 'dart:io';

import 'package:aupp/investments/investments-cache.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'api_server.dart';

void main() {
  late StartedApi servidor;
  late Directory dir;

  Map<String, Object> carteira(List<String> ids) => {
    'investments': [
      for (final id in ids)
        {
          'id': id,
          'asset_key': id,
          'name': id,
          'type': 'FIXED_INCOME',
          'balance': 1.0,
        },
    ],
    'history': [],
    'income': [],
    'bankBalance': 0,
    'cardDebt': 0,
    'accounts': [],
    'balancesComplete': true,
    'fetchedAt': '2026-12-17T10:00:00.000000',
  };

  List<Map<String, Object>> conexoes(List<String> ids) => [
    for (final id in ids)
      {
        'id': 'c-$id',
        'connector_name': 'Nubank',
        'status': 'UPDATED',
        'accounts': [],
      },
  ];

  /// A database of the app with the server's copies of [ids].
  Future<void> banco(String file, List<String> ids) async {
    await createAppDatabase(file);
    final db = await databaseFactory.openDatabase(file);
    await db.insert('space_prefs', {
      'key': 'dinzo:carteira',
      'value': jsonEncode(carteira(ids)),
    });
    await db.insert('space_prefs', {
      'key': 'dinzo:conexoes',
      'value': jsonEncode(conexoes(ids)),
    });
    await db.close();
  }

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('api-copias-casa');
    await banco('${dir.path}/eu.db', ['meu', 'dela']);
    await banco('${dir.path}/outra.db', ['dela']);
    servidor = await startApiServer(
      {'eu': '${dir.path}/eu.db', 'p-outra': '${dir.path}/outra.db'},
      moreScopes: ['p-outra'],
    );
  });

  tearDownAll(() async {
    await servidor.stop();
    await dir.delete(recursive: true);
  });

  test(
    'vendo o espaço de outra pessoa, lê as cópias da própria casa',
    () async {
      SharedPreferences.setMockInitialValues({});
      ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
      await Spaces.setHere(['eu', 'p-outra']);
      await Spaces.setActive('p-outra');
      await SpacePrefs.load();
      expect(
        [for (final i in (await InvestmentsCache.load())!.investments) i.name],
        ['meu', 'dela'],
      );
      expect(
        [for (final c in await ConnectionsCache.load()) c.id],
        ['c-meu', 'c-dela'],
      );
    },
  );
}
