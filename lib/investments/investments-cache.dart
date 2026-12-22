import 'package:aupp/people/spaces.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/api/api-client.dart';

import 'dart:async';
import 'dart:convert';

import 'package:aupp/services/local-blobs.dart';
import 'package:flutter/foundation.dart';
import 'package:aupp/dinzo/dinzo-auto-sync.dart';
import 'package:aupp/dinzo/dinzo-api.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/dinzo/dinzo-taxes.dart';
import 'package:aupp/services/logger.dart';
import 'package:aupp/dinzo/daily-money.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/person-view.dart';

/// Everything the Investments tab shows, as last fetched from Dinzo.
class InvestmentsSnapshot {
  final List<DinzoInvestment> investments;

  /// B3 dividends/JCP paid in the last 12 months (empty without stocks).
  final List<Map<String, dynamic>> income;
  final double bankBalance;
  final double cardDebt;

  /// The accounts the balances came from, so each person's can be told.
  final List<DinzoAccount> accounts;

  /// False when an account came without a balance ([DinzoBalances.complete]):
  /// the totals above miss it.
  final bool balancesComplete;
  final DateTime fetchedAt;

  InvestmentsSnapshot({
    required this.investments,
    required this.income,
    required this.bankBalance,
    required this.cardDebt,
    this.accounts = const [],
    this.balancesComplete = true,
    required this.fetchedAt,
  });

  /// Only [person]'s positions, balances and income; all of it for null.
  InvestmentsSnapshot forPerson(String? person) {
    if (person == null || !People.several) {
      return this;
    }
    final mine = DailyMoney.positionsOf(investments, person);
    final codes = {for (final i in mine) ?i.code?.toUpperCase()};
    final balances = accounts.isEmpty
        ? null
        : DailyMoney.balances(accounts, investments, person: person);
    return InvestmentsSnapshot(
      investments: mine,
      income: [
        for (final m in income)
          if (codes.contains('${m['ticker'] ?? m['code'] ?? ''}'.toUpperCase()))
            m,
      ],
      bankBalance: balances == null
          ? bankBalance
          : balances.bank + balances.atBrokers,
      cardDebt: balances?.cardDebt ?? cardDebt,
      accounts: [
        for (final a in accounts)
          if (People.ownerOfAccount(a.id) == person) a,
      ],
      balancesComplete: balances?.complete ?? balancesComplete,
      fetchedAt: fetchedAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'investments': investments.map((i) => i.raw).toList(),
    'income': income,
    'bankBalance': bankBalance,
    'cardDebt': cardDebt,
    'accounts': [for (final a in accounts) a.raw],
    'balancesComplete': balancesComplete,
    'fetchedAt': fetchedAt.toIso8601String(),
  };

  factory InvestmentsSnapshot.fromJson(Map<String, dynamic> json) =>
      InvestmentsSnapshot(
        investments: (json['investments'] as List)
            .map((i) => DinzoInvestment.fromJson(i as Map<String, dynamic>))
            .toList(),
        income: ((json['income'] as List?) ?? const [])
            .cast<Map<String, dynamic>>(),
        bankBalance: (json['bankBalance'] as num).toDouble(),
        cardDebt: (json['cardDebt'] as num).toDouble(),
        accounts: [
          for (final a in (json['accounts'] as List?) ?? const [])
            DinzoAccount.fromJson(a as Map<String, dynamic>),
        ],
        balancesComplete: json['balancesComplete'] as bool? ?? true,
        fetchedAt: DateTime.parse(json['fetchedAt'] as String),
      );
}

/// The Dinzo investment data the home server keeps (`dinzo:carteira`), in
/// this install's own space: the owner's has everyone's, another person's
/// only hers, whatever space is on screen.
class InvestmentsCache {
  static Future<InvestmentsSnapshot?> load() async {
    final raw = Spaces.runInSpaceSync(
      Spaces.home,
      () => SpacePrefs.getString('dinzo:carteira'),
    );
    return raw == null
        ? null
        : InvestmentsSnapshot.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  /// [load], with only what the person shown has ([PersonView]): her
  /// positions, her accounts' balances and the income of her assets. What
  /// the screens use; the money rules read everything ([load]).
  static Future<InvestmentsSnapshot?> loadForView() =>
      loadFor(PersonView.current);

  /// [load], with only [person]'s (everyone's for null).
  static Future<InvestmentsSnapshot?> loadFor(String? person) async =>
      (await load())?.forPerson(person);

  /// Bumped when the positions change: the pages built from them stay open
  /// and must load them again.
  static final revision = ValueNotifier<int>(0);

  /// Asks the server to fetch them from the Dinzo now.
  static Future<InvestmentsSnapshot> refresh() async {
    await DinzoSyncService.refreshOnServer();
    final snapshot = await load();
    if (snapshot == null) {
      throw DinzoApiException(
        null,
        'empty',
        'O servidor não trouxe as posições',
      );
    }
    return snapshot;
  }
}
