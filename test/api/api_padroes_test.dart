// Every person's space on the server has the wallets the rest needs.
import 'dart:io';

import 'package:aupp/api/api-sql.dart';
import 'package:flutter_test/flutter_test.dart';

import 'api_server.dart';

void main() {
  late StartedApi servidor;
  late Directory dir;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('api-padroes');
    final path = '${dir.path}/eu.db';
    await createAppDatabase(path);
    servidor = await startApiServer({'eu': path});
  });

  tearDownAll(() async {
    await servidor.stop();
    await dir.delete(recursive: true);
  });

  test('as carteiras e a do dinheiro em papel marcada', () async {
    final sql = ApiSql.forSpace('eu');
    final carteiras = await sql.query(
      'wallets',
      columns: ['name', 'kind'],
      orderBy: 'id',
    );
    expect(carteiras.map((w) => '${w['name']}/${w['kind']}'), [
      'Conta corrente/normal',
      'Dinheiro em Papel/normal',
      'Reserva de Emergência/emergency',
      'Para investir/toInvest',
    ]);
    expect(await sql.query('space_prefs', where: "key = 'cashWallet'"), [
      {'key': 'cashWallet', 'value': 'Dinheiro em Papel'},
    ]);
  });
}
