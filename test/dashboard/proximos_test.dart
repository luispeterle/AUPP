// "Próximos" on the Início: the rest of the month or the next 7 days, for
// subscriptions and estimates alike.
import 'package:aupp/dashboard/dashboard-data.dart';
import 'package:aupp/dashboard/proximos.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/models/category-type.dart';
import 'package:aupp/models/category.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as tz;

void main() {
  setUpAll(() {
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'UTC';
  });

  final hoje = DateTime(2026, 12, 17);
  final contas = Category('Contas', categoryType: CategoryType.expense);

  Record estimativa(String titulo, DateTime dia, {double valor = -100}) =>
      Record(
        valor,
        titulo,
        contas,
        DateTime.utc(dia.year, dia.month, dia.day, 12),
        walletId: 1,
        recurrencePatternId: 'p',
        tags: {DinzoSyncService.estimateTag},
      )..isFutureRecord = true;

  ActiveSubscription assinatura(String nome, int? dia) =>
      ActiveSubscription('s-$nome', nome, 50, dia, 'MONTHLY');

  List<String> nomes(List<ActiveSubscription> l) => [for (final s in l) s.name];

  test('assinatura de 23/12 entra e de 16/01 fica fora', () {
    final subs = [assinatura('Netflix', 23), assinatura('Spotify', 16)];
    // On the 17th, the 16th is next month (16/01).
    expect(nomes(assinaturasNaJanela(subs, const [], hoje)), ['Netflix']);
  });

  test('no fim do mês, a do dia 3 do mês seguinte entra', () {
    final subs = [assinatura('Netflix', 3)];
    expect(nomes(assinaturasNaJanela(subs, const [], DateTime(2026, 12, 29))), [
      'Netflix',
    ]);
  });

  test('assinatura sem dia fica fora', () {
    expect(
      assinaturasNaJanela([assinatura('X', null)], const [], hoje),
      isEmpty,
    );
  });

  test('estimativa do mês entra; vinculada, paga ou positiva não', () {
    final boa = estimativa('Luz', DateTime(2026, 12, 20));
    final longe = estimativa('Água', DateTime(2027, 1, 16));
    final paga = estimativa('Gás', DateTime(2026, 12, 21))..markedPaid = true;
    final vinculada = estimativa('Net', DateTime(2026, 12, 22))
      ..estimateMatch = estimativa('Net', DateTime(2026, 12, 22));
    final receita = estimativa('Salário', DateTime(2026, 12, 20), valor: 900);
    final passada = estimativa('Ontem', DateTime(2026, 12, 16));
    expect(
      estimativasNaJanela([
        boa,
        longe,
        paga,
        vinculada,
        receita,
        passada,
      ], hoje),
      [boa],
    );
  });

  test('Anthropic na Dinzo e estimativa Claude: só a estimativa', () {
    final claude = estimativa('Claude', DateTime(2026, 12, 20));
    final subs = [assinatura('Anthropic', 20), assinatura('Netflix', 20)];
    expect(nomes(assinaturasNaJanela(subs, [claude], hoje)), ['Netflix']);
  });

  test('mesmo nome na assinatura e na estimativa: só a estimativa', () {
    final net = estimativa('Netflix', DateTime(2026, 12, 20));
    expect(
      assinaturasNaJanela([assinatura('NETFLIX.COM', 20)], [net], hoje),
      isEmpty,
    );
  });
}
