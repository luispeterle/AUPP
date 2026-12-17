import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/dinzo/dinzo-default-categories.dart';
import 'package:aupp/services/database/change-log.dart';
import 'package:aupp/services/database/dinzo-duplicates.dart';
import 'package:sqflite/sqflite.dart';

import '../logger.dart';

class SqliteMigrationService {
  static final _logger = Logger.withClass(SqliteMigrationService);

  /// A database older than this is not opened: every device was past it when
  /// the migrations before it were removed.
  static const oldestSupported = 36;

  static const _categoriesTable = """
    CREATE TABLE categories (
        name  TEXT,
        color TEXT,
        icon INTEGER,
        category_type INTEGER,
        last_used INTEGER,
        record_count INTEGER DEFAULT 0,
        is_archived INTEGER DEFAULT 0,
        sort_order INTEGER DEFAULT 0,
        icon_emoji TEXT,
        parent_name TEXT,
        PRIMARY KEY (name, category_type)
    )""";

  static const _recordsTable = """
    CREATE TABLE records (
        id          INTEGER  PRIMARY KEY AUTOINCREMENT,
        datetime    INTEGER,
        timezone    TEXT,
        value       REAL,
        title       TEXT,
        description TEXT,
        category_name TEXT,
        category_type INTEGER,
        recurrence_id TEXT,
        wallet_id   INTEGER,
        transfer_wallet_id INTEGER,
        dinzo_id TEXT,
        dinzo_snapshot TEXT,
        estimate_link TEXT,
        refund_link TEXT,
        budget_group TEXT,
        iof_link TEXT
    )""";

  static const _walletsTable = """
    CREATE TABLE wallets (
        id            INTEGER PRIMARY KEY AUTOINCREMENT,
        name          TEXT,
        color         TEXT,
        icon          INTEGER,
        icon_emoji    TEXT,
        initial_amount REAL DEFAULT 0,
        is_archived   INTEGER DEFAULT 0,
        is_default    INTEGER DEFAULT 0,
        is_predefined INTEGER DEFAULT 0,
        sort_order    INTEGER DEFAULT 0,
        kind          TEXT NOT NULL DEFAULT 'normal',
        person        TEXT
    )""";

  static const _patternsTable = """
    CREATE TABLE recurrent_record_patterns (
        id          TEXT  PRIMARY KEY,
        datetime    INTEGER,
        timezone    TEXT,
        value       REAL,
        title       TEXT,
        description TEXT,
        category_name TEXT,
        category_type INTEGER,
        last_update INTEGER,
        recurrent_period INTEGER,
        recurrence_id TEXT,
        date_str TEXT,
        tags TEXT,
        end_date INTEGER,
        wallet_id INTEGER,
        transfer_wallet_id INTEGER,
        custom_interval_value INTEGER,
        custom_interval_unit INTEGER,
        payment_codes TEXT
    )""";

  static const _recordsTagsTable = """
    CREATE TABLE records_tags (
       record_id INTEGER NOT NULL,
       tag_name TEXT NOT NULL,
       PRIMARY KEY (record_id, tag_name)
    )""";

  /// Tags that exist before any record uses them: the payment methods,
  /// always, and the banks the Dinzo sync finds (see ForkTags).
  static const _forkTagsTable =
      'CREATE TABLE fork_tags (name TEXT PRIMARY KEY)';

  /// One record per Dinzo transaction ([removeDinzoDuplicates]).
  static const _recordsIndex =
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_records_dinzo_id '
      'ON records(dinzo_id) WHERE dinzo_id IS NOT NULL';

