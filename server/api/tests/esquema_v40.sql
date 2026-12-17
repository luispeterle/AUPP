CREATE TABLE categories (
            name  TEXT,
            color TEXT,
            icon INTEGER,
            category_type INTEGER,
            last_used INTEGER,
            record_count INTEGER DEFAULT 0,
            is_archived INTEGER DEFAULT 0,
            sort_order INTEGER DEFAULT 0,
            icon_emoji TEXT, parent_name TEXT,
            PRIMARY KEY (name, category_type)
        );
CREATE TABLE records_tags (
           record_id INTEGER NOT NULL,
           tag_name TEXT NOT NULL,
           PRIMARY KEY (record_id, tag_name)
        );
CREATE TABLE fork_tags (name TEXT PRIMARY KEY);
CREATE TABLE change_log (id INTEGER PRIMARY KEY AUTOINCREMENT, at INTEGER NOT NULL, device TEXT NOT NULL, action TEXT NOT NULL, target TEXT NOT NULL, title TEXT NOT NULL, before_values TEXT, after_values TEXT);
CREATE TABLE android_metadata (locale TEXT);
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
        refund_link TEXT
    , budget_group TEXT, iof_link TEXT);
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
        kind          TEXT NOT NULL DEFAULT 'normal'
    , person TEXT);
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
    );
CREATE TABLE space_prefs (key TEXT PRIMARY KEY, value TEXT);
CREATE UNIQUE INDEX idx_records_dinzo_id ON records(dinzo_id) WHERE dinzo_id IS NOT NULL;
CREATE TRIGGER update_category_usage
      AFTER INSERT ON records
      FOR EACH ROW
      BEGIN
          UPDATE categories
          SET record_count = record_count + 1,
              last_used = strftime('%s', 'now') * 1000
          WHERE name = NEW.category_name AND category_type = NEW.category_type;
      END;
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
      END;
CREATE TRIGGER update_category_usage_on_delete
      AFTER DELETE ON records
      FOR EACH ROW
      BEGIN
          UPDATE categories
          SET record_count = record_count - 1
          WHERE name = OLD.category_name AND category_type = OLD.category_type;
      END;
CREATE TRIGGER delete_record_tags
      AFTER DELETE ON records
      FOR EACH ROW
      BEGIN
          DELETE FROM records_tags WHERE record_id = OLD.id;
      END;
