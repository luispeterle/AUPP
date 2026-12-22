import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-link.dart';
import 'package:aupp/models/record.dart';

import 'people.dart';
import 'spaces.dart';

/// What the Dinzo sync of this install works with: everyone's transactions,
/// or only the locked person's ([People.locked]).
class PersonSync {
  PersonSync._();

  /// Whether [accountId] is the current space's ([People.mainPerson]): its
  /// transactions go into this database.
  static bool includes(String? accountId) =>
      !People.several || People.ownerOfAccount(accountId) == People.mainPerson;

  /// Linked records of the accounts this install works with: the others are
  /// never proposed for removal.
  static List<Record> visibleRecords(List<Record> records) => !People.several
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
}
