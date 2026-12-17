// Every refresh that spends the Dinzo asks first: quick or complete.
import 'package:aupp/dinzo/pergunta-sincronizar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<bool?> perguntar(WidgetTester t, Future<void> Function() tocar) async {
    late BuildContext ctx;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            ctx = c;
            return const Scaffold();
          },
        ),
      ),
    );
    final r = perguntarSincronizar(ctx);
    await t.pumpAndSettle();
    expect(find.text('Rápido'), findsOneWidget);
    expect(find.text('Completo'), findsOneWidget);
    await tocar();
    await t.pumpAndSettle();
    return r;
  }

  testWidgets('rápido', (t) async {
    expect(await perguntar(t, () => t.tap(find.text('Rápido'))), isFalse);
  });

  testWidgets('completo', (t) async {
    expect(await perguntar(t, () => t.tap(find.text('Completo'))), isTrue);
  });

  testWidgets('fora da folha não sincroniza', (t) async {
    expect(await perguntar(t, () => t.tapAt(const Offset(10, 10))), isNull);
  });
}
