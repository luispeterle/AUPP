import 'package:aupp/accounts/money-accounts.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/components/known-tags.dart';

import 'dart:convert';

import 'package:aupp/helpers/title-case.dart';
import 'package:aupp/models/category-type.dart';
import 'package:aupp/models/category.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/records/merchant-brands.dart';

import 'daily-money.dart';
import 'dinzo-api.dart' show MoneyOnTheWay;
import 'dinzo-config.dart';
import 'dinzo-models.dart';

/// The fields the sync owns on an imported record. Stored as JSON in
/// [Record.dinzoSnapshot] so the next sync can tell whether the record was
/// edited locally (local wins) or changed in Dinzo (update it).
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

  bool sameFieldsAs(DinzoSnapshot other) =>
      title == other.title &&
      (value - other.value).abs() < 0.005 &&
      date == other.date &&
      categoryName == other.categoryName &&
      walletId == other.walletId &&
      sameTags(tags, other.tags);

  static bool sameTags(List<String> a, List<String> b) =>
      a.length == b.length && a.every(b.contains);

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

  /// What [record] looks like right now, in snapshot terms. [syncedTags] are
  /// the tags the sync last wrote: each counts only while the record has it.
  static DinzoSnapshot ofRecord(
    Record record, {
    String? accountId,
    List<String> syncedTags = const [],
  }) {
    final d = record.date; // YYYYMMDD in the record's timezone
    return DinzoSnapshot(
      title: record.title ?? '',
      value: record.value ?? 0,
      date: '${d.substring(0, 4)}-${d.substring(4, 6)}-${d.substring(6, 8)}',
      categoryName: record.category?.name,
      walletId: record.walletId,
      tags: syncedTags.where(record.tags.contains).toList(),
      accountId: accountId,
    );
  }
}

/// What [Record.dinzoSnapshot] holds: the values derived from Dinzo the last
/// time the record was synced ([source]) and the values written to the record
/// at that moment ([applied], which includes the user's merge-screen choices).
/// Comparing Dinzo against [source] says what changed there; comparing the
/// record against [applied] says what the user edited here.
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

  /// [raw] marked as kept ([kept]); null stays null.
  static String? keep(String? raw) {
    final link = fromJsonString(raw);
    return link == null
        ? null
        : DinzoLink(link.source, link.applied, kept: true).toJsonString();
  }
}

enum DinzoPlanKind {
  /// New transaction → new record.
  create,

  /// Changed in Dinzo on fields the user did not touch → update the record.
  update,

  /// Changed in Dinzo on a field the user also edited. Local wins unless the
  /// user opts in.
  conflict,

  /// Linked record whose transaction disappeared from Dinzo (or became
  /// hidden/internal/ignored) → delete the record.
  remove,

  /// Linked and nothing changed in Dinzo.
  unchanged,

  /// Never becomes a record (see [DinzoSkipReason]).
  skipped,
}

enum DinzoSkipReason {
  /// Hidden in Dinzo (own-account transfers, investment moves).
  hidden,

  /// A card bill payment: the purchases are already records. Money between
  /// the user's own accounts is not skipped any more: it comes in with
  /// [MoneyAccounts.transferTag] and the Extrato decides when to show it.
  internalTransfer,

  /// Investment moves and yield: the month's adjustment ([DailyMoney])
  /// already holds them, so they never become records.
  investment,

  /// Installment 2..N: the purchase is recorded in full on installment 1.
  laterInstallment,

  /// The user chose "não integrar".
  ignoredByUser,

  /// Moves inside the banks outside the everyday ones (BTG Banking → BTG
  /// Investimentos, a broker's own entries): the money stayed there.
  /// Dinzo sometimes hides only one side of them.
  outsideDailyBanks,
}

class DinzoPlanItem {
  final DinzoPlanKind kind;
  final DinzoTransaction? transaction;

  /// Values derived from Dinzo alone (stored as [DinzoLink.source]).
  final DinzoSnapshot? source;

  /// What the record will look like after applying. The merge screen may
  /// change it (category, wallet, title...) before applying.
  DinzoSnapshot? desired;

  /// Text for [Record.description] on create (e.g. installment details).
  final String? description;

  /// Expense or income, from the transaction direction.
  final CategoryType? categoryType;

  /// The linked local record (update/conflict/remove/unchanged).
  final Record? existing;
  final DinzoSkipReason? skipReason;

  /// Whether applying the plan will act on this item. Conflicts and removals
  /// of locally edited records start unselected (local wins).
  bool selected;

  DinzoPlanItem({
    required this.kind,
    this.transaction,
    this.source,
    this.desired,
    this.description,
    this.categoryType,
    this.existing,
    this.skipReason,
    bool? selected,
  }) : selected =
           selected ??
           (kind == DinzoPlanKind.create ||
               kind == DinzoPlanKind.update ||
               kind == DinzoPlanKind.remove);

  /// Waits for the user: a conflict with an edit here, a record whose
  /// transaction is gone from the Dinzo (or that was edited here), or a new
  /// one without category. A record the app now skips by its own rule, its
  /// transaction still there, goes by itself.
  bool get needsReview =>
      kind == DinzoPlanKind.conflict ||
      (kind == DinzoPlanKind.remove && (skipReason == null || !selected)) ||
      (selected && needsCategory);

  bool get needsCategory =>
      (kind == DinzoPlanKind.create ||
          kind == DinzoPlanKind.update ||
          kind == DinzoPlanKind.conflict) &&
      desired?.categoryName == null;
}

class DinzoSyncPlan {
  final List<DinzoPlanItem> items;

  DinzoSyncPlan(this.items);

  Iterable<DinzoPlanItem> ofKind(DinzoPlanKind kind) =>
      items.where((i) => i.kind == kind);

  /// What the automatic sync applies by itself: all but what waits for the
  /// user ([DinzoPlanItem.needsReview]), which is left untouched.
  DinzoSyncPlan withoutReview() => DinzoSyncPlan([
    for (final i in items)
      if (!i.needsReview) i,
  ]);
}

/// Pure decision logic for a Dinzo pull: no network, no database.
class DinzoSyncEngine {
  final DinzoConfig config;
  final Map<String, DinzoAccount> accounts;
  final Map<String, DinzoCategory> categories;

  /// Wallet that receives imports with no merchant rule (Conta corrente).
  final int? defaultWalletId;

  /// The wallet to invest: orders leave it ([isAporte]). Null before it
  /// exists: they are skipped like any other investment move.
  final int? toInvestWalletId;

