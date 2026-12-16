class PreferencesKeys {




  // Custom folder holding movements.db. Empty string means the platform
  // default location is used. Device-local, so it is excluded from portable
  // backup/restore. Only honored on desktop, where SQLite can open real
  // filesystem paths.
  static const databaseFolderPath = 'databaseFolderPath';

  // Homepage





  static const categoryListSortOption = 'defaultCategoryListSortOption';

  // Wallets
  static const walletListSortOption = 'defaultWalletListSortOption';



  // Wallet filter defaults (stored as StringList of wallet IDs; empty = all
  // accounts). The sync clears them by prefix.
  static const homePageWalletFilter = 'homePageWalletFilter_1';

  // The Extrato also lists records hidden with the "Oculto" tag.
  static const extratoShowHidden = 'extratoShowHidden';
  static const extratoShowBudgetGroups = 'extratoShowBudgetGroups';

  // The Extrato shows a subcategory's record with its parent's icon.
  static const extratoParentIcon = 'extratoParentIcon';

  // The user's companies and which bank accounts are theirs (JSON,
  // portable), and the accounts this device leaves out of the Extrato.
  static const companies = 'empresas';
  static const hiddenAccounts = 'contasOcultas';

  // The people sharing the Dinzo subscription and what is whose (JSON,
  // portable); the person this install is locked to and the person the
  // screens show (device only).
  static const people = 'pessoas';
  // The spaces (one database per person) this install holds, and the one
  // the screens show (device only).
  static const spacesHere = 'espacosDaInstalacao';
  static const activeSpace = 'espacoAtivo';
  static const installationPerson = 'pessoaDaInstalacao';
  static const personView = 'pessoaVisao';
  static const walletsTabWalletFilter = 'walletsTabWalletFilter_1';

  // Currency




  // Dinzo integration
  static const dinzoApiKey = 'dinzoApiKey'; // never exported to backups
  static const brapiApiKey = 'brapiApiKey'; // never exported to backups
  static const dinzoConfig = 'dinzoConfig';
  // This device reaches the Dinzo through the sync server (device only).
  static const dinzoBridge = 'dinzoPonte';

  /// The month ("2026-12") of the last whole Dinzo sync: one device does it
  /// once a month, and the mark (synced) tells the others it is done.
  static const dinzoFullMonth = 'dinzoCompletoMes';
  static const dinzoLastSync = 'dinzoLastSync';
  static const dailyBanks = 'dailyBanks';
  static const dailyProducts = 'dailyProducts';
  static const welcomeSeen = 'welcomeSeen';
  static const cryptoQuotesMain = 'cryptoQuotesMain';
  static const cryptoQuotesUpdatedAt = 'cryptoQuotesUpdatedAt';
  static const cryptoQuotesUsd = 'cryptoQuotesUsd';
  static const assetNotes = 'assetNotes';
  static const portfolioDiagram = 'portfolioDiagram';
  static const assetLots = 'assetLots';
  // Income split (Settings → Orçamento, BudgetPlan), portable.
  static const budgetPlan = 'budgetPlan';
  // Calculator disguise on start (lib/disguise/), off by default, portable.
  static const disguiseEnabled = 'disguiseEnabled';
  // Spending wallets (Extrato's "Total" column, TotalWallets), by name, portable.
  static const totalWallets = 'totalWallets';
  // Paper money wallet, where manual records go (CashWallet), by name, portable.
  static const cashWallet = 'cashWallet';
  // Dinzo request budget (DinzoRateLimiter), device-only.
  static const dinzoRequestLog = 'dinzoRequestLog';
  static const dinzoBlockedUntil = 'dinzoQuotaBlockedUntil';
  static const dinzoRequestDaily = 'dinzoRequestDaily'; // minute -> count, 24 h
  static const dinzoServerRemaining =
      'dinzoServerRemaining'; // last RateLimit r=
  // Tesouro and stocks bought in an everyday bank, not settled yet
  // (DailyMoney.inTransit), device-only: each device syncs the Dinzo.
  static const dinzoInTransit = 'dinzoInTransit';

  // Disguise calculator tape (lib/disguise), device-only.
  static const calcTape = 'calcTape';
}
