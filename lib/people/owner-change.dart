import 'package:aupp/dinzo/daily-money.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-taxes.dart';
import 'package:aupp/investments/investments-cache.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/service-config.dart';

import 'people.dart';
import 'person-sync.dart';
import 'person-wallets.dart';
import 'reassign.dart';

/// What the screens call to change whose a connection or an account is, or
/// to take a person out: the records follow ([reassignOwners]) and each
/// person's wallet to invest is recomputed from her own accounts. Someone's
/// first accounts set her wallets (the default one at her accounts minus her
/// cards, the rest to invest), with no adjustment, as a first sync does.
class OwnerChange {
  OwnerChange._();

  /// Whether whose this install is ([People.lock]) can still be chosen:
  /// only before any record came from the Dinzo and any wallet has a person.
  /// The wallets with no person are the main person's, and the lock says who
  /// that is: changing it later would make all of them someone else's.
  static Future<bool> canChangeLock() async {
    final db = await SqliteDatabase.instance.database;
    if (db == null) return false;
    final rows = await db.rawQuery(
      "SELECT 1 FROM records WHERE dinzo_id IS NOT NULL "
      "AND dinzo_id NOT LIKE 'livre:%' "
      'UNION ALL SELECT 1 FROM wallets WHERE person IS NOT NULL LIMIT 1',
    );
    return rows.isEmpty;
  }

  /// Locks this install to [personId] (null: everyone), if
  /// [canChangeLock]; otherwise throws [StateError].
  static Future<void> setLock(String? personId) async {
    if (!await canChangeLock()) {
      throw StateError('Esta instalação já tem dados: a pessoa não muda');
    }
    await People.lock(personId);
  }

  /// [accounts] and [positions] default to the last ones saved.
  static Future<int> connection(
    String connectionId,
    String personId, {
    List<DinzoAccount>? accounts,
    List<DinzoInvestment>? positions,
    DateTime? now,
  }) => _change(
    () => People.setConnectionOwner(connectionId, personId),
    accounts,
    positions,
    now,
  );

  static Future<int> account(
    String accountId,
    String personId, {
    List<DinzoAccount>? accounts,
    List<DinzoInvestment>? positions,
    DateTime? now,
  }) => _change(
    () => People.setAccountOwner(accountId, personId),
    accounts,
    positions,
    now,
  );

  static Future<int> _change(
    Future<void> Function() mark,
    List<DinzoAccount>? accounts,
    List<DinzoInvestment>? positions,
    DateTime? now,
  ) async {
    final fresh = <String>{
      for (final p in People.all)
        if (p.id != People.mainPerson && !await DailyMoney.startedFor(p.id))
          p.id,
    };
    final snapshot = accounts == null ? await InvestmentsCache.load() : null;
    accounts ??= snapshot?.accounts ?? const [];
    positions ??= snapshot?.investments ?? const [];
    // Whoever already had wallets: what each one could spend, and her
    // default wallet, before the change.
    final kept = [
      for (final p in People.all)
        if (!fresh.contains(p.id)) p.id,
    ];
    final before = await _spendable(kept, accounts, positions, now);
    await mark();
    final moved = await reassignOwners();
    await _rebase(before, await _spendable(kept, accounts, positions, now));
    await _reconcile(accounts, positions, fresh, now);
    return moved;
  }

  /// Each person's money to spend by the Dinzo and her default wallet's
  /// balance; only those whose accounts all have a balance.
  static Future<Map<String, (double, double, int)>> _spendable(
    List<String> people,
    List<DinzoAccount> accounts,
    List<DinzoInvestment> positions,
    DateTime? now,
  ) async {
    if (accounts.isEmpty || !DailyMoney.canSplit(positions)) return const {};
    final wallets = await ServiceConfig.database.getWalletsBalanceAsOf(
      now ?? DateTime.now(),
    );
    final result = <String, (double, double, int)>{};
    for (final person in people) {
      final own = DailyMoney.balances(accounts, positions, person: person);
      if (!own.complete) continue;
      final wallet = wallets
          .where(
            (w) =>
                w.isDefault &&
                !w.isArchived &&
                PersonWallets.personOf(w) == person,
          )
          .firstOrNull;
      if (wallet?.id == null) continue;
      result[person] = (
        own.spendable,
        wallet!.balance ?? wallet.initialAmount,
        wallet.id!,
      );
    }
    return result;
  }

