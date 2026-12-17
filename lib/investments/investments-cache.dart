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

  /// Daily totals: {date, total, by_type}. No longer fetched (no screen
  /// read it, and the Dinzo's mix everyone's); kept so old caches still read.
  final List<Map<String, dynamic>> history;

  /// B3 dividends/JCP paid in the last 12 months (empty without stocks).
  final List<Map<String, dynamic>> income;
  final double bankBalance;
  final double cardDebt;

  /// The accounts the balances came from, so each person's can be told.
  /// Empty in a cache from before they were kept.
  final List<DinzoAccount> accounts;

  /// False when an account came without a balance ([DinzoBalances.complete]):
  /// the totals above miss it.
  final bool balancesComplete;
  final DateTime fetchedAt;

  InvestmentsSnapshot({
    required this.investments,
    required this.history,
    required this.income,
    required this.bankBalance,
    required this.cardDebt,
    this.accounts = const [],
    this.balancesComplete = true,
    required this.fetchedAt,
  });

  /// Only [person]'s positions, balances and income; all of it for null (or
  /// when the accounts were not kept, an old cache).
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
      history: const [],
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
    'history': history,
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
        history: (json['history'] as List).cast<Map<String, dynamic>>(),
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

/// Local copy of the Dinzo investment data, so the tab opens instantly and
/// offline. Refreshed by every sync and by the tab's refresh button. Derived
/// data: not part of backups.
class InvestmentsCache {
  static final _logger = Logger.withClass(InvestmentsCache);
  static const _fileName = 'dinzo_investments.json';

  static Future<BlobFile> _file() async => const BlobFile(_fileName);

  static Future<InvestmentsSnapshot?> load() async {
    // With the home server, the copy it keeps (it fetches the positions)
    // in this install's own space: the owner's has everyone's, another
    // person's only hers, whatever space is on screen.
    if (ApiClient.instance != null) {
      final raw = Spaces.runInSpaceSync(
        Spaces.home,
        () => SpacePrefs.getString('dinzo:carteira'),
      );
      return raw == null
          ? null
          : InvestmentsSnapshot.fromJson(
              jsonDecode(raw) as Map<String, dynamic>,
            );
    }
    try {
      final file = await _file();
      if (!await file.exists()) return null;
      return InvestmentsSnapshot.fromJson(
        jsonDecode(await file.readAsString()) as Map<String, dynamic>,
      );
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to read the investments cache');
      return null;
    }
  }

  /// [load], with only what the person shown has ([PersonView]): her
  /// positions, her accounts' balances and the income of her assets. What
  /// the screens use; the money rules read everything ([load]).
  static Future<InvestmentsSnapshot?> loadForView() =>
      loadFor(PersonView.current);

  /// [load], with only [person]'s (everyone's for null).
  static Future<InvestmentsSnapshot?> loadFor(String? person) async =>
      (await load())?.forPerson(person);

  /// Bumped on every save: the pages built from the positions stay open
  /// while a sync brings new ones and must load them again.
  static final revision = ValueNotifier<int>(0);

  static Future<void> save(InvestmentsSnapshot snapshot) async {
    final file = await _file();
    await file.writeAsString(jsonEncode(snapshot.toJson()));
    await DailyMoney.refreshFromCache();
    revision.value++;
  }

  static const _pendingName = 'dinzo_investments_pending.json';

  static Future<BlobFile> _pendingFile() async => const BlobFile(_pendingName);

  static String _today() => DateTime.now().toIso8601String().substring(0, 10);

  /// A refresh started today and not finished (closed app, no network,
  /// Dinzo limit): the next one continues from there.
  static Future<bool> hasPending() async {
    try {
      final file = await _pendingFile();
      if (!await file.exists()) return false;
      final json = jsonDecode(await file.readAsString());
      return json['day'] == _today();
    } catch (_) {
      return false;
    }
  }

  static Completer<List<DinzoInvestment>>? _fetching;

  /// Progress of the positions fetch, for the sync notification.
  static final ValueNotifier<DinzoAutoSyncStatus?> status = ValueNotifier(null);