  static Future<void> _createRecordTriggers(DatabaseExecutor db) async {
    await db.execute("""
      CREATE TRIGGER update_category_usage
      AFTER INSERT ON records
      FOR EACH ROW
      BEGIN
          UPDATE categories
          SET record_count = record_count + 1,
              last_used = strftime('%s', 'now') * 1000
          WHERE name = NEW.category_name AND category_type = NEW.category_type;
      END""");
    await db.execute("""
      CREATE TRIGGER update_category_usage_on_update
      AFTER UPDATE OF category_name, category_type ON records
      FOR EACH ROW
      WHEN NEW.category_name IS NOT OLD.category_name
        OR NEW.category_type IS NOT OLD.category_type
      BEGIN
          UPDATE categories
          SET record_count = record_count + 1,
              last_used = strftime('%s', 'now') * 1000
          WHERE name = NEW.category_name AND category_type = NEW.category_type;
          UPDATE categories
          SET record_count = record_count - 1
          WHERE name = OLD.category_name AND category_type = OLD.category_type;
      END""");
    await db.execute("""
      CREATE TRIGGER update_category_usage_on_delete
      AFTER DELETE ON records
      FOR EACH ROW
      BEGIN
          UPDATE categories
          SET record_count = record_count - 1
          WHERE name = OLD.category_name AND category_type = OLD.category_type;
      END""");
    await db.execute("""
      CREATE TRIGGER delete_record_tags
      AFTER DELETE ON records
      FOR EACH ROW
      BEGIN
          DELETE FROM records_tags WHERE record_id = OLD.id;
      END""");
  }

  static const defaultWalletName = 'Conta corrente';

  /// Payment methods every install starts with (names match KnownTag).
  static const defaultForkTags = [
    'Pix',
    'Crédito',
    'Débito',
    'Boleto',
    'Transferência',
  ];

  /// Only 36 → 37 is converted (one record per Dinzo transaction); a
  /// database from before that is not.
  static Future<void> onUpgrade(Database db, int oldVersion, int newVersion) =>
      _upgrade(db, oldVersion, newVersion, log: true);

  /// [onUpgrade] for a copy that is only read (the other device's file, the
  /// sync's base): what it removes is not written in its change log, which
  /// would join this device's.
  static Future<void> onUpgradeCopy(
    Database db,
    int oldVersion,
    int newVersion,
  ) => _upgrade(db, oldVersion, newVersion, log: false);

  static Future<void> _upgrade(
    Database db,
    int oldVersion,
    int newVersion, {
    required bool log,
  }) async {
    if (oldVersion < 36 || oldVersion >= newVersion || newVersion > 40) {
      throw StateError('Banco de dados antigo demais (versão $oldVersion)');
    }
    if (oldVersion < 37) {
      await removeDinzoDuplicates(db, device: 'Atualização do app', log: log);
      await db.execute('DROP INDEX IF EXISTS idx_records_dinzo_id');
      await db.execute(_recordsIndex);
    }
    if (oldVersion < 38 && newVersion >= 38) {
      // Whose each wallet is; the ones already there are the main person's.
      final columns = await db.rawQuery('PRAGMA table_info(wallets)');
      if (!columns.any((c) => c['name'] == 'person')) {
        await db.execute('ALTER TABLE wallets ADD COLUMN person TEXT');
      }
    }
    if (oldVersion < 39 && newVersion >= 39) {
      // The person's own preferences, in her database.
      await db.execute(spacePrefsTable);
      // This device's database (not a copy read from the other device):
      // what lived in the preferences moves in.
      if (log) await SpacePrefs.moveFromPreferences(db);
    }
    if (oldVersion < 40 && newVersion >= 40) {
      // The IOF charge points at the purchase it taxes (IofLink).
      await db.execute('ALTER TABLE records ADD COLUMN iof_link TEXT');
    }
  }

  /// Preferences of the database's person ([SpacePrefs]).
  static const spacePrefsTable =
      'CREATE TABLE IF NOT EXISTS space_prefs '
      '(key TEXT PRIMARY KEY, value TEXT)';

  static Future<void> onCreate(Database db, int version) async {
    _logger.info('Creating new database (version $version)');
    await db.execute(_categoriesTable);
    await db.execute(_recordsTable);
    await db.execute(_recordsTagsTable);
    await db.execute(_patternsTable);
    await db.execute(_walletsTable);
    await db.execute(_forkTagsTable);
    await db.execute(ChangeLog.createTable);
    await db.execute(spacePrefsTable);
    await db.execute(_recordsIndex);
    await _createRecordTriggers(db);

    final batch = db.batch();
    for (final category in dinzoDefaultCategories()) {
      batch.insert('categories', category.toMap());
    }
    for (final tag in defaultForkTags) {
      batch.insert('fork_tags', {'name': tag});
    }
    await batch.commit(noResult: true);

    await db.rawInsert(
      "INSERT INTO wallets (name, is_default, sort_order) VALUES (?, 1, 0)",
      [defaultWalletName],
    );
  }
}
