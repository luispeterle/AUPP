// The Extrato's pill for an extension: what happened there, not the Dinzo's
// history.
import 'package:aupp/dinzo/dinzo-auto-sync.dart';
import 'package:aupp/dinzo/dinzo-sync-history-page.dart';
import 'package:aupp/records/aviso-extensao.dart';
import 'package:aupp/services/sync-extensions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Falsa extends SyncExtension {
  @override
  final status = ValueNotifier<DinzoAutoSyncStatus?>(
    const DinzoAutoSyncStatus(
      DinzoAutoSyncState.failed,
      'x',
      details: ['+ linha'],
    ),
  );
  @override
  String get name => 'Falsa';
  @override
  String get shortName => 'F';
  @override
  bool get configured => true;
  @override
  Future<void> run({bool force = false}) async {}
  @override
  Future<void> whenIdle() async {}
  @override
  void clearStatus() => status.value = null;
  @override
  Widget settingsSection() => const SizedBox();
}

void main() {
  testWidgets('mostra a mensagem dela e só some com OK', (t) async {
    final e = _Falsa();
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => abrirAvisoExtensao(context, e),
            child: const Text('pílula'),
          ),
        ),
      ),
    );
    await t.tap(find.text('pílula'));
    await t.pumpAndSettle();
    expect(find.text('x'), findsOneWidget);
    expect(find.text('+ linha'), findsOneWidget);
    expect(find.byType(DinzoSyncHistoryPage), findsNothing);
    expect(e.status.value, isNotNull);
    await t.tap(find.text('OK'));
    await t.pumpAndSettle();
    expect(e.status.value, isNull);
  });
}
