import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-sync-engine.dart';
import 'package:aupp/models/record.dart';

import 'people.dart';
import 'spaces.dart';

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

  /// For [DinzoSyncEngine.buyerOf]: the name of who used the card, when it
  /// is not the account's owner.
  static String? buyerNameOf(String? accountId, String? cardFinal) {
    if (accountId == null || cardFinal == null) return null;
    final user = People.userOfCard(accountId, cardFinal);
    return user == People.ownerOfAccount(accountId)
        ? null
        : People.nameOf(user);
  }

  /// On a locked install, the purchases its person made on someone else's
  /// cards: kept apart ([OtherCards]), never in the database.
  static List<DinzoTransaction> otherCardTransactions(
    List<DinzoTransaction> transactions,
  ) {
    if (!People.several) return const [];
    final person = People.mainPerson;
    return [
      for (final t in transactions)
        if (!t.projected &&
            !includes(t.accountId) &&
            t.cardNumber != null &&
            People.userOfCard(t.accountId, t.cardNumber!.trim()) == person)
          t,
    ];
  }

  /// For [DinzoSyncEngine.identifiersOf]: [person]'s names and documents.
  static List<String> identifiersOf(String person) => People.documentsOf(person);

  /// Whether [accountId] is the current space's ([People.mainPerson]): its
  /// transactions go into this database.
  static bool includes(String? accountId) =>
      !People.several || People.ownerOfAccount(accountId) == People.mainPerson;

  /// Whether [accountId] is of a space this install holds (bills,
  /// connections to refresh).
  static bool installSees(String? accountId) =>
      !People.several ||
      Spaces.here.contains(People.ownerOfAccount(accountId)) ||
      People.ownerOfAccount(accountId) == People.locked;

  static List<DinzoTransaction> visibleTransactions(
    List<DinzoTransaction> transactions,
  ) => !People.several
      ? transactions
      : [
          for (final t in transactions)
            if (includes(t.accountId)) t,
        ];

  /// Linked records of the accounts this install works with: the others are
  /// never proposed for removal.
  static List<Record> visibleRecords(List<Record> records) =>
      !People.several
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
