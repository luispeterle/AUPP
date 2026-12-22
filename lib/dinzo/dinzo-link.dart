import 'dart:convert';

/// The fields the home server's Dinzo sync owns on an imported record,
/// stored as JSON in [Record.dinzoSnapshot] (server/api: dinzo).
class DinzoSnapshot {
  final String title;
  final double value;

  /// "YYYY-MM-DD".
  final String date;
  final String? categoryName;
  final int? walletId;

  /// Tags the sync owns on the record: bank and payment method
  /// (e.g. ["C6", "Crédito"]). Sorted.
  final List<String> tags;

  /// Dinzo account the transaction came from. Not a record field; kept so a
  /// pending purchase that comes back under a new id can be matched again.
  final String? accountId;

  /// The card's last digits, as the bank sent them (who used the card).
  /// Not a record field either.
  final String? cardFinal;

  const DinzoSnapshot({
    required this.title,
    required this.value,
    required this.date,
    this.categoryName,
    this.walletId,
    this.tags = const [],
    this.accountId,
    this.cardFinal,
  });

  DinzoSnapshot withTitle(String newTitle) => DinzoSnapshot(
    title: newTitle,
    value: value,
    date: date,
    categoryName: categoryName,
    walletId: walletId,
    tags: tags,
    accountId: accountId,
    cardFinal: cardFinal,
  );

  DinzoSnapshot withCategory(String? newCategory) => DinzoSnapshot(
    title: title,
    value: value,
    date: date,
    categoryName: newCategory,
    walletId: walletId,
    tags: tags,
    accountId: accountId,
    cardFinal: cardFinal,
  );

  String toJsonString() => jsonEncode({
    't': title,
    'v': value,
    'd': date,
    'c': categoryName,
    'w': walletId,
    'g': tags,
    'a': accountId,
    'k': ?cardFinal,
  });

  static DinzoSnapshot? fromJsonString(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final json = jsonDecode(raw) as Map<String, dynamic>;
    return DinzoSnapshot(
      title: json['t'] as String? ?? '',
      value: (json['v'] as num).toDouble(),
      date: json['d'] as String,
      categoryName: json['c'] as String?,
      walletId: json['w'] as int?,
      tags: json['g'] is List ? List<String>.from(json['g'] as List) : const [],
      accountId: json['a'] as String?,
      cardFinal: json['k'] as String?,
    );
  }
}

/// What [Record.dinzoSnapshot] holds: the values derived from Dinzo the last
/// time the record was synced ([source]) and the values written to the record
/// at that moment ([applied]).
class DinzoLink {
  final DinzoSnapshot source;
  final DinzoSnapshot applied;

  /// The transaction is gone from the Dinzo and the user kept the record:
  /// it is not offered for removal again, on any device (it travels with
  /// the record). Cleared when the transaction comes back.
  final bool kept;

  const DinzoLink(this.source, this.applied, {this.kept = false});

  String toJsonString() => jsonEncode({
    'src': jsonDecode(source.toJsonString()),
    'app': jsonDecode(applied.toJsonString()),
    if (kept) 'kept': true,
  });

  static DinzoLink? fromJsonString(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final json = jsonDecode(raw) as Map<String, dynamic>;
    return DinzoLink(
      DinzoSnapshot.fromJsonString(jsonEncode(json['src']))!,
      DinzoSnapshot.fromJsonString(jsonEncode(json['app']))!,
      kept: json['kept'] == true,
    );
  }
}

/// How the Dinzo sync starts the lines it writes in a record's notes.
abstract final class DinzoNotes {
  static const bankNamePrefix = 'No banco: ';
  static const cardPrefix = 'Cartão final ';
  static const buyerPrefix = 'Compra de: ';
}
