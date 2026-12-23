import 'package:aupp/dashboard/dashboard-data.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/records/merchant-brands.dart';

/// What "Próximos" on the Início lists, besides the bills: the same window
/// for everything, the rest of the month or the next [dias] days (on the
/// 29th, what is due on the 3rd).
class Proximos {
  static const dias = 7;
}

DateTime _dia(DateTime d) => DateTime(d.year, d.month, d.day);

int _diasAte(DateTime dia, DateTime hoje) =>
    _dia(dia).difference(_dia(hoje)).inDays;

/// Whether [dia] is still this month or within [Proximos.dias] of [hoje].
bool naJanela(DateTime dia, DateTime hoje) =>
    _diasAte(dia, hoje) <= Proximos.dias ||
    (dia.year == hoje.year && dia.month == hoje.month);

/// The estimates still to come in the window: an expense, not paid, not
/// already paired with the real record.
List<Record> estimativasNaJanela(Iterable<Record> upcoming, DateTime hoje) => [
  for (final r in upcoming)
    if (r.tags.contains(DinzoSyncService.estimateTag) &&
        (r.value ?? 0) < 0 &&
        r.estimateMatch == null &&
        !r.markedPaid &&
        _diasAte(r.dateTime, hoje) >= 0 &&
        naJanela(r.dateTime, hoje))
      r,
];

String _so(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

/// Whether [s] is the same thing as [estimativa]: the same brand, or one
/// name inside the other.
bool mesmaCobranca(ActiveSubscription s, Record estimativa) {
  final marca = MerchantBrands.ofText(s.name)?.id;
  if (marca != null && marca == MerchantBrands.of(estimativa)?.id) return true;
  final a = _so(s.name);
  final b = _so(estimativa.title ?? '');
  return a.isNotEmpty && b.isNotEmpty && (a.contains(b) || b.contains(a));
}

/// The subscriptions charged in the window, but not the ones an estimate in
/// [estimativas] already shows.
List<ActiveSubscription> assinaturasNaJanela(
  Iterable<ActiveSubscription> subs,
  Iterable<Record> estimativas,
  DateTime hoje,
) => [
  for (final s in subs)
    if (s.nextCharge(hoje) case final dia?
        when naJanela(dia, hoje) &&
            !estimativas.any((e) => mesmaCobranca(s, e)))
      s,
];
