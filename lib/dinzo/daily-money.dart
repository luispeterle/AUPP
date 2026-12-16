import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:aupp/components/known-tags.dart';
import 'package:aupp/investments/investments-analytics.dart';
import 'package:aupp/investments/investments-cache.dart';
import 'package:aupp/models/category.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/person-sync.dart';
import 'package:aupp/people/person-wallets.dart';
import 'package:aupp/services/automatic-writes.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/logger.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/services/total-wallets.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';

import 'dinzo-api.dart';
import 'dinzo-models.dart';
import 'dinzo-taxes.dart';

/// Which banks hold everyday money. The bank's choice goes for all it holds,
/// what comes later too; a kind of product there ([productOf]) can be the
/// other way, chosen by hand: stocks in an everyday bank as an investment, a
/// CDB at a broker as everyday money. Each bank starts by what it usually is.
class DailyBanks {
  /// Where money usually goes to be invested.
  static const brokers = {
    'BTG',
    'XP',
    'Rico',
    'Clear',
    'AUVP',
    'Modal',
    'Avenue',
    'Toro',
    'Genial',
    'Órama',
    'Warren',
    'Ágora',
    'Binance',
    'OKX',
  };

  /// Brokers of crypto: money sent there buys it, with no order to show.
  static const exchanges = {'Binance', 'OKX'};

  static Map<String, bool> get _choices {
    final raw = ServiceConfig.sharedPreferences?.getString(
      PreferencesKeys.dailyBanks,
    );
    if (raw == null) return {};
    try {
      return (jsonDecode(raw) as Map).cast<String, bool>();
    } catch (_) {
      return {};
    }
  }

  /// Bumped on every choice: the pages that split money from investments
  /// stay open and must split again.
  static final revision = ValueNotifier<int>(0);

  /// Where a person's choices for [bank] are kept, and what the functions
  /// below take as "bank": the bank's name for the main person of this
  /// install (as it always was), "<person>|<bank>" for anyone else. Each
  /// person chooses for her own accounts at that bank.
  static String keyFor(String bank, String person) =>
      person == People.mainPerson ? bank : '$person|$bank';

  /// [keyFor] with the person engine-style: null for the main person.
  static String keyOf(String bank, String? person) =>
      person == null ? bank : keyFor(bank, person);

  /// The bank's name in a [keyFor] key.
  static String bankOf(String key) {
    final bar = key.indexOf('|');
    return bar < 0 ? key : key.substring(bar + 1);
  }

  static bool isDaily(String bank) =>
      _choices[bank] ?? !brokers.contains(bankOf(bank));

  static Future<void> choose(String bank, bool daily) async {
    await ServiceConfig.sharedPreferences!.setString(
      PreferencesKeys.dailyBanks,
      jsonEncode({..._choices, bank: daily}),
    );
    revision.value++;
  }

  static Map<String, Map<String, bool>> get _productChoices {
    final raw = ServiceConfig.sharedPreferences?.getString(
      PreferencesKeys.dailyProducts,
    );
    if (raw == null) return {};
    try {
      return {
        for (final e in (jsonDecode(raw) as Map).entries)
          e.key as String: (e.value as Map).cast<String, bool>(),
      };
    } catch (_) {
      return {};
    }
  }

  /// Whether [product] in [bank] is everyday money.
  static bool holdsProduct(String bank, String product) =>
      _productChoices[bank]?[product] ?? isDaily(bank);

  /// Whether the product goes against its bank, by the user's hand.
  static bool isException(String bank, String product) =>
      holdsProduct(bank, product) != isDaily(bank);

  /// Choosing what the bank already is takes the exception away.
  static Future<void> chooseProduct(
    String bank,
    String product,
    bool daily,
  ) async {
    final all = _productChoices;
    final products = {...?all[bank]}..remove(product);
    if (daily != isDaily(bank)) products[product] = daily;
    if (products.isEmpty) {
      all.remove(bank);
    } else {
      all[bank] = products;
    }
    await _saveProducts(all);
  }

