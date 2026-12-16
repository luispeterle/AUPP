import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/casa/casa-client.dart';

import 'dart:convert';

import 'package:aupp/services/local-blobs.dart';
import 'package:aupp/demo/demo-mode.dart';
import 'package:aupp/dinzo/dinzo-api.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/person-sync.dart';
import 'package:aupp/services/logger.dart';

/// A credit card bill due soon (computed from `/v1/cards/{id}/bills`).
class UpcomingBill {
  final String cardAccountId;
  final String cardTitle;

  /// Bank connector of the card (e.g. "C6 Bank"), for its logo.
  final String? connector;
  final double amount;
  final DateTime dueDate;
  final bool isEstimate;

  UpcomingBill({
    required this.cardAccountId,
    required this.cardTitle,
    required this.connector,
    required this.amount,
    required this.dueDate,
    required this.isEstimate,
  });
}

class ActiveSubscription {
  final String name;
  final double amount;
  final int? chargeDay;
  final String cadence;

  ActiveSubscription(this.name, this.amount, this.chargeDay, this.cadence);

  /// Next charge from the day of the month (monthly cadence assumed).
  DateTime? nextCharge(DateTime today) {
    if (chargeDay == null) return null;
    final day = DateTime(today.year, today.month, today.day);
    var next = DateTime(today.year, today.month, chargeDay!);
    if (next.isBefore(day))
      next = DateTime(today.year, today.month + 1, chargeDay!);
    return next;
  }
}

/// Dinzo data for the home screen, as raw API payloads so the cache can be
/// re-parsed by newer app versions. The totals are computed here from them
/// (the Dinzo's overview would mix everyone's), person by person.
class DashboardData {
  final List<Map<String, dynamic>> accounts;
  final List<Map<String, dynamic>> subscriptions;

  /// Each card's bills (`/v1/cards/{id}/bills`) from the day fetched to 30
  /// days later.
  final Map<String, List<Map<String, dynamic>>> bills;

  /// Dinzo user profile (`/v1/me`), for the greeting.
  final Map<String, dynamic> me;
  final DateTime fetchedAt;

  /// How far ahead the bills go, as in the Dinzo's overview.
  static const billsDays = 30;

  DashboardData({
    required this.accounts,
    required this.subscriptions,
    this.bills = const {},
    this.me = const {},
    required this.fetchedAt,
  });

  /// First name for the greeting: the person shown, when it is not the
  /// main one, else the Dinzo profile's.
  String? get firstName {
    final person = People.mainPerson;
    final profile = me['profile'] as Map<String, dynamic>? ?? me;
    final name =
        (person != People.mainId && People.several
                ? People.nameOf(person)
                : profile['name'] as String?)
            ?.trim();
    if (name == null || name.isEmpty) return null;
    return name.split(RegExp(r'\s+')).first;
  }

  bool _isOf(String? accountId, String? person) =>
      person == null || People.ownerOfAccount(accountId) == person;

  /// The cards' bills due from today to [billsDays] days on and not paid,
  /// [person]'s only when given: the overview's `next_bills`.
  List<UpcomingBill> upcomingBills({String? person, DateTime? now}) {
    final today = now ?? DateTime.now();
    final from = DateTime(today.year, today.month, today.day);
    final to = from.add(const Duration(days: billsDays));
    final byId = {for (final a in accounts) a['id'] as String: a};
    final result = <UpcomingBill>[];
    for (final MapEntry(key: cardId, value: rows) in bills.entries) {
      if (!_isOf(cardId, person)) continue;
      final account = byId[cardId];
      final openFinance = account?['open_finance'] as Map<String, dynamic>?;
      for (final b in rows) {
        final due = DateTime.tryParse('${b['due_date']}');
        if (due == null || due.isBefore(from) || due.isAfter(to)) continue;
        final left =
            (b['amount_due'] as num?)?.toDouble() ??
            (b['amount'] as num).toDouble();
        if (left <= 0) continue;
        result.add(
          UpcomingBill(
            cardAccountId: cardId,
            cardTitle: ((account?['title'] ?? b['description'] ?? '') as String)
                .trim(),
            connector: openFinance?['connector_name'] as String?,
            amount: (b['amount'] as num).toDouble(),
            dueDate: due,
            isEstimate: b['amount_is_estimate'] as bool? ?? false,
          ),
        );
      }
    }
    return result..sort((a, b) => a.dueDate.compareTo(b.dueDate));
  }

  /// [upcomingBills], summed: the overview's `open_bills_total`.
  double openBillsTotal({String? person, DateTime? now}) => upcomingBills(
    person: person,
    now: now,
  ).fold(0.0, (sum, b) => sum + b.amount);

