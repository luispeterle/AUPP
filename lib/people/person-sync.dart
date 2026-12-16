import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-sync-engine.dart';
import 'package:aupp/models/record.dart';

import 'people.dart';

/// What the Dinzo sync of this install works with: everyone's transactions,
/// or only the locked person's ([People.locked]).
class PersonSync {
  PersonSync._();

  /// The person of [accountId] for [DinzoSyncEngine.personOf]: null for the
  /// main person of this install.
  static String? personOf(String? accountId) {
    final owner = People.ownerOfAccount(accountId);
    return owner == People.mainPerson ? null : owner;
  }

  /// Whether this install works with [accountId].
  static bool includes(String? accountId) {
    final locked = People.locked;
    return locked == null || People.ownerOfAccount(accountId) == locked;
  }

  static List<DinzoTransaction> visibleTransactions(
    List<DinzoTransaction> transactions,
  ) => People.locked == null
      ? transactions
      : [
          for (final t in transactions)
            if (includes(t.accountId)) t,
        ];

  /// Linked records of the accounts this install works with: the others are
  /// never proposed for removal.
  static List<Record> visibleRecords(List<Record> records) =>
      People.locked == null
      ? records
      : [
          for (final r in records)
            if (includes(accountOfRecord(r))) r,
        ];

  /// The Dinzo account a linked record came from, if it says.
  static String? accountOfRecord(Record record) {
    try {
      return DinzoLink.fromJsonString(record.dinzoSnapshot)?.source.accountId;
    } catch (_) {
      return null;
    }
  }

  /// The people whose accounts this install works with.
  static Set<String> peopleOf(Iterable<DinzoAccount> accounts) => {
    for (final a in accounts)
      if (!a.archived && includes(a.id)) People.ownerOfAccount(a.id),
  };
}