  /// Every position with its movements, one request per position. Progress
  /// is saved after each one, so a fetch interrupted today continues where
  /// it stopped; [restart] (the refresh button) starts over.
  static Future<List<DinzoInvestment>> fetch(
    DinzoApi api, {
    bool restart = false,
  }) async {
    if (_fetching != null) return _fetching!.future;
    final fetching = _fetching = Completer<List<DinzoInvestment>>();
    fetching.future.ignore();
    try {
      final file = await _pendingFile();
      Map<String, dynamic>? pending;
      if (!restart && await hasPending()) {
        pending = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      }
      final ids =
          (pending?['ids'] as List?)?.cast<String>() ??
          await api.investmentIds();
      final details = <String, dynamic>{
        ...?(pending?['details'] as Map<String, dynamic>?),
      };
      if (pending != null) {
        _logger.info(
          'Resuming investments fetch: ${details.length}/${ids.length} done',
        );
      }
      void progress() => status.value = DinzoAutoSyncStatus(
        DinzoAutoSyncState.running,
        'Lendo posições: ${details.length}/${ids.length}',
        done: details.length,
        total: ids.length,
      );
      progress();
      for (final id in ids) {
        if (details.containsKey(id)) continue;
        details[id] = await api.investment(id);
        await file.writeAsString(
          jsonEncode({'day': _today(), 'ids': ids, 'details': details}),
        );
        progress();
      }
      if (await file.exists()) await file.delete();
      final result = await withBrokers(api, [
        for (final id in ids)
          DinzoInvestment.fromJson(details[id] as Map<String, dynamic>),
      ]);
      final total = result.fold<double>(0, (s, i) => s + i.balance);
      status.value = DinzoAutoSyncStatus(
        DinzoAutoSyncState.applied,
        '${result.length} posições atualizadas · R\$ '
        '${total.toStringAsFixed(2).replaceAll('.', ',')}',
      );
      fetching.complete(result);
      return result;
    } catch (e, st) {
      status.value = DinzoAutoSyncStatus(
        DinzoAutoSyncState.failed,
        e is DinzoApiException
            ? 'Parou: ${e.message}. Continua de onde parou na próxima vez.'
            : 'Parou ($e). Continua de onde parou na próxima vez.',
      );
      fetching.completeError(e, st);
      rethrow;
    } finally {
      _fetching = null;
    }
  }

  /// Dinzo's REST positions don't say where they're held: the bank comes
  /// from the MCP ([DinzoApi.investmentConnectors], one request). If that
  /// fails, the previous cache's banks are kept.
  static Future<List<DinzoInvestment>> withBrokers(
    DinzoApi api,
    List<DinzoInvestment> investments,
  ) async {
    Map<String, ({String? connectionId, String connector})> brokers;
    try {
      brokers = await api.investmentConnectors();
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to read where the investments are held');
      brokers = {
        for (final inv in (await load())?.investments ?? <DinzoInvestment>[])
          if (inv.broker != null) ...{
            '${inv.raw['id']}': (
              connectionId: inv.connectionId,
              connector: inv.broker!,
            ),
            inv.assetKey: (
              connectionId: inv.connectionId,
              connector: inv.broker!,
            ),
          },
      };
    }
    return [
      for (final inv in investments)
        if (brokers['${inv.raw['id']}'] ?? brokers[inv.assetKey]
            case final where?)
          DinzoInvestment.fromJson({
            ...inv.raw,
            'broker': where.connector,
            'broker_connection': ?where.connectionId,
          })
        else
          inv,
    ];
  }

  /// On app open/resume: finishes a refresh left halfway today.
  static Future<void> resumePending() async {
    if (ApiClient.instance != null) return;
    if (DinzoSyncService.apiKey == null || !await hasPending()) return;
    try {
      await refresh();
    } catch (e, st) {
      _logger.handle(e, st, 'Resuming the investments refresh failed');
    }
  }

  /// Fetches investments, history, income and balances from Dinzo.
  /// [restart] drops a refresh left halfway instead of continuing it.
  static Future<InvestmentsSnapshot> refresh({bool restart = false}) async {
    if (ApiClient.instance != null) {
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
      // Whose each account is, before each person's money is recomputed.
      await ConnectionsCache.store(await api.connections());
      final accounts = await api.accounts();
      final investments = await fetch(api, restart: restart);
      final balances = DailyMoney.balances(accounts, investments, person: null);
      final now = DateTime.now();
      final snapshot = InvestmentsSnapshot(
        investments: investments,
        history: const [],
        income: await api.investmentIncome(
          DateTime(now.year - 1, now.month, now.day),
          now,
        ),
        bankBalance: balances.bank,
        cardDebt: balances.cardDebt,
        accounts: accounts,
        balancesComplete: balances.complete,
        fetchedAt: now,
      );
      await save(snapshot);
      return snapshot;
    } finally {
      api.close();
    }
  }
}
