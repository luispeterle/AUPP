import 'package:aupp/models/wallet.dart';
import 'package:aupp/services/total-wallets.dart';

import 'person-wallets.dart';

/// What the wallets of the person shown hold, by purpose; everyone's,
/// summed, for null. Each person's default wallet is her money to spend:
/// someone else's is never a goal of the main person, nor her wallet to
/// invest part of his.
typedef WalletParts = ({
  double spending,
  double goals,
  double toInvest,
  Set<int> spendingIds,
  Set<int> defaultIds,
});

/// The wallets as "Carteira e aporte" reads them.
typedef PortfolioMoney = ({
  double spending,
  double available,
  double goals,
  double reserve,
  double opportunity,
});

class ViewWallets {
  ViewWallets._();

  /// [split], with the reserves among the goals apart.
  static PortfolioMoney portfolio(Iterable<Wallet> wallets, String? person) {
    final parts = split(wallets, person);
    var reserve = 0.0, opportunity = 0.0;
    for (final w in wallets) {
      if (w.isArchived || w.id == null) continue;
      if (person != null && PersonWallets.personOf(w) != person) continue;
      if (parts.spendingIds.contains(w.id) || w.isInvestmentReserve) continue;
      final balance = w.balance ?? w.initialAmount;
      if (w.isEmergencyReserve) reserve += balance;
      if (w.isOpportunityReserve) opportunity += balance;
    }
    return (
      spending: parts.spending,
      available: parts.toInvest,
      goals: parts.goals,
      reserve: reserve,
      opportunity: opportunity,
    );
  }

  /// [wallets] with their balances ([Wallet.balance]).
  static WalletParts split(Iterable<Wallet> wallets, String? person) {
    final byPerson = <String, List<Wallet>>{};
    for (final w in wallets) {
      final owner = PersonWallets.personOf(w);
      if (person != null && owner != person) continue;
      byPerson.putIfAbsent(owner, () => []).add(w);
    }
    var spending = 0.0, goals = 0.0, toInvest = 0.0;
    final spendingIds = <int>{}, defaultIds = <int>{};
    for (final own in byPerson.values) {
      final defaultId = own
          .where((w) => w.isDefault && !w.isArchived)
          .firstOrNull
          ?.id;
      final spend = {...TotalWallets.idsIn(own, defaultId), ?defaultId};
      spendingIds.addAll(spend);
      if (defaultId != null) defaultIds.add(defaultId);
      for (final w in own) {
        if (w.isArchived) continue;
        final balance = w.balance ?? w.initialAmount;
        if (w.id == defaultId) {
          spending += balance;
        } else if (w.isInvestmentReserve) {
          toInvest += balance;
        } else if (!spend.contains(w.id) &&
            TotalWallets.isGoal(w, defaultId)) {
          goals += balance;
        }
      }
    }
    return (
      spending: spending,
      goals: goals,
      toInvest: toInvest,
      spendingIds: spendingIds,
      defaultIds: defaultIds,
    );
  }
}