  /// Subscriptions still running (not cancelled or rejected), [person]'s
  /// only when given.
  List<ActiveSubscription> activeSubscriptions({String? person}) =>
      subscriptions
          .where((s) => !const {'CANCELLED', 'REJECTED'}.contains(s['status']))
          .where((s) => _isOf(s['account_id'] as String?, person))
          .map(
            (s) => ActiveSubscription(
              (s['merchant_name'] as String? ?? '').trim(),
              (s['amount'] as num).toDouble(),
              s['charge_day'] as int?,
              s['cadence'] as String? ?? '',
            ),
          )
          .toList();

  Map<String, dynamic> toJson() => {
    'bills': bills,
    'accounts': accounts,
    'subscriptions': subscriptions,
    'me': me,
    'fetchedAt': fetchedAt.toIso8601String(),
  };

  factory DashboardData.fromJson(Map<String, dynamic> json) => DashboardData(
    bills: json['bills'] is Map
        ? {
            for (final e in (json['bills'] as Map).entries)
              '${e.key}': (e.value as List).cast<Map<String, dynamic>>(),
          }
        : _billsOfOverview(json['overview']),
    accounts: (json['accounts'] as List).cast<Map<String, dynamic>>(),
    subscriptions: (json['subscriptions'] as List).cast<Map<String, dynamic>>(),
    me: (json['me'] as Map<String, dynamic>?) ?? const {},
    fetchedAt: DateTime.parse(json['fetchedAt'] as String),
  );

  /// A cache from before the bills were read card by card: its overview's
  /// `next_bills`, as bills of each card.
  static Map<String, List<Map<String, dynamic>>> _billsOfOverview(
    Object? overview,
  ) {
    final result = <String, List<Map<String, dynamic>>>{};
    if (overview is! Map) return result;
    for (final b
        in ((overview['next_bills'] as List?) ?? const [])
            .cast<Map<String, dynamic>>()) {
      result.putIfAbsent(b['card_account_id'] as String, () => []).add({
        'due_date': b['due_date'],
        'amount': b['amount'],
        'amount_due': b['amount'],
        'amount_is_estimate': b['amount_is_estimate'],
        'description': b['description'],
      });
    }
    return result;
  }
}

/// Local copy of the home-screen data; refreshed in the background whenever
/// the home screen is shown (read-only: nothing is imported).
class DashboardCache {
  static final _logger = Logger.withClass(DashboardCache);
  static const _fileName = 'dinzo_dashboard.json';

  /// Automatic refreshes happen once a day (Dinzo allows 5,000 requests a
  /// day); the refresh button always fetches.
  static bool fetchedToday(DateTime? last) {
    if (last == null) return false;
    final now = DateTime.now();
    return last.year == now.year &&
        last.month == now.month &&
        last.day == now.day;
  }

  static Future<BlobFile> _file() async => const BlobFile(_fileName);

  /// The copy last read or stored, for screens that must not wait for the
  /// disk: with the network half dead, Dart's file reads queue behind the
  /// DNS lookups of every sync (same thread pool), for as long as they take.
  static DashboardData? get last => _last;
  static DashboardData? _last;

  /// Uses [data] from now on, without saving it.
  static void use(DashboardData? data) => _last = data;

  static Future<DashboardData?> load() async {
    // With the home server, the copy it keeps.
    if (CasaClient.instance != null) {
      final raw = SpacePrefs.getString('dinzo:painel');
      return _last = raw == null
          ? null
          : DashboardData.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    }
    try {
      final file = await _file();
      if (!await file.exists()) return null;
      return _last = DashboardData.fromJson(
        jsonDecode(await file.readAsString()) as Map<String, dynamic>,
      );
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to read the dashboard cache');
      return null;
    }
  }

  static Future<void> store(DashboardData data) async {
    _last = data;
    final file = await _file();
    await file.writeAsString(jsonEncode(data.toJson()));
  }

  static Future<DashboardData> refresh() async {
    // The demo's data is made up once, at its start: nothing to fetch.
    if (DemoMode.active) {
      final cached = await load();
      if (cached != null) return cached;
    }
    final key = DinzoSyncService.apiKey;
    if (key == null) {
      throw DinzoApiException(
        null,
        'missing_key',
        'Chave da API não configurada',
      );
    }
    final api = DinzoApi(key);
    try {
      final accounts = await api.accountsRaw();
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final bills = <String, List<Map<String, dynamic>>>{};
      for (final a in accounts) {
        if (a['type'] != 'CREDIT' || a['archived'] == true) continue;
        if (!PersonSync.installSees(a['id'] as String?)) continue;
        bills[a['id'] as String] = await api.cardBills(
          a['id'] as String,
          today,
          today.add(const Duration(days: DashboardData.billsDays)),
        );
      }
      final data = DashboardData(
        accounts: accounts,
        bills: bills,
        subscriptions: [
          for (final s in await api.subscriptions())
            if (PersonSync.installSees(s['account_id'] as String?)) s,
        ],
        me: await api.me(),
        fetchedAt: now,
      );
      await store(data);
      return data;
    } finally {
      api.close();
    }
  }
}