  /// Everything in [bank] follows it again.
  static Future<void> followBank(String bank) async {
    await _saveProducts(_productChoices..remove(bank));
  }

  static Future<void> _saveProducts(Map<String, Map<String, bool>> all) async {
    await ServiceConfig.sharedPreferences!.setString(
      PreferencesKeys.dailyProducts,
      jsonEncode(all),
    );
    revision.value++;
  }

  /// An account without a bank behind it was added by hand: it is everyday.
  static bool holdsAccount(DinzoAccount account) {
    final connector = account.connectorName;
    if (connector == null) return true;
    return isDaily(
      keyFor(
        KnownTag.bankIn(connector)?.name ?? connector,
        People.ownerOfAccount(account.id),
      ),
    );
  }
}

/// Money is what is not invested yet: every account, a broker's too, and
/// what the everyday banks hold as everyday money ([DailyBanks]), minus the
/// cards. All of it sits together in the banks, whatever it is for: the
/// wallets say what it is for, and the wallet to invest is what they leave.
/// So interest raises it, and an order executed (stocks, a Tesouro at a
/// broker) lowers it; sending money to a broker changes nothing. A stock
/// chosen as everyday money brings its price along: what it moves goes in
/// the month's adjustment, like interest.
class DailyMoney {
  static final _logger = Logger.withClass(DailyMoney);

  static const fixedIncomeType = 'FIXED_INCOME';
  static const adjustmentPrefix = 'livre:ajuste:';

  static bool isMoney(DinzoInvestment investment) => DailyBanks.holdsProduct(
    DailyBanks.keyFor(
      Institution.of(investment).name,
      People.ownerOfPosition(investment),
    ),
    productOf(investment),
  );

  /// How long money on its way ([inTransit]) is waited for: the positions
  /// show in a day or two, and one that never shows should not stay counted
  /// for good.
  static const inTransitDays = 10;

