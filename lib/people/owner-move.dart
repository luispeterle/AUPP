import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/services/service-config.dart';

import 'people.dart';
import 'person-sync.dart';
import 'spaces.dart';

/// Changing whose a connection is, with one database per person: its
/// records leave the old owner's database (in the change log there) and the
/// new owner's next Dinzo sync brings everything ([fullSyncPending]).
class OwnerMove {
  OwnerMove._();

  static String _pendingKey(String space) => 'dinzoFullSyncPending@$space';

  /// [space] gets a whole Dinzo sync next time.
  static bool fullSyncPending(String space) =>
      ServiceConfig.sharedPreferences?.getBool(_pendingKey(space)) ?? false;

  static Future<void> clearPending(String space) async =>
      ServiceConfig.sharedPreferences?.remove(_pendingKey(space));

  /// An account with no connection (typed by hand in the Dinzo) to
  /// [newOwner], the same way.
  static Future<int> account(String accountId, String newOwner) async {
    final old = People.ownerOfAccount(accountId);
    var moved = 0;
    if (old != newOwner && Spaces.here.contains(old)) {
      moved = await Spaces.runInSpace(old, () async {
        final ids = [
          for (final r in await DinzoSyncService.linkedRecords())
            if (PersonSync.accountOfRecord(r) == accountId) r.id!,
        ];
        if (ids.isNotEmpty) {
          await ServiceConfig.database.deleteRecordsInBatch(ids);
        }
        return ids.length;
      });
    }
    await People.setAccountOwner(accountId, newOwner);
    if (Spaces.here.contains(newOwner)) {
      await ServiceConfig.sharedPreferences?.setBool(
        _pendingKey(newOwner),
        true,
      );
    }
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
          for (final r in await DinzoSyncService.linkedRecords())
            if (accounts.contains(PersonSync.accountOfRecord(r))) r.id!,
        ];
        if (ids.isNotEmpty) {
          await ServiceConfig.database.deleteRecordsInBatch(ids);
        }
        return ids.length;
      });
    }
    await People.setConnectionOwner(connectionId, newOwner);
    if (Spaces.here.contains(newOwner)) {
      await ServiceConfig.sharedPreferences?.setBool(
        _pendingKey(newOwner),
        true,
      );
    }
    return moved;
  }
}
