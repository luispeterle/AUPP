import 'package:aupp/dinzo/dinzo-models.dart';

/// The Dinzo's overview totals, computed here from the accounts (so they can
/// be told person by person). Checked against the overview by
/// scripts/dinzo-audit.sh.
class ComputedTotals {
  ComputedTotals._();

  static bool _counts(DinzoAccount a) =>
      !a.archived && !a.excludeFromTotals && a.balance != null;

  /// `overview.card_debt`: the cards' used limit.
  static double cardDebt(Iterable<DinzoAccount> accounts) => accounts
      .where((a) => a.isCreditCard && _counts(a))
      .fold(0.0, (sum, a) => sum + a.balance!);

  /// `overview.bank_balance`: the bank accounts.
  static double bankBalance(Iterable<DinzoAccount> accounts) => accounts
      .where((a) => !a.isCreditCard && _counts(a))
      .fold(0.0, (sum, a) => sum + a.balance!);
}
