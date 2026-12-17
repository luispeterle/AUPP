import 'dart:convert';

import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/records/refund-link.dart';
import 'package:aupp/services/logger.dart';
import 'package:aupp/services/service-config.dart';

/// An IOF charge linked to the purchase it taxes ([Record.iofLink], on the
/// IOF). In the Extrato the purchase shows both together and the IOF leaves
/// the list; both still count, each in its own category. Linking renames the
/// IOF "IOF <purchase>", in Dinzo too. One purchase may have several.
class IofLink {
  static final _logger = Logger.withClass(IofLink);

  final RefundRef purchase;

  IofLink(this.purchase);

  String encode() => jsonEncode({'compra': purchase.toJson()});

  static IofLink? decode(String? json) {
    if (json == null) return null;
    try {
      final m = jsonDecode(json) as Map<String, dynamic>;
      return IofLink(RefundRef.fromJson(m['compra'] as Map<String, dynamic>));
    } catch (_) {
      return null;
    }
  }

  static final _word = RegExp(r'\biof\b', caseSensitive: false);

  /// How far, in days, the purchase may be from its IOF.
  static const days = 2;

  /// IOF that no purchase brings: late payment, revolving credit, loans.
  static final _notOfAPurchase = RegExp(
    r'atraso|rotativo|renegocia|financ|parcelamento|saque|empr[eé]stimo|'
    r'cheque especial|juros',
    caseSensitive: false,
  );

  static bool looksLikeIof(Record r) => _word.hasMatch(r.title ?? '');

  /// Named IOF and brought by a purchase.
  static bool _ofAPurchase(Record r) =>
      looksLikeIof(r) && !_notOfAPurchase.hasMatch(r.title ?? '');

  static bool _stored(Record r) =>
      r.id != null &&
      !r.isFutureRecord &&
      !r.otherCardView &&
      !r.isTransfer &&
      !r.isSplitPart &&
      (r.value ?? 0) < 0;

  /// A stored charge named IOF, not linked yet.
  static bool canLink(Record r) =>
      _stored(r) && r.iofLink == null && _ofAPurchase(r);

  /// What the IOF counts: nothing once all of it came back
  /// ([Record.isRefundPair]).
  static double amountOf(Record iof) => iof.isRefundPair ? 0 : iof.value ?? 0;

  /// The purchase with its IOF ([Record.iofParts]).
  static double totalOf(Record purchase) => purchase.iofParts.fold(
    purchase.value ?? 0,
    (sum, iof) => sum + amountOf(iof),
  );

  /// Joins each linked IOF in [records] to its purchase there.
  static void markParts(Iterable<Record?> records) {
    final all = records.whereType<Record>().toList();
    for (final r in all) {
      r.iofParts = const [];
    }
    for (final iof in all) {
      final link = decode(iof.iofLink);
      if (link == null) continue;
      for (final p in all) {
        if (identical(p, iof) || !link.purchase.matches(p)) continue;
        p.iofParts = [...p.iofParts, iof];
        break;
      }
    }
  }

  /// [listed] without the IOF charges whose purchase is listed too.
  static List<Record?> withoutJoined(List<Record?> listed) {
    final joined = Set<Record>.identity();
    for (final r in listed.whereType<Record>()) {
      joined.addAll(r.iofParts);
    }
    if (joined.isEmpty) return listed;
    return [
      for (final r in listed)
        if (r == null || !joined.contains(r)) r,
    ];
  }

  static DateTime _day(Record r) {
    final d = r.dateTime;
    return DateTime.utc(d.year, d.month, d.day);
  }

  static int _daysApart(Record a, Record b) =>
      _day(a).difference(_day(b)).inDays.abs();

  /// The purchases [iof] may tax among [records]: up to [days] away, the
  /// same day first, then the closest.
  static List<Record> rank(Record iof, Iterable<Record?> records) {
    final list = [
      for (final r in records.whereType<Record>())
        if (r.id != iof.id &&
            _stored(r) &&
            r.iofLink == null &&
            !looksLikeIof(r) &&
            _daysApart(r, iof) <= days)
          r,
    ];
    list.sort((a, b) {
      final d = _daysApart(a, iof).compareTo(_daysApart(b, iof));
      if (d != 0) return d;
      return a.utcDateTime
          .difference(iof.utcDateTime)
          .abs()
          .compareTo(b.utcDateTime.difference(iof.utcDateTime).abs());
    });
    return list;
  }

  static Future<List<Record?>> _around(DateTime at, int span) {
    final day = DateTime(at.year, at.month, at.day);
    return ServiceConfig.database.getAllRecordsInInterval(
      day.subtract(Duration(days: span)),
      day.add(Duration(days: span + 1)),
    );
  }

  static Future<List<Record>> candidates(Record iof) async =>
      rank(iof, await _around(iof.dateTime, days));

  /// The name the IOF takes: "IOF" and the purchase's.
  static String nameFor(Record purchase) {
    final title = purchase.title?.trim();
    final name = title == null || title.isEmpty
        ? purchase.category?.name ?? ''
        : title;
    return 'IOF $name'.trim();
  }

  /// Links [iof] to [purchase] and renames it after it (Dinzo too). False
  /// when the rename didn't reach Dinzo (the link itself is saved).
  static Future<bool> link(Record iof, Record purchase) async {
    final db = ServiceConfig.database;
    final i = await db.getRecordById(iof.id!);
    final p = await db.getRecordById(purchase.id!);
    if (i == null || p == null || !canLink(i)) return true;
    i.iofLink = IofLink(RefundRef.of(p)).encode();
    final name = nameFor(p);
    final rename = name != i.title;
    if (rename) i.title = name;
    await db.updateRecordById(i.id, i);
    _logger.info('IOF ${i.id} linked to ${p.id} "${p.title}"');
    if (rename &&
        i.dinzoId != null &&
        !DinzoSyncService.isSynthetic(i.dinzoId)) {
      try {
        await DinzoSyncService.pushTitle(i);
      } catch (e, st) {
        _logger.handle(e, st, 'Failed to rename IOF ${i.id} in Dinzo');
        return false;
      }
    }
    return true;
  }

  /// The IOF goes back to the Extrato on its own (keeps its name).
  static Future<void> unlink(Record iof) async {
    final db = ServiceConfig.database;
    final i = await db.getRecordById(iof.id!);
    if (i == null) return;
    i.iofLink = null;
    await db.updateRecordById(i.id, i);
    _logger.info('IOF ${i.id} unlinked');
  }

  /// The purchase [iof] taxes, if it is still there.
  static Future<Record?> purchaseOf(Record iof) async {
    final ref = decode(iof.iofLink)?.purchase;
    if (ref == null) return null;
    for (final r in (await _around(ref.utc.toLocal(), 1)).whereType<Record>()) {
      if (r.id != iof.id && ref.matches(r)) return r;
    }
    return null;
  }

  /// The IOF charges linked to [purchase].
  static Future<List<Record>> chargesOf(Record purchase) async => [
    for (final r in (await _around(
      purchase.dateTime,
      days,
    )).whereType<Record>())
      if (r.id != purchase.id &&
          (decode(r.iofLink)?.purchase.matches(purchase) ?? false))
        r,
  ];
}