  /// Whether an account is in an everyday bank ([DailyBanks]).
  final bool Function(DinzoAccount account) isDailyAccount;

  /// Whether a bank (catalogue name) is an everyday one ([DailyBanks]).
  final bool Function(String bank) isDailyBank;

  /// Whether a product ([productOf]) in a bank is everyday money there
  /// ([DailyBanks.holdsProduct]).
  final bool Function(String bank, String product) isDailyProduct;

  /// Aportes are recognised from this day on. Before it, the wallets'
  /// starting balances already hold them ([DailyMoney]): recognising them
  /// again would count them twice. Null: from the start (the first sync).
  final DateTime? aportesFrom;

  /// Whose an account is ([People]): null for the main person, whose
  /// wallets are [defaultWalletId] and [toInvestWalletId].
  final String? Function(String? accountId) personOf;

  /// The default wallet, the wallet to invest and [aportesFrom] of everyone
  /// else.
  final Map<String, int> defaultWalletOf;
  final Map<String, int?> toInvestWalletOf;
  final Map<String, DateTime?> aportesFromOf;

  /// The name of who used the card of a purchase, when it is not the
  /// account's owner (an additional card); null otherwise.
  final String? Function(String? accountId, String? cardFinal) buyerOf;

  /// The names and documents of someone else than the main person, whose
  /// are [DinzoConfig.selfIdentifiers]: a Pix is between own accounts when
  /// it names the account owner herself.
  final List<String> Function(String person) identifiersOf;

  DinzoSyncEngine({
    required this.config,
    required List<DinzoAccount> accounts,
    required List<DinzoCategory> categories,
    required this.defaultWalletId,
    this.toInvestWalletId,
    this.isDailyAccount = DailyBanks.holdsAccount,
    this.isDailyBank = DailyBanks.isDaily,
    this.isDailyProduct = DailyBanks.holdsProduct,
    this.aportesFrom,
    this.personOf = _mainPerson,
    this.defaultWalletOf = const {},
    this.toInvestWalletOf = const {},
    this.aportesFromOf = const {},
    this.buyerOf = _noBuyer,
    this.identifiersOf = _noIdentifiers,
  }) : accounts = {for (final a in accounts) a.id: a},
       categories = {for (final c in categories) c.id: c};

  static String? _mainPerson(String? accountId) => null;

  static String? _noBuyer(String? accountId, String? cardFinal) => null;

  static List<String> _noIdentifiers(String person) => const [];

  /// [buyerOf] for [tx].
  String? buyerNameOf(DinzoTransaction tx) =>
      buyerOf(tx.accountId, tx.cardNumber?.trim());

  /// The wallet to invest of whoever owns [tx]'s account.
  int? toInvestWalletFor(DinzoTransaction tx) {
    final person = personOf(tx.accountId);
    return person == null ? toInvestWalletId : toInvestWalletOf[person];
  }

  static final RegExp _billPayment = RegExp(
    r'^pagamento efetuado\||pagamento de fatura|pagto\.? fatura|pagamento recebido|inclus[aã]o de pagamento',
    caseSensitive: false,
  );

  /// Entries Dinzo may not file under Investimentos that are investments
  /// anyway. Nubank debits "Compra de Renda Variável" when a stock order is
  /// placed and refunds what was not executed as "Valor recebido de
  /// Investimentos"; Dinzo files the debit under Compras, so it is matched by
  /// name.
  static final RegExp _investmentMove = RegExp(
    r'valor (recebido|transferido) (de|para) investimentos|(aplica[cç][aã]o|resgate) (de |em |do )?(rdb|cdb|fundo|tesouro)|dinheiro (reservado|retirado)|(compra|venda) de renda vari[aá]vel',
    caseSensitive: false,
  );

  /// How a bank names what it holds itself, as [productOf] names the
  /// positions.
  static final List<(RegExp, String)> _products = [
    (RegExp(r'\b(cdb|rdb)\b'), 'CDB'),
    (RegExp(r'\blci\b'), 'LCI'),
    (RegExp(r'\blca\b'), 'LCA'),
    (RegExp(r'tesouro'), 'Tesouro'),
    (RegExp(r'\bfundos?\b'), 'Fundo'),
    (RegExp(r'renda vari[aá]vel|\ba[cç][oõ]es\b|liq\.? bolsa'), 'Ações'),
    (
      RegExp(r'cofrinho|caixinha|dinheiro (reservado|retirado|guardado)'),
      'Cofrinho',
    ),
  ];

  /// Money sent to someone (a broker, an exchange), not moved inside the bank.
  static final RegExp _sentAway = RegExp(
    r'\bpix\b|\bted\b|\bdoc\b|\btef\b|transfer[eê]ncia',
  );

  /// A bank applying or redeeming without saying what ("APLIC AUT MAIS").
  static final RegExp _appliedHere = RegExp(r'\baplic|\bresg');

  /// The product of a bank's own entry; null when it does not say.
  /// What Dinzo shows and what the bank wrote: a rename by the user changes
  /// only the first ("BBAS3 X 100" for "Compra de Renda Variável"), so an
  /// entry is read by either.
  static List<String> _texts(DinzoTransaction tx) => [
    tx.description,
    ?tx.originalDescription,
  ];

  static bool _readsAsInvestmentMove(DinzoTransaction tx) =>
      _texts(tx).any(_investmentMove.hasMatch);

  /// The product [tx] moves ([_productMoved]), by either of its texts.
  static String? _productOf(DinzoTransaction tx) {
    for (final text in _texts(tx)) {
      final product = _productMoved(text);
      if (product != null) return product;
    }
    return null;
  }

  static String? _productMoved(String description) {
    final text = description.toLowerCase();
    for (final (pattern, product) in _products) {
      if (pattern.hasMatch(text)) return product;
    }
    return null;
  }

  /// Whether an investment entry ([isInvestment]) is the bank moving money
  /// between the account and what it holds itself: it names a product, or
  /// an application, and no one it was sent to. Any bank, whatever its
  /// wording ("Aplicação RDB", "RESGATE DE CDB", "Guardado no Cofrinho").
  bool _inBank(DinzoTransaction tx) {
    if (_readsAsInvestmentMove(tx)) return true;
    final texts = [for (final t in _texts(tx)) t.toLowerCase()];
    if (texts.any(_sentAway.hasMatch)) return false;
    return texts.any(
      (t) => _productMoved(t) != null || _appliedHere.hasMatch(t),
    );
  }

