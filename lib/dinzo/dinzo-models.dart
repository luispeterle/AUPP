/// Plain data classes for the Dinzo REST API (https://dinzo.com.br/docs).
/// Only the fields the sync uses are parsed.

class DinzoTransaction {
  final String id;
  final bool projected;

  /// Calendar day "YYYY-MM-DD" (BRT).
  final String date;

  /// `DEBIT` (money out) or `CREDIT` (money in).
  final String type;

  /// `PENDING` or `POSTED`.
  final String status;

  /// Always positive.
  final double amount;
  final String description;
  final String? originalDescription;
  final String? notes;
  final String accountId;
  final String? categoryId;
  final int? installmentCurrent;
  final int? installmentTotal;
  final bool hidden;

  /// The card's last digits, as the bank sends them; null for what was not
  /// paid by card (Pix, fees).
  final String? cardNumber;

  DinzoTransaction({
    required this.id,
    required this.date,
    required this.type,
    required this.amount,
    required this.description,
    required this.accountId,
    this.projected = false,
    this.status = 'POSTED',
    this.originalDescription,
    this.notes,
    this.categoryId,
    this.installmentCurrent,
    this.installmentTotal,
    this.hidden = false,
    this.cardNumber,
  });

  bool get isDebit => type == 'DEBIT';

  bool get isInstallment =>
      installmentCurrent != null && installmentTotal != null;

  factory DinzoTransaction.fromJson(Map<String, dynamic> json) {
    final installment = json['installment'] as Map<String, dynamic>?;
    return DinzoTransaction(
      id: json['id'] as String,
      projected: json['projected'] as bool? ?? false,
      date: json['date'] as String,
      type: json['type'] as String,
      status: json['status'] as String? ?? 'POSTED',
      amount: (json['amount'] as num).toDouble(),
      description: json['description'] as String? ?? '',
      originalDescription: json['original_description'] as String?,
      notes: json['notes'] as String?,
      accountId: json['account_id'] as String,
      categoryId: json['category_id'] as String?,
      installmentCurrent: installment?['current'] as int?,
      installmentTotal: installment?['total'] as int?,
      hidden: json['hide_from_results'] as bool? ?? false,
      cardNumber: json['card_number'] as String?,
    );
  }
}

class DinzoAccount {
  final String id;

  /// `BANK` or `CREDIT`.
  final String type;
  final String? subType;
  final String title;

  /// Bank accounts: balance. Credit cards: used limit (open bill plus future
  /// installments). Null when the API does not compute it.
  final double? balance;
  final bool archived;
  final bool excludeFromTotals;
  final String? connectorName;

  /// Credit cards: the card's limit.
  final double? creditLimit;

  /// Credit cards: the last digits of each card on the account (the holder's
  /// and the additional ones).
  final List<String> cardFinals;

  /// The API object it was read from, to be kept in a cache.
  final Map<String, dynamic> raw;

  DinzoAccount({
    required this.id,
    required this.type,
    required this.title,
    this.subType,
    this.balance,
    this.archived = false,
    this.excludeFromTotals = false,
    this.connectorName,
    this.creditLimit,
    this.cardFinals = const [],
    this.raw = const {},
  });

  bool get isCreditCard => type == 'CREDIT';

  /// The name shown in the app. Some banks send the card's internal product
  /// name, not the one printed on it.
  String get displayTitle => displayName(title);

  static String displayName(String title) => cardName(title) ?? title;

  /// The card's own name, when [title] is a product name the app renames.
  static String? cardName(String title) => _cardNames[title.toLowerCase()];

  static const _cardNames = {
    'bandeirado': 'Carbon Black',
    'croma-platinum': 'Ultravioleta',
  };

  factory DinzoAccount.fromJson(Map<String, dynamic> json) {
    final openFinance = json['open_finance'] as Map<String, dynamic>?;
    return DinzoAccount(
      id: json['id'] as String,
      type: json['type'] as String,
      subType: json['sub_type'] as String?,
      title: (json['title'] as String? ?? '').trim(),
      balance: (json['balance'] as num?)?.toDouble(),
      archived: json['archived'] as bool? ?? false,
      excludeFromTotals: json['exclude_from_totals'] as bool? ?? false,
      connectorName: openFinance?['connector_name'] as String?,
      creditLimit: ((json['credit'] as Map<String, dynamic>?)?['limit'] as num?)
          ?.toDouble(),
      cardFinals: [
        for (final f in (json['card_finals'] as List?) ?? const [])
          if (f != null && '$f'.trim().isNotEmpty) '$f'.trim(),
      ],
      raw: json,
    );
  }
}

class DinzoCategory {
  final String id;
  final String title;
  final String? parentId;

  /// "#RRGGBB", or null.
  final String? colorHex;

  DinzoCategory({
    required this.id,
    required this.title,
    this.parentId,
    this.colorHex,
  });

  factory DinzoCategory.fromJson(Map<String, dynamic> json) => DinzoCategory(
    id: json['id'] as String,
    title: json['title'] as String,
    parentId: json['parent_id'] as String?,
    colorHex: json['color_hex'] as String?,
  );
}

/// An Open Finance connection: one login at one bank, and the accounts and
/// cards it brings. The connection says nothing about whose it is.
class DinzoConnection {
  final String id;
  final String? connectorName;
  final String status;
  final List<String> accountIds;

  const DinzoConnection({
    required this.id,
    this.connectorName,
    this.status = '',
    this.accountIds = const [],
  });

  factory DinzoConnection.fromJson(Map<String, dynamic> json) =>
      DinzoConnection(
        id: json['id'] as String,
        connectorName: json['connector_name'] as String?,
        status: json['status'] as String? ?? '',
        accountIds: [
          for (final a in (json['accounts'] as List?) ?? const [])
            if (a is Map && a['id'] is String) a['id'] as String,
        ],
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'connector_name': connectorName,
    'status': status,
    'accounts': [
      for (final a in accountIds) {'id': a},
    ],
  };
}