  static List<MoneyOnTheWay> get _sent {
    final raw = ServiceConfig.sharedPreferences?.getString(
      PreferencesKeys.dinzoInTransit,
    );
    if (raw == null) return const [];
    try {
      return (jsonDecode(raw) as List)
          .map(MoneyOnTheWay.fromJson)
          .nonNulls
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Keeps what a sync saw leave an everyday account into Tesouro, stocks or
  /// a CDB held as everyday money ([DinzoSyncEngine.onTheWayIn]), of the last
  /// [inTransitDays] days.
  static Future<void> rememberSent(
    List<MoneyOnTheWay> sent,
    DateTime today,
  ) async {
    final since = DateTime(today.year, today.month, today.day - inTransitDays);
    await ServiceConfig.sharedPreferences?.setString(
      PreferencesKeys.dinzoInTransit,
      jsonEncode([
        for (final m in sent)
          if (!m.since.isBefore(since)) m.toJson(),
      ]),
    );
  }

  /// What is still on its way, by bank and product: what left the accounts
  /// since the first of those days, less the positions of that product there
  /// bought since then, by what they hold or what was bought there since
  /// (a CDB redeemed in part). Positions within 2% of it (the price moved)
  /// take it all; the difference goes in the month's adjustment, like
  /// interest. It is still money: [DinzoBalances.money] counts it.
  static List<MoneyOnTheWay> inTransit(
    Iterable<DinzoInvestment> investments, {
    DateTime? now,
    String? person,
  }) {
    final today = now ?? DateTime.now();
    final since = DateTime(today.year, today.month, today.day - inTransitDays);
    final groups = <(String, String), List<MoneyOnTheWay>>{};
    for (final m in _sent) {
      if (m.since.isBefore(since)) continue;
      if (person != null && (m.person ?? People.mainPerson) != person) {
        continue;
      }
      groups.putIfAbsent((m.bank, m.product), () => []).add(m);
    }
    final result = <MoneyOnTheWay>[];
    for (final MapEntry(key: (bank, product), value: moves) in groups.entries) {
      final first = moves
          .map((m) => m.since)
          .reduce((a, b) => a.isBefore(b) ? a : b);
      final sent = moves.fold(0.0, (sum, m) => sum + m.amount);
      final arrived = investments
          .where(
            (i) =>
                !i.archived &&
                isMoney(i) &&
                Institution.of(i).name == bank &&
                _sameKind(product, productOf(i)) &&
                _boughtSince(i, first),
          )
          .fold(0.0, (sum, i) => sum + max(i.balance, _paidSince(i, first)));
      if (arrived >= sent * 0.98) continue;
      result.add(
        MoneyOnTheWay(bank, product, first, sent - arrived, person: person),
      );
    }
    return result;
  }

  /// Stocks bought may come as a share, an ETF or a FII.
  static bool _sameKind(String sent, String held) =>
      sent == held || (sent == 'Ações' && const {'ETF', 'FII'}.contains(held));

  static bool _boughtSince(DinzoInvestment inv, DateTime day) {
    final from = DateTime(day.year, day.month, day.day - 1);
    return [
          inv.purchaseDate,
          for (final m in inv.movements)
            if (m.type == 'BUY') m.date,
        ]
        .map((d) => d == null ? null : DateTime.tryParse(d))
        .nonNulls
        .any((d) => !DateTime(d.year, d.month, d.day).isBefore(from));
  }

  /// What [inv] was bought for since the day before [day].
  static double _paidSince(DinzoInvestment inv, DateTime day) {
    final from = DateTime(day.year, day.month, day.day - 1);
    return inv.movements
        .where(
          (m) =>
              m.type == 'BUY' &&
              !(DateTime.tryParse(m.date)?.isBefore(from) ?? true),
        )
        .fold(0.0, (sum, m) => sum + (m.amount ?? 0));
  }

  /// [inTransit], summed.
  static double onTheWay(
    Iterable<DinzoInvestment> investments, {
    String? person,
  }) => inTransit(
    investments,
    person: person,
  ).fold(0.0, (sum, m) => sum + m.amount);

  /// Whether each person's money can be told apart: with one person always;
  /// with more, only when the connections are known here and every position
  /// with a bank says which connection holds it (a cache from before they
  /// were kept does not). Otherwise someone's money would be counted as the
  /// first person's.
  static bool canSplit(Iterable<DinzoInvestment> positions) =>
      !People.several ||
      (ConnectionsCache.last.isNotEmpty &&
          positions.every(
            (i) => i.archived || i.broker == null || i.connectionId != null,
          ));

  /// The positions of [person].
  static List<DinzoInvestment> positionsOf(
    Iterable<DinzoInvestment> investments,
    String person,
  ) => [
    for (final i in investments)
      if (People.ownerOfPosition(i) == person) i,
  ];

  /// What is parked in the everyday banks as everyday money.
  static double parkedIn(Iterable<DinzoInvestment> investments) => investments
      .where((i) => !i.archived && isMoney(i))
      .fold<double>(0, (sum, i) => sum + i.balance);

  /// A sync has already brought the history: the first one must bring it all.
  static Future<bool> started() async {
    final db = await SqliteDatabase.instance.database;
    if (db == null) return false;
    final rows = await db.rawQuery(
      "SELECT 1 FROM records WHERE dinzo_id IS NOT NULL "
      "AND dinzo_id NOT LIKE 'livre:%' LIMIT 1",
    );
    return rows.isNotEmpty;
  }

  /// A sync has already brought [person]'s records (someone else than the
  /// main person: their wallets have her id).
  static Future<bool> startedFor(String person) async {
    final db = await SqliteDatabase.instance.database;
    if (db == null) return false;
    final rows = await db.rawQuery(
      'SELECT 1 FROM records r JOIN wallets w ON r.wallet_id = w.id '
      "WHERE r.dinzo_id IS NOT NULL AND r.dinzo_id NOT LIKE 'livre:%' "
      'AND w.person = ? LIMIT 1',
      [person],
    );
    return rows.isNotEmpty;
  }

  /// First day of the oldest month with an adjustment: since then the
  /// difference between the banks and the wallets is explained month by
  /// month; before it, it is inside the wallets' starting balances. Null
  /// before the first one (the first sync).
  static Future<DateTime?> adjustedSince({String? person}) async {
    final db = await SqliteDatabase.instance.database;
    if (db == null) return null;
    final who = person ?? People.mainPerson;
    final rows = who == People.mainPerson
        ? await db.rawQuery(
            'SELECT MIN(dinzo_id) AS id FROM records WHERE dinzo_id GLOB ?',
            ['$adjustmentPrefix[0-9][0-9][0-9][0-9]-[0-9][0-9]'],
          )
        : await db.rawQuery(
            'SELECT MIN(dinzo_id) AS id FROM records WHERE dinzo_id LIKE ?',
            ['$adjustmentPrefix$who:%'],
          );
    final id = rows.first['id'] as String?;
    final month = id == null
        ? null
        : RegExp(r'(\d{4})-(\d{2})$').firstMatch(id);
    if (month == null) return null;
    return DateTime(int.parse(month[1]!), int.parse(month[2]!));
  }

  /// The id of [person]'s adjustment of [month]'s month: the main person's
  /// keeps the id it always had.
  static String adjustmentId(String person, DateTime month) {
    final m = '${month.year}-${month.month.toString().padLeft(2, '0')}';
    return person == People.mainPerson
        ? '$adjustmentPrefix$m'
        : '$adjustmentPrefix$person:$m';
  }

  /// The wallet to invest, once the first sync has made it.
  static Future<int?> toInvestWalletId() async {
    return (await PersonWallets.toInvestOf(People.mainPerson))?.id;
  }

  /// Leaves in the wallet to invest what [money] has beyond the other wallets.
  /// The difference goes in one entry per month, where a hole shows up. On the
  /// very first sync ([spendable]) there is nothing to explain: the default
  /// wallet starts at the accounts minus the cards, and that wallet at the rest.
  static Future<void> reconcile(
    double money, {
    String? person,
    double? spendable,
    DateTime? now,
  }) async {
    if (SqliteDatabase.readOnly) return;
    final db = ServiceConfig.database;
    final today = now ?? DateTime.now();
    final who = person ?? People.mainPerson;
    final isMain = who == People.mainPerson;
    if (isMain && (await db.getDefaultWallet())?.id == null) return;
    await AutomaticWrites.run(() async {
      final defaultWallet = await PersonWallets.ensure(who);
      // Only [who]'s wallets: the other people's are in their own banks.
      Future<List<Wallet>> theirs() async => [
        for (final w in await db.getWalletsBalanceAsOf(today))
          if (PersonWallets.personOf(w) == who) w,
      ];
      var wallets = await theirs();
      if (!wallets.any((w) => w.isInvestmentReserve && !w.isArchived)) {
        await db.addWallet(
          Wallet(
            Wallet.toInvestName,
            kind: WalletKind.toInvest,
            iconCodePoint: FontAwesomeIcons.seedling.data.codePoint,
            sortOrder: wallets.length,
            person: isMain ? null : who,
          ),
        );
      }
      if (spendable != null) {
        final current = wallets.firstWhere((w) => w.id == defaultWallet.id);
        defaultWallet.initialAmount +=
            spendable - (current.balance ?? current.initialAmount);
        await db.updateWallet(defaultWallet.id!, defaultWallet);
      }
      wallets = await theirs();
      Wallet? toInvest;
      var claimed = 0.0;
      for (final w in wallets) {
        if (w.isInvestmentReserve && !w.isArchived && toInvest == null) {
          toInvest = w;
        } else if (w.id == defaultWallet.id ||
            !TotalWallets.includes(w, defaultWallet.id)) {
          // The other spending wallets (cash, food allowance) are not in the
          // banks that [money] comes from.
          claimed += w.balance ?? w.initialAmount;
        }
      }
      if (toInvest == null) return;
      final difference =
          money - claimed - (toInvest.balance ?? toInvest.initialAmount);
      if (difference.abs() < 0.005) return;
      if (spendable != null) {
        toInvest.initialAmount += difference;
        await db.updateWallet(toInvest.id!, toInvest);
      } else {
        await _adjust(toInvest, difference, today, who);
      }
    });
  }

  static Future<void> _adjust(
    Wallet wallet,
    double difference,
    DateTime today,
    String person,
  ) async {
    final sqlite = (await SqliteDatabase.instance.database)!;
    await SqliteDatabase.ensureCategory(sqlite, Category.adjustment());
    final db = ServiceConfig.database;
    final id = adjustmentId(person, today);
    final rows = await sqlite.rawQuery(
      'SELECT id FROM records WHERE dinzo_id = ? LIMIT 1',
      [id],
    );
    final existing = rows.isEmpty
        ? null
        : await db.getRecordById(rows.first['id'] as int);
    final value = _round((existing?.value ?? 0) + difference);
    if (existing != null) {
      if (value.abs() < 0.005) {
        await db.deleteRecordById(existing.id);
      } else {
        existing
          ..value = value
          ..walletId = wallet.id;
        await db.updateRecordById(existing.id, existing);
      }
      return;
    }
    await db.addRecord(
      Record(
        value,
        'Ajuste de ${today.month.toString().padLeft(2, '0')}/${today.year}',
        Category.adjustment(),
        DateTime.utc(today.year, today.month, 1, 12),
        walletId: wallet.id,
        dinzoId: id,
        description:
            'Diferença entre o dinheiro nos bancos e as carteiras: '
            'juros, e o que faltou lançar.',
      ),
    );
  }

  static double _round(double v) => (v * 100).roundToDouble() / 100;

  /// With the positions just saved: each person's wallet to invest, from her
  /// accounts and positions.
  static Future<void> refreshFromCache() async {
    try {
      final snapshot = await InvestmentsCache.load();
      if (snapshot == null || !snapshot.balancesComplete) return;
      if (!await started()) return;
      if (snapshot.accounts.isEmpty) {
        // A cache from before the accounts were kept: only its totals, which
        // are the main person's alone when there is no one else.
        if (People.several) return;
        await reconcile(
          snapshot.bankBalance +
              parkedIn(snapshot.investments) +
              onTheWay(snapshot.investments) -
              snapshot.cardDebt,
        );
        return;
      }
      // Not knowing whose each thing is, the wallets to invest wait.
      if (!canSplit(snapshot.investments)) return;
      for (final person in PersonSync.peopleOf(snapshot.accounts)) {
        final balances = DailyMoney.balances(
          snapshot.accounts,
          snapshot.investments,
          person: person,
        );
        if (!balances.complete) continue;
        await reconcile(balances.money, person: person);
      }
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to refresh the wallet to invest');
    }
  }

  /// What the accounts and positions say, as of now.
  /// Only [person]'s accounts and positions, when given.
  static DinzoBalances balances(
    List<DinzoAccount> accounts,
    List<DinzoInvestment> investments, {
    String? person,
  }) {
    double bank = 0, atBrokers = 0, cardDebt = 0;
    final unknown = <String>[];
    if (person != null) investments = positionsOf(investments, person);
    for (final a in accounts) {
      if (a.archived || a.excludeFromTotals) continue;
      if (person != null && People.ownerOfAccount(a.id) != person) continue;
      final daily = a.isCreditCard || DailyBanks.holdsAccount(a);
      if (a.balance == null) {
        // A broker's account rarely holds much: without its balance the
        // totals are still worth having.
        if (daily) unknown.add(a.connectorName ?? a.title);
        continue;
      }
      if (a.isCreditCard) {
        cardDebt += a.balance!;
      } else if (daily) {
        bank += a.balance!;
      } else {
        atBrokers += a.balance!;
      }
    }
    return DinzoBalances(
      bank: bank,
      atBrokers: atBrokers,
      cardDebt: cardDebt,
      parked: parkedIn(investments),
      unknown: unknown,
      onTheWay: inTransit(investments, person: person),
    );
  }
}