  /// Money the bank moves between its account and what it holds itself,
  /// when that is everyday money there: it stays in the wallets. A product
  /// chosen as an investment in that bank takes it out, like any aporte.
  bool _staysInBank(DinzoTransaction tx) {
    if (!_inBank(tx)) return false;
    final account = accounts[tx.accountId];
    final product = _productOf(tx);
    if (account == null || product == null) return true;
    return isDailyProduct(
      DailyBanks.keyOf(_bankName(account), personOf(account.id)),
      product,
    );
  }

  /// Money an everyday bank took from the account into Tesouro, stocks or a
  /// CDB it holds as everyday money there ([_staysInBank]): the Dinzo shows
  /// the position a day or two later ([DailyMoney.inTransit]).
  List<MoneyOnTheWay> onTheWayIn(List<DinzoTransaction> transactions) => [
    for (final tx in transactions)
      if (!tx.projected &&
          tx.isDebit &&
          isInvestment(tx) &&
          _isBankAccount(accounts[tx.accountId]) &&
          isDailyAccount(accounts[tx.accountId]!) &&
          const {'Tesouro', 'Ações', 'CDB'}.contains(_productOf(tx)) &&
          _staysInBank(tx))
        MoneyOnTheWay(
          _bankName(accounts[tx.accountId]!),
          _productOf(tx)!,
          DateTime.parse(tx.date),
          tx.amount,
          person: personOf(tx.accountId),
        ),
  ];

  /// Ids of card bill payments found by pairing: a credit on a card and a
  /// debit of the same amount on a bank account within 3 days. Filled by
  /// [plan].
  final Set<String> _billPaymentPairs = {};

  /// Money that left the everyday banks to be invested, or came back from
  /// an investment, by the id of the everyday side → the other bank's short
  /// name ("BTG", "OKX"), null when unknown. Filled by [plan].
  final Map<String, String?> _aportes = {};

  /// Orders executed (stocks, Tesouro, a CDB chosen as an investment), by
  /// id → the product ([orderOf]). Filled by [plan].
  final Map<String, String> _orders = {};

  /// Ids of transactions on a bank outside the everyday ones whose other
  /// side is on another own account (Dinzo hid one side only). Filled by
  /// [plan].
  final Set<String> _movesOutside = {};

  /// A broker's own entries, when Dinzo neither hides them nor files them
  /// under Investimentos.
  static final RegExp _brokerEntry = RegExp(
    r'liq\.? bolsa|tesouro direto|conta remunerada|dividendo|juros s(obre|/) ?capital|\bjcp\b|rendimento|amortiza[cç][aã]o|corretagem|cust[oó]dia|emolumento',
    caseSensitive: false,
  );

  /// A refund's credit by its id → the debit it undoes. Filled by [plan].
  final Map<String, DinzoTransaction> _refunded = {};

  /// "Reembolso de transferência enviada Fulano": the rest is the
  /// description of the debit being undone.
  static final RegExp _refund = RegExp(
    r'^(reembolso|estorno|devolu[cç][aã]o) (de |do |da )?',
    caseSensitive: false,
  );

  /// Real total of installment purchases, by the id of their first
  /// installment, when a later installment is known. Banks put the leftover
  /// cents in the first one (12x of 323,92 = 27,03 + 11 × 26,99), so the
  /// first installment times N overstates it. Filled by [plan].
  final Map<String, double> _installmentTotals = {};

