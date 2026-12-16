import 'dart:convert';

import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/services/logger.dart';

import 'people.dart';
import 'person-view.dart';
import 'space-prefs.dart';

/// What the person of the current space bought on someone else's cards
/// ([PersonSync.otherCardTransactions]), kept in her database
/// ([SpacePrefs], so it reaches her own install too) and shown faded in the
/// Extrato ([Record.otherCardView]). Never records: the money left the card
/// owner's account, not hers.
class OtherCards {
  OtherCards._();

  static final _logger = Logger.withClass(OtherCards);

  /// Where they are kept in the space's database.
  static const key = 'outrosCartoes';

  /// The current space's, as faded records.
  static List<Record> get last => toRecords(_read());

  /// [transactions] as faded records, with no id and no wallet.
  static List<Record> toRecords(List<DinzoTransaction> transactions) => [
    for (final t in transactions)
      Record(
        t.isDebit ? -t.amount : t.amount,
        t.description,
        null,
        DateTime.utc(
          int.parse(t.date.substring(0, 4)),
          int.parse(t.date.substring(5, 7)),
          int.parse(t.date.substring(8, 10)),
          12,
        ),
        tags: {People.otherPersonTag},
        description:
            '${PersonView.otherCardPrefix}'
            '${People.nameOf(People.ownerOfAccount(t.accountId))}',
      )..otherCardView = true,
  ];

  /// Keeps [fresh] as the purchases between [from] and [to], and what was
  /// kept from before that window (a quick sync reads only the last days).
  static Future<void> update(
    List<DinzoTransaction> fresh,
    DateTime from,
    DateTime to,
  ) async {
    String day(DateTime d) => d.toIso8601String().substring(0, 10);
    final kept = [
      for (final t in _read())
        if (t.date.compareTo(day(from)) < 0 || t.date.compareTo(day(to)) > 0)
          t,
    ];
    await store([...kept, ...fresh]);
  }

  static List<DinzoTransaction> _read() {
    final raw = SpacePrefs.getString(key);
    if (raw == null) return const [];
    try {
      return [
        for (final t in jsonDecode(raw) as List)
          DinzoTransaction.fromJson(t as Map<String, dynamic>),
      ];
    } catch (e, st) {
      _logger.handle(e, st, 'Unreadable purchases on other cards');
      return const [];
    }
  }

  static Future<void> store(List<DinzoTransaction> transactions) =>
      SpacePrefs.setString(
        key,
        transactions.isEmpty
            ? null
            : jsonEncode([
                for (final t in transactions)
                  {
                    'id': t.id,
                    'date': t.date,
                    'type': t.type,
                    'amount': t.amount,
                    'description': t.description,
                    'account_id': t.accountId,
                    'card_number': t.cardNumber,
                  },
              ]),
      );

  /// Kept for the start of the app; they are read from the database now.
  static Future<void> load() async {}
}
