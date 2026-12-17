// Every person's space on the server has the Dinzo's categories, as the app
// makes them in a new database, and the wallets the rest needs.
import 'dart:io';

import 'package:aupp/api/api-sql.dart';
import 'package:aupp/dinzo/dinzo-default-categories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'api_server.dart';

void main() {
  late StartedApi servidor;
  late Directory dir;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('api-padroes');
    final path = '${dir.path}/eu.db';
    await createAppDatabase(path);
    // A space that was born without them.
    final db = await databaseFactory.openDatabase(path);
    await db.delete('categories');
    await db.close();
    servidor = await startApiServer({'eu': path});
  });

  tearDownAll(() async {
    await servidor.stop();
    await dir.delete(recursive: true);
  });

  test('as categorias da Dinzo iguais às do app', () async {
    final rows = await ApiSql.forSpace('eu').query(
      'categories',
      columns: ['name', 'category_type', 'color', 'icon', 'parent_name'],
    );
    String chave(Map<String, Object?> m) =>
        '${m['name']}|${m['category_type']}|${m['color']}|${m['icon']}|'
        '${m['parent_name']}';
    expect(
      rows.map(chave).toSet(),
      dinzoDefaultCategories().map((c) => chave(c.toMap())).toSet(),
    );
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
