import 'dart:convert';
import 'dart:io';

import 'package:aupp/demo/demo-mode.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/services/logger.dart';
import 'package:path/path.dart';

import 'people.dart';
import 'person-view.dart';

/// On a locked install: what its person bought on someone else's cards
/// ([PersonSync.otherCardTransactions]), kept in a file and shown faded in
/// the Extrato ([Record.otherCardView]). Never in the database: the money
/// left the card owner's account, not hers.
class OtherCards {
  OtherCards._();

  static final _logger = Logger.withClass(OtherCards);
  static const _fileName = 'dinzo_other_cards.json';

  static List<Record> _last = const [];

  /// The records last loaded or stored.
  static List<Record> get last => _last;

  static Future<File> _file() async =>
      File(join((await DemoMode.supportDirectory()).path, _fileName));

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
      for (final t in await _read())
        if (t.date.compareTo(day(from)) < 0 || t.date.compareTo(day(to)) > 0)
          t,
    ];
    await store([...kept, ...fresh]);
  }

  static Future<List<DinzoTransaction>> _read() async {
    try {
      final file = await _file();
      if (!await file.exists()) return const [];
      return [
        for (final t in jsonDecode(await file.readAsString()) as List)
          DinzoTransaction.fromJson(t as Map<String, dynamic>),
      ];
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to read the purchases on other cards');
      return const [];
    }
  }

  static Future<void> store(List<DinzoTransaction> transactions) async {
    _last = toRecords(transactions);
    try {
      await (await _file()).writeAsString(
        jsonEncode([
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
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to save the purchases on other cards');
    }
  }

  static Future<void> load() async => _last = toRecords(await _read());
}
