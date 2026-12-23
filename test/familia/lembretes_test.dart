// Reminders on the Início, against the real AUPP API (made-up reminders).
import 'dart:io';

import 'package:aupp/familia/familia-api.dart';
import 'package:aupp/familia/lembrete-dialog.dart';
import 'package:aupp/familia/lembretes-page.dart';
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
    dir = await Directory.systemTemp.createTemp('api-lembretes');
    await createAppDatabase('${dir.path}/eu.db');
    servidor = await startApiServer({'eu': '${dir.path}/eu.db'});
  });

  tearDownAll(() async {
    await servidor.stop();
    await dir.delete(recursive: true);
  });

  Future<void> esperar(WidgetTester t, bool Function() pronto) async {
    for (var i = 0; i < 100 && !pronto(); i++) {
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
      await t.pump();
    }
    expect(pronto(), isTrue);
  }

  bool ve(String texto) => find.text(texto).evaluate().isNotEmpty;

  testWidgets(
    'tocar abre o lembrete; o check marca feito e Desfazer traz de volta',
    (t) async {
      final hoje = DateTime.now();
      await t.runAsync(
        () => FamiliaApi.salvarLembrete(
          Lembrete(
            id: '',
            titulo: 'Pagar a escola',
            dia: DateTime(hoje.year, hoje.month, hoje.day),
            repetir: 'nunca',
            compartilhado: false,
          ),
        ),
      );
      await t.pumpWidget(const MaterialApp(home: Scaffold(body: _Inicio())));
      await esperar(t, () => ve('Pagar a escola'));
      expect(find.text('hoje'), findsOneWidget);

      // Tapping the row only opens it: nothing is done by accident.
      await t.tap(find.text('Pagar a escola'));
      await t.pumpAndSettle();
      expect(find.text('Apagar'), findsOneWidget);
      await t.tap(find.text('Cancelar'));
      await t.pumpAndSettle();
      expect(ve('Pagar a escola'), isTrue);

      await t.tap(find.byTooltip('Feito'));
      await esperar(t, () => !ve('Pagar a escola'));
      await t.pump(const Duration(milliseconds: 500)); // the bar comes up
      await t.tap(find.text('Desfazer'));
      await esperar(t, () => ve('Pagar a escola'));
    },
  );

  Future<void> abrirDialogo(WidgetTester t, List<Pessoa> outros) async {
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => editarLembrete(context, outros: outros),
            child: const Text('abrir'),
          ),
        ),
      ),
    );
    await t.tap(find.text('abrir'));
    await t.pumpAndSettle();
  }

  testWidgets('sozinho, o diálogo não oferece compartilhar', (t) async {
    await abrirDialogo(t, const []);
    expect(find.textContaining('Compartilhar'), findsNothing);
    await t.tap(find.text('Cancelar'));
    await t.pumpAndSettle();
    await abrirDialogo(t, const [Pessoa(usuario: 'outra', nome: 'Outra')]);
    expect(find.text('Compartilhar com Outra'), findsOneWidget);
  });
}

/// The reminders as the Início shows them, reloaded after each change.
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
  Widget build(BuildContext context) => Column(
    children: [
      for (final l in _dados?.lembretes ?? const <Lembrete>[])
        LembreteLinha(lembrete: l, outros: const [], onChanged: _carregar),
    ],
  );
}
