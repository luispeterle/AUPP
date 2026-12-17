// Today's mood on the Início, against the real AUPP API (made-up people).
import 'dart:io';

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
    expect(find.text('Transante'), findsOneWidget);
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
    expect(find.text('Bia · Muito feliz'), findsOneWidget);
    expect(find.text('feliz'), findsOneWidget);
    // The 6 to choose from, and Bia's.
    expect(find.text('🤩'), findsNWidgets(2));
  });
}