  /// Someone who gave or got accounts: her default wallet moves by what
  /// she can spend more or less (as a first sync starts it), not by the
  /// records that moved; the rest of the money goes on as before.
  static Future<void> _rebase(
    Map<String, (double, double, int)> before,
    Map<String, (double, double, int)> after,
  ) async {
    final db = ServiceConfig.database;
    for (final MapEntry(key: person, value: (spendBefore, balanceBefore, id))
        in before.entries) {
      final now = after[person];
      if (now == null || now.$3 != id) continue;
      final fix = (now.$1 - spendBefore) - (now.$2 - balanceBefore);
      if (fix.abs() < 0.005) continue;
      final wallet = await db.getWalletById(id);
      if (wallet == null) continue;
      wallet.initialAmount += fix;
      await db.updateWallet(id, wallet);
    }
  }

  /// Takes [personId] out: her accounts go back to the first person and her
  /// records with them; her adjustments go, what is left in her wallets
  /// moves to the main person's and her wallets are deleted.
  static Future<void> removePerson(
    String personId, {
    List<DinzoAccount>? accounts,
    List<DinzoInvestment>? positions,
    DateTime? now,
  }) async {
    final snapshot = accounts == null ? await InvestmentsCache.load() : null;
    accounts ??= snapshot?.accounts ?? const [];
    positions ??= snapshot?.investments ?? const [];
    final others = [
      for (final p in People.all)
        if (p.id != personId) p.id,
    ];
    final before = await _spendable(others, accounts, positions, now);
    await People.remove(personId);
    await reassignOwners();
    await _rebase(before, await _spendable(others, accounts, positions, now));
    final db = ServiceConfig.database;
    final sqlite = (await SqliteDatabase.instance.database)!;
    final ids = [
      for (final row in await sqlite.rawQuery(
        'SELECT id FROM records WHERE dinzo_id LIKE ?',
        ['${DailyMoney.adjustmentPrefix}$personId:%'],
      ))
        row['id'] as int,
    ];
    if (ids.isNotEmpty) await db.deleteRecordsInBatch(ids);
    final main = await PersonWallets.defaultOf(People.mainPerson);
    final mainToInvest = await PersonWallets.toInvestOf(People.mainPerson);
    for (final w in await db.getAllWallets()) {
      if (w.person != personId || w.id == null) continue;
      final to = w.isInvestmentReserve ? mainToInvest?.id ?? main.id! : main.id!;
      await db.moveRecordsToWallet(w.id!, to);
      await db.deleteWalletAndRecords(w.id!);
    }
    await _reconcile(accounts, positions, const {}, now);
  }

  static Future<void> _reconcile(
    List<DinzoAccount>? accounts,
    List<DinzoInvestment>? positions,
    Set<String> fresh,
    DateTime? now,
  ) async {
    final snapshot = accounts == null ? await InvestmentsCache.load() : null;
    accounts ??= snapshot?.accounts ?? const [];
    positions ??= snapshot?.investments ?? const [];
    if (accounts.isEmpty) {
      await DailyMoney.refreshFromCache();
      return;
    }
    if (!DailyMoney.canSplit(positions)) return;
    for (final person in PersonSync.peopleOf(accounts)) {
      final own = DailyMoney.balances(accounts, positions, person: person);
      if (!own.complete) continue;
      await DailyMoney.reconcile(
        own.money,
        person: person,
        spendable: fresh.contains(person) ? own.spendable : null,
        now: now,
      );
    }
  }
}
