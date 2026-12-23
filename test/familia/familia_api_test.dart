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

  test('listas de compras: cria, adiciona, move, renomeia e apaga', () async {
    final farmacia = await FamiliaApi.novaLista('Farmácia');
    await FamiliaApi.adicionarCompra('Dipirona', lista: farmacia);
    await FamiliaApi.adicionarCompra('Arroz');
    var c = await FamiliaApi.listarCompras(lista: farmacia);
    expect(c.itens.map((i) => i.nome), ['Dipirona']);
    expect(c.listas.map((l) => (l.nome, l.abertos)), [
      ('Mercado', 1),
      ('Farmácia', 1),
    ]);
    expect(c.listas.first.id, FamiliaApi.mercado);

    final arroz = (await FamiliaApi.listarCompras()).itens.single;
    await FamiliaApi.moverCompra(arroz.id, farmacia);
    await FamiliaApi.renomearLista(farmacia, 'Remédios');
    c = await FamiliaApi.listarCompras(lista: farmacia);
    expect(c.itens, hasLength(2));
    expect(c.listas.last.nome, 'Remédios');

    await FamiliaApi.apagarLista(farmacia);
    c = await FamiliaApi.listarCompras();
    expect(c.listas.map((l) => l.nome), ['Mercado']);
    expect(c.itens, isEmpty);
  });

  test('compras, humor e lembretes pelo servidor', () async {
    await FamiliaApi.adicionarCompra('Leite');
    expect((await FamiliaApi.listarCompras()).itens.map((i) => i.nome), [
      'Leite',
    ]);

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
    expect(inicio.nome, 'Teste');
    expect(inicio.humor.single.carinha, 4);
    expect(inicio.humor.single.meu, isTrue);
    expect(inicio.lembretes.single.titulo, 'Pagar a escola');
    expect(inicio.lembretes.single.dias, 0);
    expect(inicio.compras.single.nome, 'Leite');
    expect(inicio.comprasMais, 0);

    final antes = await FamiliaApi.lembreteFeito(inicio.lembretes.single.id);
    expect((await FamiliaApi.inicio()).lembretes, isEmpty);
    await FamiliaApi.salvarLembrete(antes);
    expect(
      (await FamiliaApi.inicio()).lembretes.single.titulo,
      'Pagar a escola',
    );
  });

  test(
    'o calendário vê os próximos dias da série sem mudar o aberto',
    () async {
      final id = await FamiliaApi.salvarLembrete(
        Lembrete(
          id: '',
          titulo: 'Condomínio',
          dia: DateTime(2031, 1, 10),
          repetir: 'mensal',
          compartilhado: false,
        ),
      );
      final o = await FamiliaApi.ocorrenciasDeLembrete(
        DateTime(2031, 1, 1),
        DateTime(2031, 3, 31),
      );
      final condominio = o.where((l) => l.id == id).toList();
      expect(condominio.map((l) => l.diaMostrado), [
        DateTime(2031, 1, 10),
        DateTime(2031, 2, 10),
        DateTime(2031, 3, 10),
      ]);
      expect(condominio.map((l) => l.aberto), [true, false, false]);
      expect(condominio.every((l) => l.dia == DateTime(2031, 1, 10)), isTrue);
      await FamiliaApi.apagarLembrete(id);
    },
  );
}
