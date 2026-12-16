import 'package:aupp/models/wallet.dart';
import 'package:aupp/services/service-config.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import 'people.dart';

/// The wallets of each person. The main person of this install
/// ([People.mainPerson]) uses the wallets with no person, the ones that were
/// always there; anyone else gets a default wallet and a wallet to invest of
/// her own, made the first time they are needed.
class PersonWallets {
  PersonWallets._();

  /// Whose [wallet] is.
  static String personOf(Wallet wallet) => wallet.person ?? People.mainPerson;

  static bool _isMain(String personId) => personId == People.mainPerson;

  /// The default wallet of [personId], made if missing.
  static Future<Wallet> defaultOf(String personId) async {
    final db = ServiceConfig.database;
    if (_isMain(personId)) return (await db.getDefaultWallet())!;
    return await db.getDefaultWallet(person: personId) ??
        await ensure(personId);
  }

  /// The wallet to invest of [personId], if there is one.
  static Future<Wallet?> toInvestOf(String personId) async {
    final owner = _isMain(personId) ? null : personId;
    for (final w in await ServiceConfig.database.getAllWallets()) {
      if (w.isInvestmentReserve && !w.isArchived && w.person == owner) {
        return w;
      }
    }
    return null;
  }

  /// Makes the default wallet and the wallet to invest of [personId] when
  /// she has none. Returns the default one.
  static Future<Wallet> ensure(String personId) async {
    final db = ServiceConfig.database;
    if (_isMain(personId)) return (await db.getDefaultWallet())!;
    final name = People.nameOf(personId);
    var wallets = await db.getAllWallets();
    if (!wallets.any((w) => w.person == personId && w.isDefault)) {
      await db.addWallet(
        Wallet(
          'Carteira de $name',
          isDefault: true,
          sortOrder: wallets.length,
          person: personId,
        ),
      );
      wallets = await db.getAllWallets();
    }
    if (!wallets.any((w) => w.person == personId && w.isInvestmentReserve)) {
      await db.addWallet(
        Wallet(
          'Para investir de $name',
          kind: WalletKind.toInvest,
          iconCodePoint: FontAwesomeIcons.seedling.data.codePoint,
          sortOrder: wallets.length,
          person: personId,
        ),
      );
    }
    return (await db.getDefaultWallet(person: personId))!;
  }
}
