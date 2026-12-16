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
    await mark();
    final moved = await reassignOwners();
    await _reconcile(accounts, positions, fresh, now);
    return moved;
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
    await People.remove(personId);
    await reassignOwners();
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
