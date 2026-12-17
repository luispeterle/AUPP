// The shopping list on the Início, against the real AUPP API (made-up items).
import 'dart:io';

import 'package:aupp/familia/compras-card.dart';
import 'package:aupp/familia/familia-api.dart';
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
    // The test binding answers every HTTP request with 400: talk to the real
    // server instead.
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Spaces.setHere(['eu']);
    dir = await Directory.systemTemp.createTemp('api-compras');
    await createAppDatabase('${dir.path}/eu.db');
    servidor = await startApiServer({'eu': '${dir.path}/eu.db'});
  });

  tearDownAll(() async {
    await servidor.stop();
    await dir.delete(recursive: true);
  });

  /// Lets the server answer, then rebuilds, until [pronto] or 5 s.
  Future<void> esperar(WidgetTester t, bool Function() pronto) async {
    for (var i = 0; i < 100 && !pronto(); i++) {
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
      await t.pump();
    }
    expect(pronto(), isTrue);
  }

  Widget app() => const MaterialApp(home: Scaffold(body: _Inicio()));

  testWidgets('cartão mostra 5, marca, adiciona e a folha limpa', (t) async {
    await t.runAsync(() async {
      for (final n in ['a', 'b', 'c', 'd', 'e', 'f', 'g']) {
        await FamiliaApi.adicionarCompra(n);
      }
    });
    // A phone-tall screen: the whole list fits in the sheet.
    t.view.physicalSize = const Size(800, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(app());
    await esperar(t, () => find.text('e mais 2').evaluate().isNotEmpty);
    expect(find.text('a'), findsOneWidget);
    expect(find.text('f'), findsNothing);

    // Only the checkbox marks: a tap on the name does nothing.
    await t.tap(find.text('a'));
    await t.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
    await t.pump();
    expect(find.text('a'), findsOneWidget);
    final caixa = find.descendant(
      of: find.byKey(const ValueKey('marcar a')),
      matching: find.byType(Checkbox),
    );
    // A hit beside the box, not on it, still marks.
    await t.tapAt(
      t.getTopLeft(find.byKey(const ValueKey('marcar a'))) + const Offset(4, 4),
    );
    expect(caixa, findsOneWidget);
    await esperar(t, () => find.text('a').evaluate().isEmpty);

    // Enter adds and clears the field; "Pronto" adds what is still typed.
    await t.tap(find.byIcon(Icons.add));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Pão');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
    await t.pump();
    expect(find.widgetWithText(TextField, 'Pão'), findsNothing);
    await t.enterText(find.byType(TextField), 'Leite');
    await t.tap(find.text('Pronto'));
    await t.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
    await t.pumpAndSettle();
    final todos = await t.runAsync(FamiliaApi.listarCompras);
    expect(todos!.map((i) => i.nome), containsAll(['Pão', 'Leite']));

    await t.tap(find.text('Compras'));
    await esperar(t, () => find.byType(BottomSheet).evaluate().isNotEmpty);
    await esperar(t, () => find.text('Pão').evaluate().isNotEmpty);
    expect(find.text('a'), findsOneWidget); // comprado, riscado no fim
    await t.pumpAndSettle();

    // Clearing asks first; "Cancelar" keeps the bought items.
    await t.tap(find.byTooltip('Limpar comprados'));
    await t.pumpAndSettle();
    await t.tap(find.text('Cancelar'));
    await t.pumpAndSettle();
    expect(find.text('a'), findsOneWidget);
    await t.tap(find.byTooltip('Limpar comprados'));
    await t.pumpAndSettle();
    await t.tap(find.text('Limpar'));
    await esperar(t, () => find.text('a').evaluate().isEmpty);
    final depois = await t.runAsync(FamiliaApi.listarCompras);
    expect(depois!.where((i) => i.comprado), isEmpty);
  });
}

/// The card as the Início shows it, reloaded after each change.
class _Inicio extends StatefulWidget {
  const _Inicio();

  @override
  State<_Inicio> createState() => _InicioState();
}

class _InicioState extends State<_Inicio> {
  InicioFamilia? _dados;

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  Future<void> _carregar() async {
    final d = await FamiliaApi.inicio();
    if (mounted) setState(() => _dados = d);
  }

  @override
  Widget build(BuildContext context) => _dados == null
      ? const SizedBox.shrink()
      : ComprasCard(
          itens: _dados!.compras,
          abertas: _dados!.comprasAbertas,
          onChanged: _carregar,
        );
}
