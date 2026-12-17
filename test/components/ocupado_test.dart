import 'dart:async';

import 'package:aupp/components/ocupado.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late BuildContext ctx;
  var toques = 0;

  Widget app() => MaterialApp(
    home: Builder(
      builder: (c) {
        ctx = c;
        return Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => toques++,
              child: const Text('Botão'),
            ),
          ),
        );
      },
    ),
  );

  setUp(() => toques = 0);

  testWidgets('trava a tela e mostra o iconezinho', (t) async {
    await t.pumpWidget(app());
    final acao = Completer<int>();
    final r = Ocupado.rodar(ctx, () => acao.future);
    await t.pump();
    await t.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(Ocupado.rodando, isTrue);
    await t.tap(find.text('Botão'), warnIfMissed: false);
    expect(toques, 0);

    acao.complete(42);
    expect(await r, 42);
    await t.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(Ocupado.rodando, isFalse);
    await t.tap(find.text('Botão'));
    expect(toques, 1);
  });

  testWidgets('clique duplo roda uma vez', (t) async {
    await t.pumpWidget(app());
    final acao = Completer<int>();
    var rodou = 0;
    Future<int> f() {
      rodou++;
      return acao.future;
    }

    final a = Ocupado.rodar(ctx, f);
    final b = Ocupado.rodar(ctx, f);
    expect(await b, isNull);
    await t.pump();
    await t.pump();
    acao.complete(1);
    expect(await a, 1);
    expect(rodou, 1);
    await t.pumpAndSettle();
  });

  testWidgets('não escurece', (t) async {
    await t.pumpWidget(app());
    final acao = Completer<void>();
    final r = Ocupado.rodar(ctx, () => acao.future);
    await t.pump();
    await t.pump();
    final barreiras = t.widgetList<ModalBarrier>(find.byType(ModalBarrier));
    final cor = barreiras.last.color;
    expect(cor == null || cor.a == 0, isTrue);
    acao.complete();
    await r;
    await t.pumpAndSettle();
  });

  testWidgets('erro fecha e sobe', (t) async {
    await t.pumpWidget(app());
    final acao = Completer<void>();
    final r = Ocupado.rodar(ctx, () => acao.future);
    await t.pump();
    await t.pump();
    acao.completeError(StateError('falhou'));
    await expectLater(r, throwsStateError);
    await t.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(Ocupado.rodando, isFalse);
  });

  testWidgets('voltar não fecha', (t) async {
    await t.pumpWidget(app());
    final acao = Completer<void>();
    final r = Ocupado.rodar(ctx, () => acao.future);
    await t.pump();
    await t.pump();
    await t.binding.handlePopRoute();
    await t.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    acao.complete();
    await r;
    await t.pumpAndSettle();
  });

  testWidgets('depois de 15 s dá para liberar', (t) async {
    await t.pumpWidget(app());
    final acao = Completer<int>();
    final r = Ocupado.rodar(ctx, () => acao.future);
    await t.pump();
    await t.pump();
    expect(find.text('Liberar'), findsNothing);
    await t.pump(const Duration(seconds: 15));
    await t.tap(find.text('Liberar'));
    await t.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    // Freed, the screen takes taps and new actions again.
    expect(Ocupado.rodando, isFalse);
    await t.tap(find.text('Botão'));
    expect(toques, 1);
    acao.complete(7);
    expect(await r, 7);
  });
}
