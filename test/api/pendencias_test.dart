// What the Dinzo sync left for a decision, from the home server: listed,
// decided once (a second decision, from another device, is not an error).
import 'dart:convert';
import 'dart:io';

import 'package:aupp/api/api-client.dart';
import 'package:aupp/api/pendencias.dart';
import 'package:flutter_test/flutter_test.dart';

import 'api_server.dart';

void main() {
  late StartedApi servidor;
  late Directory dir;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('api-pendencias');
    await createAppDatabase('${dir.path}/eu.db');
    servidor = await startApiServer({'eu': '${dir.path}/eu.db'});
  });

  tearDownAll(() async {
    await servidor.stop();
    await dir.delete(recursive: true);
  });

  Future<void> leave(List<Map<String, Object?>> items) =>
      ApiClient.instance!.call('eu', 'sql.executar', {
        'sql': 'INSERT OR REPLACE INTO space_prefs (key, value) VALUES (?, ?)',
        'args': ['dinzo:pendencias', jsonEncode(items)],
      });

  test('lista_e_resolve_pelo_servidor', () async {
    await leave([
      {
        'chave': 'tx:pix',
        'tipo': 'sem_categoria',
        'dinzo': {
          'titulo': 'Loja',
          'valor': -19.4,
          'data': '2026-12-15',
          'categoria': null,
          'carteira': 1,
        },
        'aqui': null,
        'registro': null,
      },
    ]);
    await Pendencias.load('eu');
    final list = Pendencias.items.value;
    expect(list.map((p) => (p.key, p.kind, p.dinzo?.title, p.dinzo?.value)), [
      ('tx:pix', PendenciaKind.noCategory, 'Loja', -19.4),
    ]);
    await Pendencias.resolve('eu', 'tx:pix', 'categoria:Mercado');
    expect(Pendencias.items.value, isEmpty);
    final decisions = await ApiClient.instance!.call('eu', 'sql.consultar', {
      'sql': "SELECT value FROM space_prefs WHERE key = 'dinzo:decisoes'",
    });
    expect(jsonDecode((decisions as List).single['value'] as String), {
      'tx:pix': 'categoria:Mercado',
    });
  });

  test('ja_resolvida_some_sem_erro', () async {
    await leave([
      {
        'chave': 'tx:aporte',
        'tipo': 'tirar',
        'dinzo': null,
        'aqui': {
          'titulo': 'Aporte',
          'valor': -50,
          'data': '20261209',
          'categoria': null,
          'carteira': 1,
        },
        'registro': 7,
        'motivo': 'investimento',
      },
    ]);
    await Pendencias.load('eu');
    expect(Pendencias.items.value.single.kind, PendenciaKind.ruleRemove);
    expect(Pendencias.items.value.single.reason, 'investimento');
    await Pendencias.resolve('eu', 'tx:aporte', 'manter');
    await Pendencias.resolve('eu', 'tx:aporte', 'apagar');
    expect(Pendencias.items.value, isEmpty);
  });
}
