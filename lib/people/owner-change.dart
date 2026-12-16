import 'package:aupp/services/database/sqlite-database.dart';

import 'people.dart';

/// Whose this install is, chosen once. Until the spaces are chosen at the
/// first sync (one database per person), the lock of an install.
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
}
