// The shopping list on the Início, against the real AUPP API (made-up items).
import 'dart:io';

import 'package:aupp/familia/compras-card.dart';
import 'package:aupp/familia/familia-api.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/gestures.dart';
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
    // Connected here: a first connection inside a widget test's fake clock hangs.
    await FamiliaApi.listarCompras();
  });

  tearDownAll(() async {
    await servidor.stop();
    await dir.delete(recursive: true);
  });

  /// Lets the server answer, then rebuilds, until [pronto] or 5 s.
  Future<void> esperar(WidgetTester t, bool Function() pronto) async {
    for (var i = 0; i < 100 && !pronto(); i++) {
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
      await t.pump(const Duration(milliseconds: 50));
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
    bool marcada() => t.widget<Checkbox>(caixa).value == true;
    // Bought stays on the Início, crossed out, until the list is cleared;
    // another tap unmarks it.
    await esperar(t, marcada);
    expect(find.text('a'), findsOneWidget);
    await t.tap(caixa);
    await esperar(t, () => !marcada());
    await t.tap(caixa);
    await esperar(t, marcada);

    // Enter adds and clears the field; "Pronto" adds what is still typed.
    await t.tap(find.byIcon(Icons.add));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Pão');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await esperar(
      t,
      () => find.widgetWithText(TextField, 'Pão').evaluate().isEmpty,
    );
    await t.enterText(find.byType(TextField), 'Leite');
    await t.tap(find.text('Pronto'));
    await esperar(t, () => find.byType(TextField).evaluate().isEmpty);
    await t.pumpAndSettle();
    final todos = await t.runAsync(FamiliaApi.listarCompras);
    expect(todos!.itens.map((i) => i.nome), containsAll(['Pão', 'Leite']));

    await t.tap(find.text('Compras'));
    await esperar(t, () => find.byType(BottomSheet).evaluate().isNotEmpty);
    await esperar(t, () => find.text('Pão').evaluate().isNotEmpty);
    // Bought, crossed out in place and still on the Início.
    Finder naFolha(String n) =>
        find.descendant(of: find.byType(BottomSheet), matching: find.text(n));
    expect(naFolha('a'), findsOneWidget);
    expect(find.text('a'), findsNWidgets(2));
    await t.pumpAndSettle();

    // Clearing asks first; "Cancelar" keeps the bought items.
    await t.tap(find.byTooltip('Limpar comprados'));
    await t.pumpAndSettle();
    await t.tap(find.text('Cancelar'));
    await t.pumpAndSettle();
    expect(naFolha('a'), findsOneWidget);
    await t.tap(find.byTooltip('Limpar comprados'));
    await t.pumpAndSettle();
    await t.tap(find.text('Limpar'));
    await esperar(t, () => naFolha('a').evaluate().isEmpty);
    // Closing the sheet brings the cleared list to the Início too.
    Navigator.of(t.element(find.byType(BottomSheet))).pop();
    await esperar(t, () => find.text('a').evaluate().isEmpty);
    final depois = await t.runAsync(FamiliaApi.listarCompras);
    expect(depois!.itens.where((i) => i.comprado), isEmpty);
  });

  testWidgets('abas: nova lista, adiciona nela, move e apaga', (t) async {
    t.view.physicalSize = const Size(800, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(app());
    await esperar(t, () => find.text('Compras').evaluate().isNotEmpty);
    await t.tap(find.text('Compras'));
    await esperar(t, () => find.text('Pão').evaluate().isNotEmpty);
    await t.pumpAndSettle();

    // Nova lista: pede o nome e abre nela.
    await t.tap(find.text('Nova lista'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, 'Farmácia');
    await t.tap(find.text('Criar'));
    await esperar(t, () => find.byType(AlertDialog).evaluate().isEmpty);
    await esperar(t, () => find.text('Farmácia').evaluate().isNotEmpty);
    await esperar(t, () => find.text('Pão').evaluate().isEmpty);

    await t.pumpAndSettle();
    // The value has its own field, beside the name.
    await t.enterText(find.byKey(const ValueKey('item novo')), 'Dipirona');
    await t.enterText(find.byKey(const ValueKey('valor novo')), '7,5');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await esperar(t, () => find.text('Dipirona').evaluate().isNotEmpty);
    await esperar(t, () => find.text('R\$ 7,50').evaluate().length == 2);
    final listas = (await t.runAsync(FamiliaApi.listarCompras))!.listas;
    final farmacia = listas.firstWhere((l) => l.nome == 'Farmácia').id;
    final daFarmacia = await t.runAsync(
      () => FamiliaApi.listarCompras(lista: farmacia),
    );
    expect(daFarmacia!.itens.map((i) => (i.nome, i.valor)), [
      ('Dipirona', 7.5),
    ]);

    // Volta ao Mercado; segurar e soltar o item edita e move para a Farmácia.
    await t.tap(find.textContaining('Mercado'));
    await esperar(t, () => find.text('Pão').evaluate().isNotEmpty);
    await t.longPress(find.text('Pão'));
    await t.pumpAndSettle();
    await t.tap(find.text('Editar'));
    await t.pumpAndSettle();
    final dialogo = find.byType(AlertDialog);
    await t.enterText(
      find.descendant(of: dialogo, matching: find.byType(TextField)).first,
      'Pão francês',
    );
    await t.enterText(find.byKey(const ValueKey('valor do item')), '12,50');
    await t.tap(find.text('Salvar'));
    // The value beside the name and the total on the title row.
    await esperar(t, () => find.text('R\$ 12,50').evaluate().length == 2);
    await t.pumpAndSettle();
    await t.longPress(find.text('Pão francês'));
    await t.pumpAndSettle();
    await t.tap(find.text('Mover'));
    await t.pumpAndSettle();
    await t.tap(find.text('Farmácia').last);
    await esperar(t, () => find.text('Pão francês').evaluate().isEmpty);

    // Segurar a aba: apagar pergunta e leva os itens junto.
    await t.pumpAndSettle();
    await t.longPress(find.text('Farmácia · 2'));
    await t.pumpAndSettle();
    await t.tap(find.text('Apagar'));
    await esperar(t, () => find.text('Apagar Farmácia?').evaluate().isNotEmpty);
    expect(find.text('Saem 2 itens junto.'), findsOneWidget);
    await t.pumpAndSettle();
    await t.tap(find.text('Apagar').last);
    await t.pumpAndSettle();
    await esperar(t, () => find.textContaining('Farmácia').evaluate().isEmpty);
    final depois = await t.runAsync(FamiliaApi.listarCompras);
    expect(depois!.listas.map((l) => l.nome), ['Mercado']);
  });

  testWidgets('segurar e arrastar reordena; marcar não muda o lugar', (
    t,
  ) async {
    Future<List<String>> nomes() async =>
        (await t.runAsync(FamiliaApi.listarCompras))!.itens
            .map((i) => i.nome)
            .toList();
    await t.runAsync(() async {
      final antes = await FamiliaApi.listarCompras();
      for (final i in antes.itens) {
        await FamiliaApi.apagarCompra(i.id);
      }
      for (final n in ['Arroz', 'Feijão', 'Café']) {
        await FamiliaApi.adicionarCompra(n);
      }
    });
    t.view.physicalSize = const Size(800, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(app());
    await esperar(t, () => find.text('Compras').evaluate().isNotEmpty);
    await t.tap(find.text('Compras'));
    Finder naFolha(String n) =>
        find.descendant(of: find.byType(BottomSheet), matching: find.text(n));
    await esperar(t, () => naFolha('Café').evaluate().isNotEmpty);
    await t.pumpAndSettle();

    // Café held and dragged above Arroz.
    final g = await t.startGesture(t.getCenter(naFolha('Café')));
    await t.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    for (var i = 0; i < 10; i++) {
      await g.moveBy(const Offset(0, -12));
      await t.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await t.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    await t.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
    expect(await nomes(), ['Café', 'Arroz', 'Feijão']);

    // Marking Café keeps it on top.
    await t.tap(
      find.descendant(
        of: find.byKey(const ValueKey('marcar Café')).last,
        matching: find.byType(Checkbox),
      ),
    );
    await t.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
    await t.pump();
    expect(await nomes(), ['Café', 'Arroz', 'Feijão']);
    final cafe = t.getTopLeft(naFolha('Café')).dy;
    expect(cafe, lessThan(t.getTopLeft(naFolha('Arroz')).dy));
    // The sheet's reloads finish before the test ends.
    for (var i = 0; i < 5; i++) {
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
      await t.pump();
    }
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
          mais: _dados!.comprasMais,
          onChanged: _carregar,
        );
}
