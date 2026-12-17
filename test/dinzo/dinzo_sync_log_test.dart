// A sync of the home server, as `trabalho.registro` gives it, on the history
// screen: avisos and itens come as JSON text.
import 'package:aupp/dinzo/dinzo-sync-log.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('uma_linha_do_registro_do_servidor', () {
    final e = DinzoSyncLogEntry.fromServer({
      'em': '2026-12-17T17:19:40',
      'gatilho': 'agendado',
      'modo': 'rápido',
      'resultado': 'avisos',
      'resumo': '0 novos, 1 atualizado, 0 removidos',
      'avisos': '["Sumiu da Dinzo e ficou aqui, marcado para investigar: 2026-10-31 -31.00 Loja Exemplo"]',
      'itens': '["~ Loja Exemplo", "Banco Exemplo: saldo 10.00 bate"]',
    });
    expect(e.at, DateTime(2026, 12, 17, 17, 19, 40));
    expect((e.trigger, e.mode, e.outcome), ('agendado', 'rápido', 'avisos'));
    expect(e.warnings.single, startsWith('Sumiu da Dinzo'));
    expect(e.items, hasLength(2));
  });

  test('sem_avisos_nem_itens', () {
    final e = DinzoSyncLogEntry.fromServer({
      'em': '2026-12-17T08:00:00',
      'resultado': 'aplicado',
      'resumo': 'nada novo',
      'avisos': '[]',
      'itens': null,
    });
    expect(e.warnings, isEmpty);
    expect(e.items, isEmpty);
  });
}