  /// Display title: Nubank-style "Kind|Counterparty" keeps the counterparty;
  /// whitespace runs are collapsed.
  static String cleanTitle(String description) {
    final parts = description.split('|');
    final title = parts.length > 1 && parts.last.trim().isNotEmpty
        ? parts.last
        : description;
    return title.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Key used to remember per-merchant choices: lowercase, no digits.
  static String merchantKey(String description) =>
      cleanTitle(description)
          .toLowerCase()
          .replaceAll(RegExp(r'[0-9]'), '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();

  static double _round2(double v) => (v * 100).roundToDouble() / 100;

  static String day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// A card bill paid from a bank account (both sides).
  bool isBillPayment(DinzoTransaction tx) =>
      _billPaymentPairs.contains(tx.id) ||
      _texts(tx).any(_billPayment.hasMatch);

  /// Money between the user's own accounts (PJ to PF...): the counterparty
  /// is one of [DinzoConfig.selfIdentifiers].
  bool isOwnTransfer(DinzoTransaction tx) {
    if (isBillPayment(tx)) return false;
    final text = '${tx.description} ${tx.originalDescription ?? ''}'
        .toLowerCase();
    final parties = {
      counterparty(tx.description),
      if (tx.originalDescription != null) counterparty(tx.originalDescription!),
    };
    final person = personOf(tx.accountId);
    final ids = person == null ? config.selfIdentifiers : identifiersOf(person);
    for (final id in ids) {
      final needle = id.trim().toLowerCase();
      if (needle.isEmpty) continue;
      // Documents (CPF/CNPJ) can sit anywhere; names must open the
      // counterparty, so "Maria Souza" never matches "Jose Maria Souza".
      if (_document.hasMatch(needle)) {
        if (text.contains(needle)) return true;
      } else if (parties.any((p) => p.startsWith(needle))) {
        return true;
      }
    }
    return false;
  }

  static final _document = RegExp(r'^[\d.\-/ ]+$');
  static final _transferWords = RegExp(
    r'^((reembolso|estorno|devolu[cç][aã]o) (de |do |da )?)?(pix (enviado|recebido)( para| de)?|transfer[eê]ncia (enviada|recebida)( pelo pix)?|pagamento com (qr )?pix|ted (enviada|recebida)|doc (enviado|recebido))\s*',
  );
  static final _leadingDocument = RegExp(r'^[\d.\-/ ]+');

  /// Who sent or received the money, lowercase: "Transferência enviada pelo
  /// Pix|Maria Souza" and "Pix recebido de 12.345.678 MARIA LIMA" become
  /// "maria souza" and "maria lima".
  static String counterparty(String description) {
    var p = cleanTitle(description).toLowerCase();
    p = p.replaceFirst(_transferWords, '');
    p = p.replaceFirst(_leadingDocument, '');
    return p.trim();
  }

  DinzoSkipReason? skipReason(DinzoTransaction tx) {
    if (config.ignoredIds.contains(tx.id)) return DinzoSkipReason.ignoredByUser;
    // Dinzo hides it as a transfer between own accounts, but the money left
    // (or came back to) the everyday banks.
    if (isAporte(tx)) return null;
    if (tx.hidden) return DinzoSkipReason.hidden;
    if (isBillPayment(tx)) return DinzoSkipReason.internalTransfer;
    if (isInvestment(tx)) return DinzoSkipReason.investment;
    if (isOutsideDailyBanks(tx) &&
        (isOwnTransfer(tx) ||
            _movesOutside.contains(tx.id) ||
            _texts(tx).any(_brokerEntry.hasMatch))) {
      return DinzoSkipReason.outsideDailyBanks;
    }
    if (tx.isInstallment && tx.installmentCurrent! > 1) {
      return DinzoSkipReason.laterInstallment;
    }
    // Dinzo hides an own-account transfer but not its refund: alone, the
    // refund would look like income. Only hiding is passed on: a refund of
    // a later installment still offsets the purchase recorded in full.
    if (_refunded[tx.id]?.hidden ?? false) return DinzoSkipReason.hidden;
    return null;
  }

  bool isInvestment(DinzoTransaction tx) {
    // A card holds no investments: "Juros" there is interest charged.
    if (accounts[tx.accountId]?.isCreditCard ?? false) return false;
    if (_readsAsInvestmentMove(tx)) return true;
    return _filedAsInvestment(tx);
  }

  /// Whether Dinzo files [tx] under Investimentos.
  bool _filedAsInvestment(DinzoTransaction tx) {
    String? id = tx.categoryId;
    while (id != null) {
      final category = categories[id];
      if (category == null) return false;
      if (category.parentId == null) return _isInvestments(category);
      id = category.parentId;
    }
    return false;
  }

  static bool _isInvestments(DinzoCategory category) =>
      category.parentId == null &&
      category.title.toLowerCase() == 'investimentos';

  /// Aportes and withdrawals Dinzo files elsewhere ("Assinaturas/Serviços"
  /// for a Pix to the OKX), each with the Investimentos subcategory that
  /// fits: "Aplicação" for money going in, "Retirada" for money coming back.
  /// Sent to Dinzo after the sync, so its panel agrees without anyone fixing
  /// it there.
  List<(DinzoTransaction, DinzoCategory)> misfiledAportes(
    List<DinzoTransaction> transactions,
  ) {
    DinzoCategory? under(String title) => categories.values
        .where(
          (c) =>
              c.title == title &&
              categories[c.parentId] != null &&
              _isInvestments(categories[c.parentId]!),
        )
        .firstOrNull;
    final into = under('Aplicação');
    final back = under('Retirada');
    return [
      for (final tx in transactions)
        if (!tx.projected && isAporte(tx) && !_filedAsInvestment(tx))
          if (tx.isDebit ? into : back case final category?) (tx, category),
    ];
  }

  /// Whether [tx] sent money from the everyday banks to be invested, or got
  /// it back: an aporte (or a withdrawal) of the wallet to invest.
  bool isAporte(DinzoTransaction tx) =>
      _aportes.containsKey(tx.id) || _orders.containsKey(tx.id);

  /// The bank the money of an aporte went to (or came from), when known.
  String? aporteBankOf(DinzoTransaction tx) => _aportes[tx.id];

  /// The short name of the bank ("BTG", "Nubank") an account is in.
  String? bankOfAccount(String? accountId) {
    final account = accounts[accountId];
    return account == null ? null : _bankName(account);
  }

  bool _isBankAccount(DinzoAccount? account) =>
      account != null && !account.isCreditCard;

  /// A bank account outside the everyday banks (a broker's): its money is
  /// still the wallets', waiting for an order.
  bool isOutsideAccount(String? accountId) {
    final account = accounts[accountId];
    return _isBankAccount(account) && !isDailyAccount(account!);
  }

  /// Whatever is left of it after [skipReason] was paid to someone else, or
  /// came from someone else (a Pix from the BTG Banking): a record like any
  /// other. The broker's account holds money like any account.
  bool isOutsideDailyBanks(DinzoTransaction tx) =>
      isOutsideAccount(tx.accountId);

  /// Finds the transactions on a bank outside the everyday ones that Dinzo
  /// left visible but whose other side is on another own account: opposite
  /// direction, same amount, up to 3 days apart, the other side hidden or
  /// also outside the everyday banks.
  void _findMovesOutside(List<DinzoTransaction> transactions) {
    _movesOutside.clear();
    final real = transactions.where((t) => !t.projected).toList();
    for (final tx in real) {
      if (tx.hidden || !isOutsideDailyBanks(tx)) continue;
      final other = real.any(
        (t) =>
            t.accountId != tx.accountId &&
            _isBankAccount(accounts[t.accountId]) &&
            t.isDebit != tx.isDebit &&
            (t.amount - tx.amount).abs() < 0.005 &&
            DateTime.parse(t.date)
                    .difference(DateTime.parse(tx.date))
                    .inDays
                    .abs() <=
                3 &&
            !isBillPayment(t) &&
            !isInvestment(t) &&
            (t.hidden || isOwnTransfer(t) || isOutsideDailyBanks(t)),
      );
      if (other) _movesOutside.add(tx.id);
    }
  }

  /// Finds the aportes and withdrawals of the wallet to invest:
  /// - an order: an entry moving money into (or out of) a product the bank
  ///   holds that is an investment there ([isDailyProduct]): "Compra de
  ///   Renda Variável" in the Nubank, "LIQ BOLSA" or "Compra de Tesouro
  ///   Direto" at the BTG ([orderOf]);
  /// - money Dinzo files under Investimentos that leaves an everyday bank
  ///   for a place it does not show, except a broker's account: a Pix to a
  ///   crypto exchange, filed by Dinzo under anything.
  /// Money between own accounts, a broker's too, is none: sent to a broker
  /// it is still money to invest until an order spends it. Both kinds count
  /// from [aportesFrom] on, or when they are records already
  /// ([recorded]).
  void _findAportes(List<DinzoTransaction> transactions, Set<String> recorded) {
    _aportes.clear();
    _orders.clear();
    final real = transactions.where((t) => !t.projected).toList();
    bool daily(DinzoTransaction t) =>
        _isBankAccount(accounts[t.accountId]) &&
        isDailyAccount(accounts[t.accountId]!);
    bool sameMoney(DinzoTransaction a, DinzoTransaction b) =>
        a.isDebit != b.isDebit &&
        (a.amount - b.amount).abs() < 0.005 &&
        DateTime.parse(a.date)
                .difference(DateTime.parse(b.date))
                .inDays
                .abs() <=
            3;
    final cameBack = {
      ..._refunded.keys,
      for (final debit in _refunded.values) debit.id,
    };
    String? fromOf(DinzoTransaction tx) {
      final person = personOf(tx.accountId);
      final since = person == null ? aportesFrom : aportesFromOf[person];
      return since == null ? null : day(since);
    }

    bool counts(DinzoTransaction tx) {
      final from = fromOf(tx);
      return from == null ||
          tx.date.compareTo(from) >= 0 ||
          recorded.contains(tx.id);
    }

    for (final tx in real) {
      // Without a wallet to invest, investment moves are skipped like any
      // other.
      if (toInvestWalletFor(tx) == null) continue;
      if (!_isBankAccount(accounts[tx.accountId]) ||
          isBillPayment(tx) ||
          cameBack.contains(tx.id)) {
        continue;
      }
      final product = orderOf(tx);
      if (product != null) {
        if (counts(tx)) _orders[tx.id] = product;
        continue;
      }
      final there = _outsideBankNamedIn(tx);
      // Money sent to a crypto exchange buys crypto, whatever Dinzo files it
      // under ("Assinaturas/Serviços" for a Pix to the OKX).
      final toExchange = DailyBanks.exchanges.contains(there);
      if (!daily(tx) ||
          !(toExchange || isInvestment(tx)) ||
          _inBank(tx) ||
          _texts(tx).any(_brokerEntry.hasMatch)) {
        continue;
      }
      // Its other side is on another own account: the money changed banks.
      if (real.any(
        (t) =>
            t.accountId != tx.accountId &&
            _isBankAccount(accounts[t.accountId]) &&
            sameMoney(t, tx),
      )) {
        continue;
      }
      if (there != null && !toExchange) continue;
      if (counts(tx)) _aportes[tx.id] = there;
    }
  }

  /// The product [tx] buys or sells, when it is an order: money moving
  /// between a bank account and a product of that bank that is an
  /// investment there. Null for anything else.
  String? orderOf(DinzoTransaction tx) {
    final account = accounts[tx.accountId];
    if (!_isBankAccount(account) || !_inBank(tx)) return null;
    final product = _productOf(tx);
    if (product == null) return null;
    return isDailyProduct(
          DailyBanks.keyOf(_bankName(account!), personOf(account.id)),
          product,
        )
        ? null
        : product;
  }

  /// The bank outside the everyday ones that [tx] names as the other side
  /// ("Pix enviado para OKX SERVICOS DIGITAIS"), if any.
  String? _outsideBankNamedIn(DinzoTransaction tx) {
    for (final text in [tx.description, ?tx.originalDescription]) {
      final bank = KnownTag.bankIn(counterparty(text));
      if (bank != null &&
          !isDailyBank(DailyBanks.keyOf(bank.name, personOf(tx.accountId)))) {
        return bank.name;
      }
    }
    return null;
  }

  void _findInstallmentTotals(List<DinzoTransaction> transactions) {
    _installmentTotals.clear();
    final real = transactions.where((t) => !t.projected && t.isInstallment);
    final later = real.where((t) => t.installmentCurrent! > 1).toList();
    for (final first in real) {
      if (first.installmentCurrent != 1 || first.installmentTotal! < 2) {
        continue;
      }
      final known = <int, double>{};
      var ambiguous = false;
      for (final tx in later) {
        if (!isLaterInstallmentOf(first, tx)) continue;
        if (known.containsKey(tx.installmentCurrent)) ambiguous = true;
        known[tx.installmentCurrent!] = tx.amount;
      }
      if (known.isEmpty || ambiguous) continue;
      _installmentTotals[first.id] = installmentTotal(first, known);
    }
  }

  /// Same purchase: same card, same number of installments, same bank
  /// description, a few cents apart and about a month per installment later.
  static bool isLaterInstallmentOf(
    DinzoTransaction first,
    DinzoTransaction tx,
  ) {
    final n = first.installmentTotal!;
    if (tx.accountId != first.accountId ||
        tx.installmentTotal != n ||
        _purchaseKey(tx) != _purchaseKey(first) ||
        (tx.amount - first.amount).abs() > 0.01 * (n - 1) + 0.001) {
      return false;
    }
    final steps = tx.installmentCurrent! - 1;
    final days = DateTime.parse(tx.date)
        .difference(DateTime.parse(first.date))
        .inDays;
    return days > 0 && days >= 28 * steps - 28 && days <= 31 * steps + 20;
  }

  static String _purchaseKey(DinzoTransaction tx) =>
      (tx.originalDescription ?? tx.description)
          .toLowerCase()
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();

  /// First installment plus each later one; an installment not seen yet
  /// is taken as the closest known one before it (or the first known after).
  static double installmentTotal(
    DinzoTransaction first,
    Map<int, double> known,
  ) {
    final ks = known.keys.toList()..sort();
    var total = first.amount;
    for (var k = 2; k <= first.installmentTotal!; k++) {
      final before = ks.where((x) => x <= k);
      total += known[before.isEmpty ? ks.first : before.last]!;
    }
    return _round2(total);
  }

  void _findBillPaymentPairs(List<DinzoTransaction> transactions) {
    _billPaymentPairs.clear();
    final bankDebits = transactions
        .where(
          (t) => t.isDebit && !(accounts[t.accountId]?.isCreditCard ?? false),
        )
        .toList();
    for (final credit in transactions) {
      if (credit.isDebit ||
          !(accounts[credit.accountId]?.isCreditCard ?? false)) {
        continue;
      }
      final creditDay = DateTime.parse(credit.date);
      for (final debit in bankDebits) {
        if (_billPaymentPairs.contains(debit.id)) continue;
        if ((debit.amount - credit.amount).abs() >= 0.005) continue;
        if (DateTime.parse(debit.date).difference(creditDay).inDays.abs() > 3) {
          continue;
        }
        _billPaymentPairs
          ..add(credit.id)
          ..add(debit.id);
        break;
      }
    }
  }

  /// Pairs each refund credit with a debit on the same account, of the same
  /// amount and description, up to 7 days before it.
  void _findRefunds(List<DinzoTransaction> transactions) {
    _refunded.clear();
    final paired = <String>{};
    for (final credit in transactions) {
      if (credit.isDebit || credit.projected) continue;
      final prefix = _refund.firstMatch(credit.description);
      if (prefix == null) continue;
      final undone = _normalized(credit.description.substring(prefix.end));
      final creditDay = DateTime.parse(credit.date);
      for (final debit in transactions) {
        if (!debit.isDebit || debit.projected || paired.contains(debit.id)) {
          continue;
        }
        if (debit.accountId != credit.accountId) continue;
        if ((debit.amount - credit.amount).abs() >= 0.005) continue;
        final days = creditDay.difference(DateTime.parse(debit.date)).inDays;
        if (days < 0 || days > 7) continue;
        if (_normalized(debit.description) != undone) continue;
        paired.add(debit.id);
        _refunded[credit.id] = debit;
        break;
      }
    }
  }

  static String _normalized(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

  CategoryType categoryTypeOf(DinzoTransaction tx) => isAporte(tx)
      ? CategoryType.investment
      : tx.isDebit
      ? CategoryType.expense
      : CategoryType.income;

  /// Category of transactions Dinzo has not categorised yet. Categorising
  /// them in Dinzo updates the record on the next sync.
  static const String uncategorized = Category.uncategorizedName;

  /// Dinzo is the source of truth: the record gets the Dinzo category as is
  /// (a subcategory such as "Luz"; AUPP knows its parent). A merchant rule or a category mapping, when present, is an
  /// explicit override.
  String resolveCategory(DinzoTransaction tx) {
    if (isAporte(tx)) {
      return tx.isDebit ? Category.investmentName : Category.withdrawalName;
    }
    final rule = config.merchantRules[merchantKey(tx.description)];
    if (rule?.categoryName != null) return rule!.categoryName!;
    final type = categoryTypeOf(tx);
    String? id = tx.categoryId;
    // Walk up the Dinzo tree so mapping a parent covers its subcategories.
    while (id != null) {
      final mapped = config.categoryMap[DinzoConfig.categoryKey(id, type)];
      if (mapped != null) return mapped;
      id = categories[id]?.parentId;
    }
    return categories[tx.categoryId]?.title ?? uncategorized;
  }

  /// Short bank name for the account's tag.
  String? bankTag(DinzoTransaction tx) {
    final account = accounts[tx.accountId];
    if (account == null) return null;
    return _bankName(account);
  }

  static String _bankName(DinzoAccount account) {
    final connector = account.connectorName;
    if (connector == null) return account.title;
    // The bank catalogue knows the connectors' spellings ("C6 Bank" → "C6",
    // "Nubank Empresas" → "Nubank PJ", "BTG Pactual" → "BTG"...).
    return KnownTag.bankIn(connector)?.name ?? connector;
  }

  static final _boleto = RegExp(
    r'boleto|pagamento de conta|pagto\.? conta|pagamento de t[ií]tulo',
  );
  static final _transfer = RegExp(r'transfer[eê]ncia|\bted\b|\bdoc\b');

  /// A card purchase as the card network writes it: merchant and city padded
  /// to fixed width, then the country ("LOJA EXEMPL*LOJA EXE  CAMPINAS   BRA").
  static final _cardDescriptor = RegExp(r'\s{2,}[a-z]{3}$');

  /// C6 Tag (tolls, parking), debited from the account: "C6TAG PEDAGIO" or
  /// the car's plate first ("ABC1D23-VIA EXEMPLO BR000...").
  static final _c6Tag = RegExp(r'^(c6tag\b|[a-z]{3}\d[a-z\d]\d{2}-)');
  static final _c6Investment = RegExp(r'\bcdb\b');

  /// How the money moved: card purchases are "Crédito"; on a bank account the
  /// description tells Pix, boleto or transfer apart, and an expense with a
  /// plain merchant name means a debit card purchase.
  String? methodTag(DinzoTransaction tx) {
    final account = accounts[tx.accountId];
    if (account == null) return null;
    if (account.isCreditCard) return 'Crédito';
    final text = '${tx.description} ${tx.originalDescription ?? ''}'
        .toLowerCase();
    if (text.contains('pix')) return 'Pix';
    if (_boleto.hasMatch(text)) return 'Boleto';
    if (_transfer.hasMatch(text)) return 'Transferência';
    final connector = account.connectorName;
    if (connector == null) return null; // manual account
    if (KnownTag.bankIn(connector)?.name == 'C6') return _c6Method(tx);
    return tx.isDebit ? 'Débito' : null;
  }

  /// C6 often sends a Pix as the other side's name alone ("CLINICA
  /// EXEMPLO", "12.345.678 MARIA SOUZA"), with no "Pix" in it. Its debit
  /// card purchases carry the card descriptor instead.
  String? _c6Method(DinzoTransaction tx) {
    final bank = (tx.originalDescription ?? tx.description)
        .trim()
        .toLowerCase();
    if (_c6Investment.hasMatch(bank)) return null;
    if (_cardDescriptor.hasMatch(bank) || _c6Tag.hasMatch(bank)) {
      return tx.isDebit ? 'Débito' : null;
    }
    return 'Pix';
  }

  List<String> syncedTagsFor(DinzoTransaction tx) => [
    bankTag(tx),
    // An order is paid with nothing: the bank reads it as a debit.
    if (!_orders.containsKey(tx.id)) methodTag(tx),
    // An aporte has one side only: nothing to cancel it out.
    if (isOwnTransfer(tx) && !isAporte(tx)) MoneyAccounts.transferTag,
    // Bought by someone else on this card.
    if (buyerNameOf(tx) != null) People.otherPersonTag,
  ].whereType<String>().toList()..sort();

  /// Dinzo subcategory title → its top-level category title.
  Map<String, String> get parentTitles => {
    for (final c in categories.values)
      if (c.parentId != null && categories[c.parentId] != null)
        c.title: categories[c.parentId]!.title,
  };

  int? resolveWallet(DinzoTransaction tx) {
    if (isAporte(tx)) return toInvestWalletFor(tx);
    final person = personOf(tx.accountId);
    // The merchant rules send to the main person's wallets.
    if (person != null) return defaultWalletOf[person];
    return config.merchantRules[merchantKey(tx.description)]?.walletId ??
        defaultWalletId;
  }

  /// "Aporte do Nubank para o BTG", "Resgate do BTG para o Nubank": the
  /// banks say more than "Pix to myself". A bank that sends only how the
  /// money moved ("Pix", "Tef") gets which way: "Pix enviado" (the bank is
  /// in the tag).
  String titleFor(DinzoTransaction tx) =>
      tidyTitle(_rawTitle(tx), bankName(tx));

  /// How every title from Dinzo is kept: title case ("Paçoca de Goiaba"),
  /// and without the store the bank names, whose logo says it.
  static String tidyTitle(String title, String? bankText) =>
      titleCasePtBr(MerchantBrands.withoutBrand(title, bankText));

  /// Renamed in Dinzo (by the user here, [DinzoSyncService.pushTitle], or
  /// in Dinzo itself): Dinzo keeps the bank's text apart, and both are the
  /// same until someone renames it.
  static bool _renamed(DinzoTransaction tx) =>
      tx.originalDescription != null &&
      tx.originalDescription != tx.description;

  String _rawTitle(DinzoTransaction tx) {
    final own = accounts[tx.accountId];
    final product = _orders[tx.id];
    if (product != null && own != null && !_renamed(tx)) {
      final verb = tx.isDebit
          ? 'Compra'
          : (product == 'Ações' ? 'Venda' : 'Resgate');
      return '$verb de $product no ${_bankName(own)}';
    }
    if (isAporte(tx) && own != null && !_renamed(tx)) {
      final here = _bankName(own);
      final there = aporteBankOf(tx);
      if (there == null) {
        return tx.isDebit ? 'Aporte do $here' : 'Resgate para o $here';
      }
      return tx.isDebit
          ? 'Aporte do $here para o $there'
          : 'Resgate do $there para o $here';
    }
    final title = cleanTitle(tx.description);
    final bare = _bareMethods[title.toLowerCase()];
    if (bare == null) return title;
    final (name, feminine) = bare;
    return tx.isDebit
        ? '$name ${feminine ? 'enviada' : 'enviado'}'
        : '$name ${feminine ? 'recebida' : 'recebido'}';
  }

  /// Descriptions that say only how the money moved (the BTG sends "Pix",
  /// "Tef"), with how to name it and whether the name is feminine.
  static const _bareMethods = {
    'pix': ('Pix', false),
    'tef': ('Transferência', true),
    'ted': ('TED', true),
    'doc': ('DOC', false),
    'transferência': ('Transferência', true),
    'transferencia': ('Transferência', true),
  };

  /// The record as Dinzo alone would have it.
  DinzoSnapshot sourceFor(DinzoTransaction tx) {
    final multiplier = tx.isInstallment ? tx.installmentTotal! : 1;
    final amount = _installmentTotals[tx.id] ?? _round2(tx.amount * multiplier);
    return DinzoSnapshot(
      title: titleFor(tx),
      value: tx.isDebit ? -amount : amount,
      date: tx.date,
      categoryName: resolveCategory(tx),
      walletId: resolveWallet(tx),
      tags: syncedTagsFor(tx),
      accountId: tx.accountId,
      cardFinal: tx.cardNumber?.trim(),
    );
  }

  String? descriptionFor(DinzoTransaction tx) {
    final parts = <String>[];
    if (tx.isInstallment) {
      parts.add(
        'Parcelado em ${tx.installmentTotal}x de '
        '${tx.amount.toStringAsFixed(2).replaceAll('.', ',')}',
      );
    }
    if (tx.notes != null && tx.notes!.trim().isNotEmpty) {
      parts.add(tx.notes!.trim());
    }
    return notesWithBankName(
      parts.isEmpty ? null : parts.join('\n'),
      tx,
      buyer: buyerNameOf(tx),
    );
  }

  static const bankNamePrefix = 'No banco: ';
  static const cardPrefix = 'Cartão final ';
  static const buyerPrefix = 'Compra de: ';

  /// What the bank itself wrote, before any rename in Dinzo or here.
  static String? bankName(DinzoTransaction tx) {
    final name = (tx.originalDescription ?? tx.description)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return name.isEmpty ? null : name;
  }

  /// [notes] with the lines that are the sync's: "No banco: …" ([bankName])
  /// and "Cartão final …" (the card used, when there was one). The rest of
  /// the notes is never touched.
  static String? notesWithBankName(
    String? notes,
    DinzoTransaction tx, {
    String? buyer,
  }) {
    final name = bankName(tx);
    final card = tx.cardNumber?.trim();
    final lines = notes == null || notes.trim().isEmpty
        ? <String>[]
        : notes.split('\n');
    void put(String prefix, String line, {int? after}) {
      final i = lines.indexWhere((l) => l.startsWith(prefix));
      if (i >= 0) {
        lines[i] = line;
      } else if (after != null && after >= 0) {
        lines.insert(after + 1, line);
      } else {
        lines.add(line);
      }
    }

    if (name != null) put(bankNamePrefix, '$bankNamePrefix$name');
    if (card != null && card.isNotEmpty) {
      put(
        cardPrefix,
        '$cardPrefix$card',
        after: lines.indexWhere((l) => l.startsWith(bankNamePrefix)),
      );
    }
    // Who used the card, when it was someone else; gone when unmarked.
    if (buyer != null) {
      put(
        buyerPrefix,
        '$buyerPrefix$buyer',
        after: lines.indexWhere((l) => l.startsWith(cardPrefix)),
      );
    } else {
      lines.removeWhere((l) => l.startsWith(buyerPrefix));
    }
    return lines.isEmpty ? notes : lines.join('\n');
  }

  /// [transactions] must cover the whole [from]..[to] window: a linked
  /// record dated inside it whose transaction is missing is proposed for
  /// removal.
  DinzoSyncPlan plan({
    required List<DinzoTransaction> transactions,
    required List<Record> linkedRecords,
    required DateTime from,
    required DateTime to,
  }) {
    final startDay = day(config.startDate);
    final fromDay = day(from);
    final toDay = day(to);
    final byDinzoId = {
      for (final r in linkedRecords)
        if (r.dinzoId != null) r.dinzoId!: r,
    };
    final seen = <String>{};
    final items = <DinzoPlanItem>[];
    _findBillPaymentPairs(transactions);
    _findRefunds(transactions);
    _findInstallmentTotals(transactions);
    _findAportes(transactions, {
      for (final r in linkedRecords)
        if (r.dinzoId != null &&
            r.category?.categoryType == CategoryType.investment)
          r.dinzoId!,
    });
    _findMovesOutside(transactions);

    for (final tx in transactions) {
      if (tx.projected || tx.date.compareTo(startDay) < 0) continue;
      seen.add(tx.id);
      final existing = byDinzoId[tx.id];
      final reason = skipReason(tx);
      if (reason != null) {
        items.add(
          existing != null
              ? DinzoPlanItem(
                  kind: DinzoPlanKind.remove,
                  transaction: tx,
                  existing: existing,
                  skipReason: reason,
                  selected: !_editedLocally(existing),
                )
              : DinzoPlanItem(
                  kind: DinzoPlanKind.skipped,
                  transaction: tx,
                  skipReason: reason,
                ),
        );
        continue;
      }

      final source = sourceFor(tx);
      if (existing == null) {
        items.add(
          DinzoPlanItem(
            kind: DinzoPlanKind.create,
            transaction: tx,
            source: source,
            desired: source,
            description: descriptionFor(tx),
            categoryType: categoryTypeOf(tx),
          ),
        );
        continue;
      }
      items.add(_compare(tx, source, existing));
    }

    // Linked records whose transaction vanished from the fetched window.
    // One the user kept is still paired with a reissued transaction below;
    // otherwise it is left as it is, never offered again.
    final kept = <DinzoPlanItem>{};
    for (final record in linkedRecords) {
      if (record.dinzoId == null || seen.contains(record.dinzoId)) continue;
      final link = DinzoLink.fromJsonString(record.dinzoSnapshot);
      final date = link?.source.date ?? DinzoSnapshot.ofRecord(record).date;
      if (date.compareTo(fromDay) < 0 || date.compareTo(toDay) > 0) continue;
      final item = DinzoPlanItem(
        kind: DinzoPlanKind.remove,
        existing: record,
        selected: link?.kept != true && !_editedLocally(record),
      );
      if (link?.kept == true) kept.add(item);
      items.add(item);
    }

    _pairReissuedTransactions(items);
    for (var i = 0; i < items.length; i++) {
      if (!kept.contains(items[i])) continue;
      items[i] = DinzoPlanItem(
        kind: DinzoPlanKind.unchanged,
        existing: items[i].existing,
      );
    }
    return DinzoSyncPlan(items);
  }

  /// Three-way, field by field: a field changed in Dinzo (source vs stored
  /// source) takes the new Dinzo value; any other field keeps the record's
  /// current value. A field changed on both sides is a conflict.
  DinzoPlanItem _compare(
    DinzoTransaction tx,
    DinzoSnapshot source,
    Record existing,
  ) {
    final link = DinzoLink.fromJsonString(existing.dinzoSnapshot);
    final current = DinzoSnapshot.ofRecord(
      existing,
      syncedTags: link?.applied.tags ?? const [],
    );
    if (link == null) {
      // Linked without history (should not happen): adopt the record as is.
      return DinzoPlanItem(
        kind: DinzoPlanKind.update,
        transaction: tx,
        source: source,
        desired: current,
        existing: existing,
        categoryType: categoryTypeOf(tx),
      );
    }
    final old = link.source;
    final applied = link.applied;
    if (old.sameFieldsAs(source)) {
      return DinzoPlanItem(
        kind: DinzoPlanKind.unchanged,
        transaction: tx,
        source: source,
        existing: existing,
      );
    }

    var conflict = false;
    T pick<T>(
      T dinzoOld,
      T dinzoNew,
      T appliedValue,
      T currentValue,
      bool Function(T, T) same,
    ) {
      final dinzoChanged = !same(dinzoOld, dinzoNew);
      if (!dinzoChanged) return currentValue;
      final localChanged = !same(appliedValue, currentValue);
      if (localChanged && !same(currentValue, dinzoNew)) conflict = true;
      return dinzoNew;
    }

    bool eq<T>(T a, T b) => a == b;
    bool eqMoney(double a, double b) => (a - b).abs() < 0.005;

    final newCategory = source.categoryName ?? old.categoryName;
    final desired = DinzoSnapshot(
      title: pick(old.title, source.title, applied.title, current.title, eq),
      value: pick(
        old.value,
        source.value,
        applied.value,
        current.value,
        eqMoney,
      ),
      date: pick(old.date, source.date, applied.date, current.date, eq),
      categoryName: pick(
        old.categoryName,
        newCategory,
        applied.categoryName,
        current.categoryName,
        eq,
      ),
      walletId: pick(
        old.walletId,
        source.walletId,
        applied.walletId,
        current.walletId,
        eq,
      ),
      tags: pick(
        old.tags,
        source.tags,
        applied.tags,
        current.tags,
        DinzoSnapshot.sameTags,
      ),
      accountId: source.accountId,
    );
    return DinzoPlanItem(
      kind: conflict ? DinzoPlanKind.conflict : DinzoPlanKind.update,
      transaction: tx,
      source: source,
      desired: desired,
      existing: existing,
      categoryType: categoryTypeOf(tx),
      selected: !conflict,
    );
  }

  bool _editedLocally(Record record) {
    final link = DinzoLink.fromJsonString(record.dinzoSnapshot);
    if (link == null) return false;
    return !DinzoSnapshot.ofRecord(
      record,
      syncedTags: link.applied.tags,
    ).sameFieldsAs(link.applied);
  }

  /// Banks re-issue a pending card purchase under a new id once it posts.
  /// A removal plus a creation on the same account, same direction, close
  /// amount (±2%) and date (±7 days) becomes one update that rebinds the
  /// record to the new id, instead of delete + create.
  void _pairReissuedTransactions(List<DinzoPlanItem> items) {
    final removals = items
        .where((i) => i.kind == DinzoPlanKind.remove && i.transaction == null)
        .toList();
    final creations = items
        .where((i) => i.kind == DinzoPlanKind.create)
        .toList();
    for (final removal in removals) {
      final link = DinzoLink.fromJsonString(removal.existing!.dinzoSnapshot);
      final old = link?.source;
      if (old == null || old.accountId == null) continue;
      DinzoPlanItem? match;
      for (final creation in creations) {
        final s = creation.source!;
        if (s.accountId != old.accountId) continue;
        if (s.value.sign != old.value.sign) continue;
        if ((s.value - old.value).abs() > old.value.abs() * 0.02 + 0.01) {
          continue;
        }
        final days = DateTime.parse(s.date)
            .difference(DateTime.parse(old.date))
            .inDays
            .abs();
        if (days > 7) continue;
        match = creation;
        break;
      }
      if (match == null) continue;
      creations.remove(match);
      items[items.indexOf(match)] = _compare(
        match.transaction!,
        match.source!,
        removal.existing!,
      );
      items.remove(removal);
    }
  }
}
