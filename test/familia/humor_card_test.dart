// Today's mood on the Início, against the real AUPP API (made-up people).
import 'dart:io';

import 'package:aupp/components/ocupado.dart';
import 'package:aupp/familia/familia-api.dart';
import 'package:aupp/familia/humor-card.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/api_server.dart';

void main() {
  late StartedApi servidor;
  late Directory dir;

  setUpAll(() async {
    // The test binding answers every HTTP request with 400.
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Spaces.setHere(['eu']);
    dir = await Directory.systemTemp.createTemp('api-humor');
    await createAppDatabase('${dir.path}/eu.db');
    servidor = await startApiServer({'eu': '${dir.path}/eu.db'});
    // Connect outside the test's fake clock.
    await FamiliaApi.inicio();
  });

  tearDownAll(() async {
    await servidor.stop();
    await dir.delete(recursive: true);
  });

  late List<OpcaoHumor> opcoes;

  setUpAll(() async {
    opcoes = (await FamiliaApi.inicio()).humores;
  });

  Widget app(List<Humor> humor, VoidCallback onChanged) => MaterialApp(
    home: Scaffold(
      body: HumorCard(humor: humor, opcoes: opcoes, onChanged: onChanged),
    ),
  );

  testWidgets('tocar em Dengosinho grava o meu humor', (t) async {
    var mudou = false;
    await t.pumpWidget(app(const [], () => mudou = true));
    // Only the faces: the mood's name is for the server.
    expect(find.text('Transante'), findsNothing);
    await t.tap(find.text('🥰'));
    for (var i = 0; i < 100 && !mudou; i++) {
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
      await t.pump();
    }
    expect(mudou, isTrue);
    final humor = (await t.runAsync(FamiliaApi.inicio))!.humor;
    expect(humor.single.carinha, 4);
    expect(humor.single.como, 'Dengosinho');
    expect(humor.single.nota, isNull);
  });

  testWidgets('tocar numa carinha trava a tela até o servidor responder', (
    t,
  ) async {
    var mudou = false;
    await t.pumpWidget(app(const [], () => mudou = true));
    await t.tap(find.text('🥰'));
    await t.pump();
    await t.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(Ocupado.rodando, isTrue);
    for (var i = 0; i < 100 && !mudou; i++) {
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
      await t.pump();
    }
    expect(mudou, isTrue);
    await t.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(Ocupado.rodando, isFalse);
  });

  testWidgets('mostra o humor da outra pessoa', (t) async {
    await t.pumpWidget(
      app(const [
        Humor(
          nome: 'Bia',
          carinha: 6,
          emoji: '🤩',
          como: 'Muito feliz',
          nota: 'feliz',
          meu: false,
        ),
      ], () {}),
    );
    expect(find.text('Bia'), findsOneWidget);
    expect(find.textContaining('Muito feliz'), findsNothing);
    expect(find.text('feliz'), findsOneWidget);
    // The 6 to choose from, and Bia's.
    expect(find.text('🤩'), findsNWidgets(2));
  });

  const meu = Humor(
    nome: 'Eu',
    carinha: 4,
    emoji: '🥰',
    como: 'Dengosinho',
    nota: 'hoje foi bom',
    meu: true,
  );

  double distancia(WidgetTester t) =>
      t.getCenter(find.text('hoje foi bom')).dy -
      t.getCenter(find.text('🥰')).dy;

  Humor bia(String nota) => Humor(
    nome: 'Bia',
    carinha: 6,
    emoji: '🤩',
    como: 'Muito feliz',
    nota: nota,
    meu: false,
  );

  testWidgets('minha frase na linha da outra pessoa, à direita, quando cabe', (
    t,
  ) async {
    await t.pumpWidget(app([meu, bia('feliz')], () {}));
    final minha = find.text('hoje foi bom');
    expect(
      (t.getCenter(minha).dy - t.getCenter(find.text('Bia')).dy).abs(),
      lessThan(20),
    );
    expect(
      t.getTopRight(find.byType(Card)).dx - t.getTopRight(minha).dx,
      lessThan(24),
    );
    expect(t.widget<Text>(minha).maxLines, 2);
  });

  testWidgets('frase dela longa: a minha fica embaixo das carinhas', (t) async {
    await t.pumpWidget(app([meu, bia('${'muito longa ' * 20}fim')], () {}));
    expect(distancia(t), greaterThan(20));
    expect(
      t.getCenter(find.text('hoje foi bom')).dy,
      lessThan(t.getCenter(find.text('Bia')).dy),
    );
  });

  testWidgets('sem outra pessoa: embaixo das carinhas', (t) async {
    await t.pumpWidget(app(const [meu], () {}));
    expect(distancia(t), greaterThan(20));
  });
}
