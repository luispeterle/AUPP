import 'package:aupp/api/api-sql.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/services/database/row-models.dart';
import 'package:aupp/services/service-config.dart';

import 'people.dart';
import 'person-sync.dart';
import 'spaces.dart';

/// Changing whose a connection is, with one database per person: its
/// records leave the old owner's database (in the change log there) and the
/// new owner's next Dinzo sync brings them.
class OwnerMove {
  OwnerMove._();

  /// Every record of the current space imported from the Dinzo.
  static Future<List<Record>> _linkedRecords() async {
    final rows = await ApiSql.current.rawQuery('''
      SELECT m.*, c.name, c.color, c.category_type, c.icon, c.icon_emoji,
             c.is_archived, GROUP_CONCAT(rt.tag_name) AS tags
      FROM records AS m
      LEFT JOIN categories AS c
          ON m.category_name = c.name AND m.category_type = c.category_type
      LEFT JOIN records_tags AS rt ON m.id = rt.record_id
      WHERE m.dinzo_id IS NOT NULL
        AND m.dinzo_id NOT LIKE '${DinzoSyncService.syntheticPrefix}%'
      GROUP BY m.id
    ''');
    return PersonSync.visibleRecords(rows.map(recordFromRow).toList());
  }

  /// An account with no connection (typed by hand in the Dinzo) to
  /// [newOwner], the same way.
  static Future<int> account(String accountId, String newOwner) async {
    final old = People.ownerOfAccount(accountId);
    var moved = 0;
    if (old != newOwner && Spaces.here.contains(old)) {
      moved = await Spaces.runInSpace(old, () async {
        final ids = [
          for (final r in await _linkedRecords())
            if (PersonSync.accountOfRecord(r) == accountId) r.id!,
        ];
        if (ids.isNotEmpty) {
          await ServiceConfig.database.deleteRecordsInBatch(ids);
        }
        return ids.length;
      });
    }
    await People.setAccountOwner(accountId, newOwner);
    return moved;
  }

  /// Moves [connectionId] to [newOwner]. Returns how many records left the
  /// old owner's database.
  static Future<int> connection(String connectionId, String newOwner) async {
    final old = People.connectionOwner(connectionId) ?? People.all.first.id;
    final accounts = {
      for (final c in ConnectionsCache.last)
        if (c.id == connectionId) ...c.accountIds,
    };
    var moved = 0;
    if (old != newOwner && Spaces.here.contains(old)) {
      moved = await Spaces.runInSpace(old, () async {
        final ids = [
          for (final r in await _linkedRecords())
            if (accounts.contains(PersonSync.accountOfRecord(r))) r.id!,
        ];
        if (ids.isNotEmpty) {
          await ServiceConfig.database.deleteRecordsInBatch(ids);
        }
        return ids.length;
      });
    }
    await People.setConnectionOwner(connectionId, newOwner);
    return moved;
  }
}
