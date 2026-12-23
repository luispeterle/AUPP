import 'package:aupp/accounts/money-accounts.dart';
import 'package:aupp/api/api-client.dart';
import 'package:aupp/dashboard/dashboard-data.dart';
import 'package:aupp/dashboard/due-bills.dart';
import 'package:aupp/dashboard/proximos.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/dinzo/estimate-link.dart';
import 'package:aupp/familia/familia-api.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/people/person-view.dart';
import 'package:aupp/services/recurrent-record-service.dart';
import 'package:aupp/services/service-config.dart';

enum AgendaTipo { pagamento, fatura, estimativa, assinatura, lembrete }

/// One thing on a day of the calendar: what "Próximos" lists on the Início,
/// on any day.
class AgendaItem {
  AgendaItem._(
    DateTime dia,
    this.tipo, {
    this.record,
    this.fatura,
    this.assinatura,
    this.lembrete,
  }) : dia = DateTime(dia.year, dia.month, dia.day);

  final DateTime dia;
  final AgendaTipo tipo;

  /// The boleto / Pix occurrence or the estimate.
  final Record? record;
  final UpcomingBill? fatura;
  final ActiveSubscription? assinatura;
  final Lembrete? lembrete;

  /// A boleto or Pix marked "Já paguei".
  bool get pago => record?.markedPaid ?? false;

  /// What it costs (none for a reminder).
  double? get valor => switch (tipo) {
    AgendaTipo.pagamento || AgendaTipo.estimativa => -(record!.value ?? 0),
    AgendaTipo.fatura => fatura!.amount,
    AgendaTipo.assinatura => assinatura!.amount,
    AgendaTipo.lembrete => null,
  };

  /// Still to pay: counts on the day's value and color.
  bool get aPagar => valor != null && !pago;
}

class Agenda {
  /// Bills overdue this many days still show, as on the Início.
  static const _atrasoDias = Proximos.dias;

  static DateTime _dia(DateTime d) => DateTime(d.year, d.month, d.day);

  /// Everything with a date from [de] to [ate]: the boletos and Pix (paid
  /// ones too, marked), the card bills, the estimates, the subscriptions and
  /// the reminders' days (each series' later ones too). Overdue only up to
  /// [_atrasoDias] days, as on the Início; nothing else before today.
  static Future<List<AgendaItem>> carregar(DateTime de, DateTime ate) async {
    de = _dia(de);
    ate = _dia(ate);
    final now = DateTime.now();
    final hoje = _dia(now);
    final dentro = (DateTime d) =>
        !_dia(d).isBefore(de) && !_dia(d).isAfter(ate);
    final itens = <AgendaItem>[];

    if (!ate.isBefore(hoje.subtract(const Duration(days: _atrasoDias)))) {
      // The month's real records too: estimates already paid are not due.
      final inicioMes = DateTime(now.year, now.month);
      final recentes = hoje.subtract(const Duration(days: _atrasoDias));
      final desde = recentes.isBefore(inicioMes) ? recentes : inicioMes;
      final records = MoneyAccounts.withoutTransfers(
        await ServiceConfig.database.getAllRecordsInInterval(desde, now),
      ).whereType<Record>().toList();
      var upcoming = <Record>[];
      try {
        upcoming = PersonView.filter(
          await RecurrentRecordService().updateRecurrentRecords(
            DateTime(ate.year, ate.month, ate.day + 1).toUtc(),
          ),
        );
      } catch (_) {}
      EstimateLink.markMatches([...records, ...upcoming]);
      final bills = await DueBills.find(records, upcoming);
      for (final r in bills) {
        if (DueBills.daysUntil(r.dateTime) < -_atrasoDias) continue;
        if (dentro(r.dateTime)) {
          itens.add(AgendaItem._(r.dateTime, AgendaTipo.pagamento, record: r));
        }
      }
      final estimativas = [
        for (final r in upcoming)
          if (r.tags.contains(DinzoSyncService.estimateTag) &&
              (r.value ?? 0) < 0 &&
              r.estimateMatch == null &&
              !r.markedPaid &&
              DueBills.daysUntil(r.dateTime) >= 0 &&
              !bills.contains(r))
            r,
      ];
      for (final r in estimativas) {
        if (dentro(r.dateTime)) {
          itens.add(AgendaItem._(r.dateTime, AgendaTipo.estimativa, record: r));
        }
      }

      final painel = await DashboardCache.load();
      for (final b
          in painel?.upcomingBills(person: PersonView.current) ??
              const <UpcomingBill>[]) {
        if (dentro(b.dueDate)) {
          itens.add(AgendaItem._(b.dueDate, AgendaTipo.fatura, fatura: b));
        }
      }
      // Monthly, on its day (the last one in shorter months); not the ones
      // an estimate already shows.
      for (final s
          in painel?.activeSubscriptions(person: PersonView.current) ??
              const <ActiveSubscription>[]) {
        final diaCobranca = s.chargeDay;
        if (diaCobranca == null ||
            estimativas.any((e) => mesmaCobranca(s, e))) {
          continue;
        }
        for (
          var m = DateTime(de.year, de.month);
          !m.isAfter(ate);
          m = DateTime(m.year, m.month + 1)
        ) {
          final ultimo = DateTime(m.year, m.month + 1, 0).day;
          final d = DateTime(
            m.year,
            m.month,
            diaCobranca > ultimo ? ultimo : diaCobranca,
          );
          if (!d.isBefore(hoje) && dentro(d)) {
            itens.add(AgendaItem._(d, AgendaTipo.assinatura, assinatura: s));
          }
        }
      }
    }

    if (ApiClient.instance != null) {
      try {
        for (final l in await FamiliaApi.ocorrenciasDeLembrete(de, ate)) {
          itens.add(
            AgendaItem._(l.diaMostrado, AgendaTipo.lembrete, lembrete: l),
          );
        }
      } catch (_) {
        // Offline: the money still shows.
      }
    }
    return itens..sort(
      (a, b) => a.dia != b.dia
          ? a.dia.compareTo(b.dia)
          : a.tipo.index.compareTo(b.tipo.index),
    );
  }
}
