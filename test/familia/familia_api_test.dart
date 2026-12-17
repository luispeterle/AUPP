// The family's things through the AUPP API (made-up people and items).
import 'dart:io';

import 'package:aupp/familia/familia-api.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/api_server.dart';

void main() {
  late StartedApi servidor;
  late Directory dir;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Spaces.setHere(['eu']);
    dir = await Directory.systemTemp.createTemp('api-familia');
    await createAppDatabase('${dir.path}/eu.db');
    servidor = await startApiServer(
      {'eu': '${dir.path}/eu.db'},
      otherUsers: {
        'outra': {
          'scopes': ['eu'],
          'nome': 'Outra',
        },
      },
    );
  });

  tearDownAll(() async {
    await servidor.stop();
    await dir.delete(recursive: true);
  });

  test('compras, humor e lembretes pelo servidor', () async {
    await FamiliaApi.adicionarCompra('Leite');
    expect((await FamiliaApi.listarCompras()).map((i) => i.nome), ['Leite']);

    await FamiliaApi.definirHumor(4, 'bem');
    final hoje = DateTime.now();
    await FamiliaApi.salvarLembrete(
      Lembrete(
        id: '',
        titulo: 'Pagar a escola',
        dia: DateTime(hoje.year, hoje.month, hoje.day),
        repetir: 'nunca',
        compartilhado: true,
      ),
    );
    final inicio = await FamiliaApi.inicio();
    expect(inicio.outros.single.nome, 'Outra');
    expect(inicio.humor.single.carinha, 4);
    expect(inicio.humor.single.meu, isTrue);
    expect(inicio.lembretes.single.titulo, 'Pagar a escola');
    expect(inicio.lembretes.single.dias, 0);
    expect(inicio.compras.single.nome, 'Leite');
    expect(inicio.comprasAbertas, 1);

    final antes = await FamiliaApi.lembreteFeito(inicio.lembretes.single.id);
    expect((await FamiliaApi.inicio()).lembretes, isEmpty);
    await FamiliaApi.salvarLembrete(antes);
    expect(
      (await FamiliaApi.inicio()).lembretes.single.titulo,
      'Pagar a escola',
    );
  });
}
