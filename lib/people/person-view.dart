import 'package:aupp/casa/casa-sql.dart';

import 'dart:async';

import 'package:aupp/people/spaces.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/accounts/money-accounts.dart';
import 'package:aupp/dinzo/dinzo-sync-engine.dart';
import 'package:aupp/investments/investments-cache.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/logger.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';

import 'people.dart';
import 'person-wallets.dart';

/// Whose things the screens show: one person, or everyone together (null).
/// A record is the person's whose wallet it is in (the sync puts each one in
/// its account owner's wallet; one moved by hand goes with the wallet). A
/// locked install always shows its person.
class PersonView {
  PersonView._();

  static final _logger = Logger.withClass(PersonView);

  /// Stored for "everyone together".
  static const _together = 'juntos';

  /// Wallet id → its person column (null: the main person), so filtering
  /// needs no database read.
  static Map<int, String?> _walletPerson = const {};

  /// Whether there is a choice to make here: this install holds more than
  /// one person's database.
  static bool get choosable => Spaces.here.length > 1;

  /// The person shown; null for everyone together.
  static String? get current {
    if (Spaces.here.length < 2) return People.mainPerson;
    final saved = ServiceConfig.sharedPreferences?.getString(
      PreferencesKeys.personView,
    );
    if (saved == _together) return null;
    if (saved != null && People.all.any((p) => p.id == saved)) return saved;
    return People.mainPerson;
  }

  /// Shows [personId] (her own database), or everyone together (null). What
  /// waits to go is sent first; the screens then load the other database.
  static Future<void> set(String? personId) async {
    // What waits to go goes on its own: the switch never waits for the
    // network nor the key.
    unawaited(HybridSync.flush());
    await ServiceConfig.sharedPreferences?.setString(
      PreferencesKeys.personView,
      personId ?? _together,
    );
    if (personId != null && Spaces.here.contains(personId)) {
      await Spaces.setActive(personId);
    }
    await SpacePrefs.load();
    await refresh();
    MoneyAccounts.changes.value++;
    InvestmentsCache.revision.value++;
    // The screens load the other database; nothing changed in the data.
    SqliteDatabase.dataChangeNotifier.value++;
  }

  /// Whether the main person is shown (alone or with everyone): what was hers
  /// before anyone else came, with no owner of its own, shows only then.
  static bool get showsMain {
    final person = current;
    return person == null || person == People.mainPerson;
  }

  /// Uses [wallets] to tell whose each record is.
  static void useWallets(Iterable<Wallet> wallets) => _walletPerson = {
    for (final w in wallets)
      if (w.id != null) w.id!: w.person,
  };

  /// Reads whose each wallet is again (any write may have made one). Only
  /// the two columns: it runs after every database write.
  static Future<void> refresh() async {
    try {
      final db = await spaceSqlDatabase();
      _walletPerson = {
        for (final row in await db.rawQuery('SELECT id, person FROM wallets'))
          row['id'] as int: row['person'] as String?,
      };
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to read the wallets for the view');
    }
  }

  /// Whose [record] is.
  static String personOfRecord(Record record) =>
      _walletPerson[record.walletId] ?? People.mainPerson;

  /// Whether nothing is left out: everyone shown, or no one else.
  static bool get _all {
    final person = current;
    return person == null || !People.several;
  }

  static final _cardLine = RegExp(
    '^${RegExp.escape(DinzoSyncEngine.cardPrefix)}(\\S+)',
    multiLine: true,
  );

  /// Who made [record]'s purchase on someone else's card (an additional
  /// card): that person, when it is not the record's owner; null otherwise.
  /// A link from before the final was kept reads it from the note.
  static String? buyerOf(Record record) {
    if (record.dinzoSnapshot == null) return null;
    final String? account;
    String? last;
    try {
      final source = DinzoLink.fromJsonString(record.dinzoSnapshot)?.source;
      account = source?.accountId;
      last = source?.cardFinal;
    } catch (_) {
      return null;
    }
    if (account == null) return null;
    last ??= _cardLine.firstMatch(record.description ?? '')?.group(1);
    if (last == null) return null;
    final user = People.userOfCard(account, last);
    return user == personOfRecord(record) ? null : user;
  }

  /// [records] of the person shown, and, faded ([Record.otherCardView]),
  /// what she bought on someone else's card.
  static List<T> filter<T extends Record?>(List<T> records) {
    if (_all) return records;
    final person = current;
    final cards = People.anyCardUsers;
    final result = <T>[];
    for (final r in records) {
      if (r == null || personOfRecord(r) == person) {
        result.add(r);
      } else if (cards && buyerOf(r) == person) {
        result.add(_onOtherCard(r) as T);
      }
    }
    return result;
  }

  static Record _onOtherCard(Record r) {
    final owner = People.nameOf(personOfRecord(r));
    final lines =
        (r.description ?? '')
            .split('\n')
            .where(
              (l) =>
                  l.trim().isNotEmpty &&
                  !l.startsWith(DinzoSyncEngine.buyerPrefix),
            )
            .toList()
          ..add('$otherCardPrefix$owner');
    return r.copyWith(description: lines.join('\n'))..otherCardView = true;
  }

  /// The note line of a purchase on someone else's card, for the buyer.
  static const otherCardPrefix = 'No cartão de: ';

  /// [includesWallet] by the wallet's id (a recurrence's, a record's).
  static bool includesWalletId(int? walletId) =>
      _all ||
      (walletId != null &&
          (_walletPerson[walletId] ?? People.mainPerson) == current);

  static bool includesWallet(Wallet wallet) =>
      _all || PersonWallets.personOf(wallet) == current;

  static bool includesAccount(String? accountId) =>
      _all || People.ownerOfAccount(accountId) == current;
}
