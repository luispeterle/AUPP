import 'package:aupp/dinzo/dinzo-sync-engine.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/logger.dart';
import 'package:aupp/services/service-config.dart';

import 'people.dart';
import 'person-sync.dart';
import 'person-wallets.dart';

final _logger = Logger.withContext('reassignOwners');

/// After a connection or an account changed owner: every record the sync put
/// in a person's default wallet or wallet to invest, and that is still there,
/// moves to the same wallet of the account's new owner. A record moved by
/// hand to another wallet stays where it is. The link's wallet moves along,
/// so the next sync sees nothing to change. Logged in the change log like an
/// edit by the user. Returns how many moved.
Future<int> reassignOwners() async {
  if (SqliteDatabase.readOnly) return 0;
  final db = ServiceConfig.database;
  final wallets = {
    for (final w in await db.getAllWallets())
      if (w.id != null) w.id!: w,
  };
  // The wallets the sync fills, by person and kind.
  String? kindOf(Wallet w) => w.isDefault
      ? 'default'
      : w.isInvestmentReserve
      ? 'toInvest'
      : null;
  final target = <(String, String), int>{};
  for (final w in wallets.values) {
    final kind = kindOf(w);
    if (kind == null || w.isArchived) continue;
    target.putIfAbsent((PersonWallets.personOf(w), kind), () => w.id!);
  }

  var moved = 0;
  final sqlite = (await SqliteDatabase.instance.database)!;
  final rows = await sqlite.query(
    'records',
    columns: ['id'],
    where: "dinzo_id IS NOT NULL AND dinzo_id NOT LIKE 'livre:%' "
        'AND dinzo_snapshot IS NOT NULL',
  );
  for (final row in rows) {
    final record = await db.getRecordById(row['id'] as int);
    if (record == null || record.walletId == null) continue;
    final DinzoLink link;
    try {
      final parsed = DinzoLink.fromJsonString(record.dinzoSnapshot);
      if (parsed == null) continue;
      link = parsed;
    } catch (_) {
      continue;
    }
    // The wallet the sync chose (the link's source): the old owner's.
    final chosen = wallets[link.source.walletId];
    final kind = chosen == null ? null : kindOf(chosen);
    if (kind == null) continue;
    final owner = People.ownerOfAccount(link.source.accountId);
    if (!PersonSync.includes(link.source.accountId)) continue;
    if (PersonWallets.personOf(chosen!) == owner) continue;
    final to =
        target[(owner, kind)] ??
        (kind == 'default'
            ? (await PersonWallets.ensure(owner)).id
            : (await PersonWallets.toInvestOf(owner))?.id);
    if (to == null) continue;
    if (link.applied.walletId != record.walletId) {
      // Moved by hand since the sync put it there: it stays, and the sync
      // learns the new owner's wallet is what it would choose now (so it
      // sees no change from the Dinzo, nor a conflict).
      record.dinzoSnapshot = DinzoLink(
        _withWallet(link.source, to),
        link.applied,
        kept: link.kept,
      ).toJsonString();
      await db.updateRecordById(record.id, record);
      continue;
    }
    if (to == record.walletId) continue;
    record.walletId = to;
    record.dinzoSnapshot = DinzoLink(
      _withWallet(link.source, to),
      _withWallet(link.applied, to),
      kept: link.kept,
    ).toJsonString();
    await db.updateRecordById(record.id, record);
    moved++;
  }
  _logger.info('$moved records moved to their owner\'s wallets');
  return moved;
}

DinzoSnapshot _withWallet(DinzoSnapshot s, int walletId) => DinzoSnapshot(
  title: s.title,
  value: s.value,
  date: s.date,
  categoryName: s.categoryName,
  walletId: walletId,
  tags: s.tags,
  accountId: s.accountId,
  cardFinal: s.cardFinal,
);
