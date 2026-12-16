import 'dart:typed_data';
import 'package:aupp/services/app-platform.dart';
import 'package:aupp/services/web/web-database-factory.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/records/refund-link.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:aupp/demo/demo-mode.dart';
import 'package:aupp/helpers/datetime-utility-functions.dart';
import 'package:aupp/models/category-type.dart';
import 'package:aupp/models/category.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/models/recurrent-record-pattern.dart';
import 'package:aupp/services/database/change-log.dart';
import 'package:aupp/services/database/database-interface.dart';
import 'package:aupp/services/database/sqlite-migration-service.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:uuid/uuid.dart';

import '../../models/record-tag-association.dart';
import '../../models/wallet.dart';
import '../logger.dart';
import 'exceptions.dart';

class SqliteDatabase implements DatabaseInterface {
  /// SqliteDatabase is an implementation of DatabaseService using sqlite3 database.
  /// It is implemented using Singleton pattern.
  ///
  static final _logger = Logger.withClass(SqliteDatabase);

  SqliteDatabase._privateConstructor();
  static final SqliteDatabase instance = SqliteDatabase._privateConstructor();
  static int get version => 39;
  /// The open database of each space ([Spaces]): the current space's.
  static final Map<String, Database?> _dbs = {};
  static Database? get _db => _dbs[Spaces.current];

  /// The current space's database when it is open, without opening it.
  static Database? get openHandle => _db;
  static set _db(Database? db) => _dbs[Spaces.current] = db;

  static const String databaseFileName = 'movements.db';

  /// The current space's database file ([Spaces.fileOf]).
  static String get currentFileName => Spaces.fileOf(Spaces.current);

  /// SQLite journal sidecars that may sit next to the database file.
  static const List<String> _journalSuffixes = ['-wal', '-shm', '-journal'];

  /// Called after every database write (set by whoever consumes the
  /// notifications, e.g. the automatic database copy). Fire-and-forget:
  /// listeners must never throw.
  static void Function()? onDatabaseChanged;

  static final ValueNotifier<int> dataChangeNotifier = ValueNotifier(0);

  /// Opened without writes: the data came from a newer app
  /// (HybridSync.readOnly). Anything that writes fails.
  static bool readOnly = false;
  static bool _testDatabase = false;

  /// Closes the database and opens it again without writes. A test's
  /// in-memory database has no file to reopen: it stays as it is.
  static Future<void> reopenReadOnly() async {
    readOnly = true;
    if (_testDatabase) return;
    final open = _db;
    _db = null;
    await open?.close();
  }

  /// The data changed without going through the methods here (another
  /// device's data joined in).
  static void notifyChanged() => _notifyDatabaseChanged();

  /// Whether a write now is in what the screens show: the space on view,
  /// or any when they show everyone together. Work in another space
  /// ([Spaces.runInSpace]) changes no screen.
  /// Called with each database right after it opens (its space's
  /// preferences fill their cache).
  static Future<void> Function(Database db)? onOpened;

  static bool get writeIsOnScreen =>
      Spaces.zone == null || Spaces.zone == Spaces.active || Spaces.together;

  /// Runs [action] for the screens: outside any space's zone, so nothing a
  /// screen starts (a reload, a timer) inherits the space of the write.
  static void forScreens(void Function() action) {
    if (!writeIsOnScreen) return;
    Zone.root.run(action);
  }

  static void _notifyDatabaseChanged() {
    try {
      // In the write's own space: it marks that space's data to send.
      onDatabaseChanged?.call();
    } catch (e, st) {
      _logger.handle(e, st, 'Database change listener failed');
    }
    forScreens(() {
      try {
        dataChangeNotifier.value++;
      } catch (e, st) {
        _logger.handle(e, st, 'Database change notifier failed');
      }
    });
  }

  /// Closes every space's database: the spaces of this install changed
  /// (the first sync's choice), and a file may now be another space's.
  static Future<void> closeAll() async {
    for (final db in _dbs.values) {
      await db?.close();
    }
    _dbs.clear();
  }

  /// For testing only: allows setting a custom database instance
  @visibleForTesting
  static void setDatabaseForTesting(Database? db) {
    _db = db;
    _testDatabase = db != null;
    readOnly = false;
  }

  Future<Database?> get database async {
    if (_db != null) return _db;

    // if _database is null we instantiate it
    _db = await init();
    return _db;
  }

  /// Directory holding the database file: the user-picked custom folder
  /// when one is set (desktop only), otherwise the platform default.
  /// A custom folder that no longer exists falls back to the default so a
  /// stale preference can never prevent the app from starting.
  static Future<String> getDatabaseDirectory() async {
    // The browser keeps its databases by name (IndexedDB).
    if (AppPlatform.isWeb) return DemoMode.databaseDirectory('/aupp');
    if (AppPlatform.isDesktop) {
      final prefs = await SharedPreferences.getInstance();
      final custom = prefs.getString(PreferencesKeys.databaseFolderPath);
      if (custom != null && custom.isNotEmpty) {
        if (await Directory(custom).exists()) {
          return DemoMode.databaseDirectory(custom);
        }
        _logger.warning(
          'Custom database folder is gone, using the default location: $custom',
        );
      }
      // For desktop platforms, use application documents directory
      // This ensures we write to a writable location, not inside AppImage mount
      final appDocDir = await getApplicationDocumentsDirectory();
      final databasePath = join(appDocDir.path, 'aupp');
      final dir = Directory(databasePath);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return DemoMode.databaseDirectory(databasePath);
    } else {
      // For mobile platforms, use the default sqflite path
      return DemoMode.databaseDirectory(await getDatabasesPath());
    }
  }

  /// Closes the demo's database and deletes its files, without opening it:
  /// one left by an old version can no longer be opened (no migrations from
  /// before the current schema). Never touches the real database.
  static Future<void> deleteDemoFiles() async {
    if (!DemoMode.active) return;
    final dir = await getDatabaseDirectory();
    if (basename(dir) != DemoMode.folderName) return;
    await _db?.close();
    _db = null;
    for (final suffix in ['', ..._journalSuffixes]) {
      final file = File(join(dir, '$currentFileName$suffix'));
      if (await file.exists()) await file.delete();
    }
  }

  /// Copies the active database file (plus any journal sidecars) into
  /// [targetDir], creating it if needed. Returns false when there is
  /// nothing to copy or the copy fails. Never touches preferences and
  /// never deletes the source: callers switch over on success.
  static Future<bool> relocateDatabase(String targetDir) async {
    try {
      final currentDir = await getDatabaseDirectory();
      final currentFile = File(join(currentDir, Spaces.fileOf(Spaces.home)));
      if (!await currentFile.exists()) {
        _logger.warning('No database file to relocate at ${currentFile.path}');
        return false;
      }
      final target = Directory(targetDir);
      if (join(target.path, basename(currentFile.path)) == currentFile.path) {
        return true;
      }
      if (!await target.exists()) {
        await target.create(recursive: true);
      }
      // Every space's database moves together.
      for (final space in Spaces.here) {
        final name = Spaces.fileOf(space);
        for (final suffix in ['', ..._journalSuffixes]) {
          final source = File(join(currentDir, '$name$suffix'));
          if (await source.exists()) {
            await source.copy(join(target.path, '$name$suffix'));
          }
        }
      }
      _logger.info('Database relocated to ${target.path}');
      return true;
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to relocate database to $targetDir');
      return false;
    }
  }

  /// Creates a consistent snapshot of the live database in a temporary
  /// file using `VACUUM INTO`, which is safe to copy while the app runs
  /// (unlike copying the live file, which can catch a partial write or
  /// an uncheckpointed journal). Returns null when the snapshot fails;
  /// callers must not fail their own operation because of it.
  static Future<File?> createDatabaseSnapshot() async {
    try {
      final tempDir = await getTemporaryDirectory();
      final snapshot = File(join(
        tempDir.path,
        'aupp_snapshot_${DateTime.now().millisecondsSinceEpoch}.db',
      ));
      final db = await instance.database;
      if (db == null) {
        _logger.warning('No open database to snapshot');
        return null;
      }
      final escapedPath = snapshot.path.replaceAll("'", "''");
      await db.execute("VACUUM INTO '$escapedPath'");
      return snapshot;
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to create database snapshot');
      return null;
    }
  }

  /// Whether [path] is a whole database this app can open: passes SQLite's own
  /// check, has the main tables, is not from a newer schema. Returns its number
  /// of records, or null if it is not usable. Never touches the live database.
  static Future<int?> checkDatabaseFile(String path) async {
    Database? db;
    try {
      db = await databaseFactory.openDatabase(
        path,
        // Read only forces a second connection, which the browser refuses:
        // there it is opened as is (a scratch copy, thrown away after).
        options: AppPlatform.isWeb
            ? OpenDatabaseOptions()
            : OpenDatabaseOptions(readOnly: true, singleInstance: false),
      );
      final result = await db.rawQuery('PRAGMA integrity_check');
      if (result.length != 1 || result.first.values.first != 'ok') {
        _logger.warning('Database file failed the integrity check: $result');
        return null;
      }
      final schema = Sqflite.firstIntValue(
        await db.rawQuery('PRAGMA user_version'),
      );
      if (schema == null ||
          schema > version ||
          schema < SqliteMigrationService.oldestSupported) {
        _logger.warning('Database file has an unsupported schema: $schema');
        return null;
      }
      for (final table in ['wallets', 'categories']) {
        await db.rawQuery('SELECT 1 FROM $table LIMIT 1');
      }
      return Sqflite.firstIntValue(
        await db.rawQuery('SELECT COUNT(*) FROM records'),
      );
    } catch (e, st) {
      _logger.handle(e, st, 'Database file could not be checked');
      return null;
    } finally {
      await db?.close();
    }
  }

  /// The current space's database as bytes: a consistent copy, how the
  /// browser (which has no files) packs and keeps it.
  static Future<Uint8List?> databaseBytes() async {
    final db = await instance.database;
    if (db == null) return null;
    if (AppPlatform.isWeb) return databaseFactory.readDatabaseBytes(db.path);
    final dir = await Directory.systemTemp.createTemp('aupp_bytes');
    try {
      final copy = join(dir.path, 'copia.db');
      await db.execute("VACUUM INTO '${copy.replaceAll("'", "''")}'");
      return await File(copy).readAsBytes();
    } finally {
      await dir.delete(recursive: true);
    }
  }

  /// A database made from [bytes] beside the app's own, to be checked or read
  /// (a received snapshot, a base): a temporary file on a device, a name in
  /// the browser's storage. Remove it with [dropScratch].
  static Future<String> scratch(String name, Uint8List bytes) async {
    final String path;
    if (AppPlatform.isWeb) {
      path = '/aupp/tmp/$name';
    } else {
      final dir = await Directory(
        join((await getTemporaryDirectory()).path, 'aupp_scratch'),
      ).create(recursive: true);
      path = join(dir.path, name);
    }
    await databaseFactory.writeDatabaseBytes(path, bytes);
    return path;
  }

  static Future<void> dropScratch(String path) async {
    try {
      await databaseFactory.deleteDatabase(path);
    } catch (e, st) {
      _logger.handle(e, st, 'Could not remove a scratch database');
    }
  }

  /// Puts [bytes] in place of the current space's database and opens it.
  static Future<void> replaceWithBytes(Uint8List bytes) async {
    final open = _db;
    final path =
        open?.path ?? join(await getDatabaseDirectory(), currentFileName);
    _db = null;
    await open?.close();
    if (!AppPlatform.isWeb) {
      for (final suffix in _journalSuffixes) {
        final sidecar = File('$path$suffix');
        if (await sidecar.exists()) await sidecar.delete();
      }
    }
    await databaseFactory.writeDatabaseBytes(path, bytes);
    await instance.database;
  }

  /// Puts the file at [incoming] (already checked, in the database directory)
  /// in place of the live database. The rename is atomic: a crash leaves one
  /// whole database or the other, never a mix.
  static Future<void> swapDatabaseFile(File incoming) async {
    final open = _db;
    _db = null;
    await open?.close();
    final target = join(await getDatabaseDirectory(), currentFileName);
    for (final suffix in _journalSuffixes) {
      final sidecar = File('$target$suffix');
      if (await sidecar.exists()) await sidecar.delete();
    }
    await incoming.rename(target);
    await instance.database;
  }

  /// A category only exists once used.
  static Future<void> ensureCategory(
    DatabaseExecutor db,
    Category category,
  ) async {
    final found = await db.query(
      'categories',
      where: 'name = ? AND category_type = ?',
      whereArgs: [category.name, category.categoryType!.index],
      limit: 1,
    );
    if (found.isEmpty) await db.insert('categories', category.toMap());
  }

  Future<Database> init() async {
    try {
      _logger.info('Initializing database...');

      if (AppPlatform.isWeb) {
        databaseFactory = webDatabaseFactory();
      } else if (AppPlatform.isDesktop) {
        _logger.debug('Initializing sqflite FFI for desktop platform');
        sqfliteFfiInit();
        databaseFactory = databaseFactoryFfi;
      }

      final databasePath = await getDatabaseDirectory();
      String _path = join(databasePath, Spaces.fileOf(Spaces.current));
      _logger.debug('Database path: $_path');

      if (readOnly) {
        final db = await databaseFactory.openDatabase(
          _path,
          // The browser refuses read only (a second connection): the app's
          // own read-only mode still keeps it from writing.
          options: AppPlatform.isWeb
              ? OpenDatabaseOptions()
              : OpenDatabaseOptions(readOnly: true),
        );
        _logger.info('Database opened read-only');
        await onOpened?.call(db);
        return db;
      }
      var db = await databaseFactory.openDatabase(
        _path,
        options: OpenDatabaseOptions(
          version: version,
          onCreate: SqliteMigrationService.onCreate,
          onUpgrade: SqliteMigrationService.onUpgrade,
          onDowngrade: SqliteMigrationService.onUpgrade,
          onOpen: ChangeLog.prune,
        ),
      );
      _logger.info('Database initialized successfully (version: $version)');
      await onOpened?.call(db);
      return db;
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to initialize database');
      rethrow;
    }
  }

  // Category implementation
  @override
  Future<List<Category>> getAllCategories() async {
    final db = (await database)!;
    List<Map> results = await db.query("categories");
    return List.generate(results.length, (i) {
      return Category.fromMap(results[i] as Map<String, dynamic>);
    });
  }

  @override
  Future<Category?> getCategory(
    String? categoryName,
    CategoryType categoryType,
  ) async {
    final db = (await database)!;
    List<Map> results = await db.query(
      "categories",
      where: "name = ? AND category_type = ?",
      whereArgs: [categoryName, categoryType.index],
    );
    return results.isNotEmpty
        ? Category.fromMap(results[0] as Map<String, dynamic>)
        : null;
  }

  @override
  Future<int> addCategory(Category? category) async {
    try {
      _logger.debug('Adding category: ${category?.name}');
      final db = (await database)!;
      Category? foundCategory = await this.getCategory(
        category!.name,
        category.categoryType!,
      );
      if (foundCategory != null) {
        throw ElementAlreadyExists();
      }
      int result = await db.insert("categories", category.toMap());
      await ChangeLog.created(
        db,
        'categories',
        'name = ? AND category_type = ?',
        [category.name, category.categoryType!.index],
      );
      _logger.info('Category added: ${category.name}');
      _notifyDatabaseChanged();
      return result;
    } catch (e, st) {
      if (e is ElementAlreadyExists) {
        _logger.warning('Category already exists: ${category?.name}');
      } else {
        _logger.handle(e, st, 'Failed to add category: ${category?.name}');
      }
      rethrow;
    }
  }

  @override
  Future<void> deleteCategory(
    String? categoryName,
    CategoryType? categoryType,
  ) async {
    try {
      _logger.debug('Deleting category: $categoryName');
      final db = (await database)!;
      var categoryIndex = categoryType!.index;
      final logged = [
        for (final table in ['categories', 'records'])
          await ChangeLog.before(
            db,
            table,
            table == 'categories'
                ? 'name = ? AND category_type = ?'
                : 'category_name = ? AND category_type = ?',
            [categoryName, categoryIndex],
          ),
      ];
      await db.delete(
        "categories",
        where: "name = ? AND category_type = ?",
        whereArgs: [categoryName, categoryIndex],
      );
      await db.delete(
        "records",
        where: "category_name = ? AND category_type = ?",
        whereArgs: [categoryName, categoryIndex],
      );
      await db.delete(
        "recurrent_record_patterns",
        where: "category_name = ? AND category_type = ?",
        whereArgs: [categoryName, categoryIndex],
      );
      for (final snapshot in logged) {
        await snapshot?.commit(db);
      }
      _logger.info('Category deleted: $categoryName');
      _notifyDatabaseChanged();
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to delete category: $categoryName');
      rethrow;
    }
  }

  @override
  Future<int> updateCategory(
    String? existingCategoryName,
    CategoryType? existingCategoryType,
    Category? updatedCategory,
  ) async {
    final db = (await database)!;
    var categoryIndex = existingCategoryType!.index;
    final logged = await ChangeLog.before(
      db,
      'categories',
      'name = ? AND category_type = ?',
      [existingCategoryName, categoryIndex],
    );
    int newIndex = await db.update(
      "categories",
      updatedCategory!.toMap(),
      where: "name = ? AND category_type = ?",
      whereArgs: [existingCategoryName, categoryIndex],
    );
    await db.update(
      "records",
      {"category_name": updatedCategory.name},
      where: "category_name = ? AND category_type = ?",
      whereArgs: [existingCategoryName, categoryIndex],
    );
    await db.update(
      "recurrent_record_patterns",
      {"category_name": updatedCategory.name},
      where: "category_name = ? AND category_type = ?",
      whereArgs: [existingCategoryName, categoryIndex],
    );
    await logged?.commit(db);
    _notifyDatabaseChanged();
    return newIndex;
  }

  @override
  Future<int> addRecord(Record? record) async {
    try {
      _logger.debug(
          'Adding record: ${record?.title} (${record?.value}) with ${record?.tags.length ?? 0} tags');
      final db = (await database)!;
      if (record!.category != null &&
          await getCategory(
                record.category?.name,
                record.category!.categoryType!,
              ) ==
              null) {
        await addCategory(record.category);
      }
      int recordId = await db.insert("records", record.toMap());

      for (String? tag in record.tags) {
        if (tag != null && tag.trim().isNotEmpty) {
          await db.insert("records_tags", {
            'record_id': recordId,
            'tag_name': tag,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }
      }
      await ChangeLog.created(db, 'records', 'id = ?', [recordId]);
      _logger.info('Record added: ID $recordId (${record.tags.length} tags)');
      _notifyDatabaseChanged();
      return recordId;
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to add record: ${record?.title}');
      rethrow;
    }
  }

  int _countTags(Iterable<Record?> records) => records
      .whereType<Record>()
      .fold(
        0,
        (sum, r) => sum + r.tags.where((t) => t.trim().isNotEmpty).length,
      );

  static const _insertColumns =
      'title, value, datetime, timezone, category_name, category_type, '
      'description, recurrence_id, wallet_id, transfer_wallet_id, dinzo_id, '
      'dinzo_snapshot, estimate_link, refund_link, budget_group';

  /// One "?" per column of [_insertColumns].
  static final _insertPlaceholders = List.filled(
    _insertColumns.split(',').length,
    '?',
  ).join(', ');

  List<Object?> _insertValues(Record record) => [
    record.title,
    record.value,
    record.utcDateTime.millisecondsSinceEpoch,
    record.timeZoneName,
    record.category?.name,
    record.category?.categoryType?.index,
    record.description,
    record.recurrencePatternId,
    record.walletId,
    record.transferWalletId,
    record.dinzoId,
    record.dinzoSnapshot,
    record.estimateLink,
    record.refundLink,
    record.budgetGroup,
  ];

  Future<int> _maxRecordId(Database db) async =>
      Sqflite.firstIntValue(
        await db.rawQuery('SELECT COALESCE(MAX(id), 0) FROM records'),
      ) ??
      0;

  /// Attaches each record's tags to the row inserted for it. Rows are
  /// searched only among those inserted after [insertedAfter], told apart by dinzo_id, and each row is used once, so
  /// identical records (three equal tolls on the same day) each get their
  /// own tags instead of all landing on the first one.
  Future<void> _attachTags(
    Database db,
    List<Record?> records,
    int insertedAfter,
  ) async {
    final used = <int>{};
    final tagBatch = db.batch();
    for (final record in records) {
      if (record == null || record.tags.isEmpty) continue;
      final rows = await db.rawQuery(
        """
        SELECT id FROM records
        WHERE id > ?
          AND datetime = ?
          AND value IS ?
          AND title IS ?
          AND category_name IS ?
          AND category_type IS ?
          AND wallet_id IS ?
          AND transfer_wallet_id IS ?
          AND dinzo_id IS ?
          AND COALESCE(description, '') = COALESCE(?, '')
        ORDER BY id
      """,
        [
          insertedAfter,
          record.utcDateTime.millisecondsSinceEpoch,
          record.value,
          record.title,
          record.category?.name,
          record.category?.categoryType?.index,
          record.walletId,
          record.transferWalletId,
          record.dinzoId,
          record.description,
        ],
      );
      final id = rows
          .map((r) => r['id'] as int)
          .where((id) => !used.contains(id))
          .firstOrNull;
      if (id == null) continue; // skipped as a duplicate of an older row
      used.add(id);
      for (final tag in record.tags) {
        if (tag.trim().isEmpty) continue;
        tagBatch.insert("records_tags", {
          'record_id': id,
          'tag_name': tag,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    }
    await tagBatch.commit(noResult: true);
  }

  @override
  Future<void> addRecordsInBatch(List<Record?> records) async {
    try {
      _logger.debug('Adding ${records.length} records in batch...');
      final db = (await database)!;
      final insertedAfter = await _maxRecordId(db);
      final batch = db.batch();

      for (var record in records) {
        if (record == null) continue;
        record.id = null;
        // Skip a record already stored before this batch (restoring the same
        // backup twice). Records from Dinzo are matched by their dinzo_id
        // only; the others by their fields. Rows of this same batch never
        // count, so identical records inside a backup are all kept (three
        // equal tolls on one day).
        batch.rawInsert(
          """
      INSERT INTO records ($_insertColumns)
      SELECT $_insertPlaceholders
      WHERE NOT EXISTS (
        SELECT 1 FROM records
        WHERE id <= ?
          AND (
            (? IS NOT NULL AND dinzo_id = ?)
            OR (? IS NULL
                AND datetime = ?
                AND value = ?
                AND title IS ?
                AND category_name IS ?
                AND category_type IS ?
                AND wallet_id IS ?
                AND COALESCE(description, '') = COALESCE(?, ''))
          )
      )
    """,
          [
            ..._insertValues(record),
            insertedAfter,
            record.dinzoId,
            record.dinzoId,
            record.dinzoId,
            record.utcDateTime.millisecondsSinceEpoch,
            record.value,
            record.title,
            record.category?.name,
            record.category?.categoryType?.index,
            record.walletId,
            record.description,
          ],
        );
      }

      await batch.commit(noResult: true);
      await ChangeLog.createdMany(db, 'records', records.length);
      _logger.info('Batch insert committed: ${records.length} records');
      await _attachTags(db, records, insertedAfter);
      _logger.info(
          'Batch complete with ${_countTags(records)} tag associations');
      _notifyDatabaseChanged();
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to add records in batch');
      rethrow;
    }
  }

  @override
  Future<void> addRecordsInBatchNoDuplicateCheck(List<Record?> records) async {
    try {
      _logger.debug(
        'Adding ${records.length} records in batch (no duplicate check)...',
      );
      final db = (await database)!;
      final insertedAfter = await _maxRecordId(db);
      final batch = db.batch();
      for (var record in records) {
        if (record == null) continue;
        record.id = null;
        // A Dinzo transaction already here stays one record (the schema
        // refuses a second): it is left out, never failing the batch.
        batch.rawInsert(
          'INSERT${record.dinzoId == null ? '' : ' OR IGNORE'} '
          'INTO records ($_insertColumns) '
          'VALUES ($_insertPlaceholders)',
          _insertValues(record),
        );
      }
      await batch.commit(noResult: true);
      await ChangeLog.createdMany(db, 'records', records.length);
      _logger.info(
        'Batch insert committed (no dup check): ${records.length} records',
      );
      await _attachTags(db, records, insertedAfter);
      _logger.info(
          'Batch complete with ${_countTags(records)} tag associations');
      _notifyDatabaseChanged();
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to add records in batch (no dup check)');
      rethrow;
    }
  }

  @override
  Future<Record?> getMatchingRecord(Record? record) async {
    final db = await database;
    var sameDateTime = record!.utcDateTime.millisecondsSinceEpoch;
    var sameValue = record.value;
    var sameTitle = record.title;
    var sameCategoryName = record.category?.name;
    var sameCategoryType = record.category?.categoryType?.index;
    var maps;
    if (sameTitle != null) {
      maps = await db!.rawQuery(
        """
            SELECT m.*, c.name, c.color, c.category_type, c.icon, c.icon_emoji
            FROM records as m LEFT JOIN categories as c ON m.category_name = c.name
            WHERE m.datetime = ? AND m.value = ? AND m.title = ? AND c.name = ? AND c.category_type = ?
        """,
        [
          sameDateTime,
          sameValue,
          sameTitle,
          sameCategoryName,
          sameCategoryType,
        ],
      );
    } else {
      maps = await db!.rawQuery(
        """
            SELECT m.*, c.name, c.color, c.category_type, c.icon, c.icon_emoji
            FROM records as m LEFT JOIN categories as c ON m.category_name = c.name
            WHERE m.datetime = ? AND m.value = ? AND m.title IS NULL AND c.name = ? AND c.category_type = ?
        """,
        [sameDateTime, sameValue, sameCategoryName, sameCategoryType],
      );
    }
    var matching = List.generate(maps.length, (i) {
      Map<String, dynamic> currentRowMap = Map<String, dynamic>.from(maps[i]);
      currentRowMap["category"] = Category.fromNullableMap(currentRowMap);
      return Record.fromMap(currentRowMap);
    });
    return (matching.isEmpty) ? null : matching.first;
  }

  @override
  Future<List<Record>> getAllRecords() async {
    final db = (await database)!;
    var maps = await db.rawQuery("""
            SELECT
                m.*,
                c.name,
                c.color,
                c.category_type,
                c.icon,
                c.icon_emoji,
                GROUP_CONCAT(rt.tag_name) AS tags
            FROM records AS m
            LEFT JOIN categories AS c
                ON m.category_name = c.name AND m.category_type = c.category_type
            LEFT JOIN records_tags AS rt
                ON m.id = rt.record_id
            GROUP BY m.id
        """);
    return List.generate(maps.length, (i) {
      Map<String, dynamic> currentRowMap = Map<String, dynamic>.from(maps[i]);
      currentRowMap["category"] = Category.fromNullableMap(currentRowMap);
      return Record.fromMap(currentRowMap);
    });
  }

  @override
  Future<int> getCountRecords() async {
    final db = (await database)!;
    final result = await db.rawQuery("SELECT COUNT(*) AS cnt FROM records");
    return result.first["cnt"] as int;
  }

  Future<List<String>> suggestedRecordTitles(
    String search,
    String categoryName,
  ) async {
    final db = (await database)!;
    var maps = await db.rawQuery(
      """
            SELECT DISTINCT m.title 
            FROM records as m WHERE m.title LIKE ? AND m.category_name = ? 
        """,
      ["%$search%", categoryName],
    );
    return List.generate(maps.length, (i) {
      Map<String, dynamic> currentRowMap = Map<String, String>.from(maps[i]);
      return currentRowMap["title"];
    });
  }

  @override
  Future<List<String>> getTagsForRecord(int recordId) async {
    final db = (await database)!;
    final List<Map<String, dynamic>> maps = await db.query(
      'records_tags',
      columns: ['tag_name'],
      where: 'record_id = ?',
      whereArgs: [recordId],
    );
    return List.generate(maps.length, (i) => maps[i]['tag_name'] as String);
  }

  @override
  Future<Set<String>> getAllTags() async {
    final db = (await database)!;
    final List<Map<String, dynamic>> maps = await db.query(
      'records_tags',
      columns: ['tag_name'],
      distinct: true,
    );
    // Plus the tags created before any record uses them.
    final standalone = await db.query('fork_tags', columns: ['name']);
    return {
      ...maps.map((m) => m['tag_name'] as String),
      ...standalone.map((m) => m['name'] as String),
    };
  }

  /// Makes [tags] exist even with no record using them (bank tags of
  /// the connected accounts, see the Dinzo sync).
  Future<void> addStandaloneTags(Iterable<String> tags) async {
    final db = (await database)!;
    final batch = db.batch();
    for (final tag in tags) {
      if (tag.trim().isEmpty) continue;
      batch.rawInsert(
          'INSERT OR IGNORE INTO fork_tags (name) VALUES (?)', [tag.trim()]);
    }
    await batch.commit(noResult: true);
  }

  @override
  Future<List<RecordTagAssociation>> getAllRecordTagAssociations() async {
    final db = (await database)!;
    final List<RecordTagAssociation> associations = [];

    final cursor = await db.rawQueryCursor('SELECT * FROM records_tags', null);
    while (await cursor.moveNext()) {
      final row = cursor.current;
      if (row['record_id'] != null && row['tag_name'] != null) {
        associations.add(RecordTagAssociation.fromMap(row));
      }
    }
    cursor.close();

    return associations;
  }

  @override
  Future<Set<String>> getMostUsedTagsForCategory(
    String categoryName,
    CategoryType categoryType,
  ) async {
    final db = (await database)!;
    final List<Map<String, dynamic>> maps = await db.rawQuery(
      """
      SELECT rt.tag_name, COUNT(rt.tag_name) as tag_count
      FROM records_tags AS rt
      INNER JOIN records AS r
        ON rt.record_id = r.id
      WHERE r.category_name = ? AND r.category_type = ?
      GROUP BY rt.tag_name
      ORDER BY tag_count DESC
      LIMIT 5
    """,
      [categoryName, categoryType.index],
    );
    return List.generate(
      maps.length,
      (i) => maps[i]['tag_name'] as String,
    ).toSet();
  }

  @override
  Future<List<Record>> getAllRecordsInInterval(
    DateTime? localDateTimeFrom,
    DateTime? localDateTimeTo,
  ) async {
    final db = (await database)!;

    final fromUtc = localDateTimeFrom!
        .subtract(const Duration(days: 1))
        .toUtc();
    final toUtc = localDateTimeTo!.add(const Duration(days: 1)).toUtc();

    final fromUnix = fromUtc.millisecondsSinceEpoch;
    final toUnix = toUtc.millisecondsSinceEpoch;

    var maps = await db.rawQuery(
      """
            SELECT
                m.*,
                c.name,
                c.color,
                c.category_type,
                c.icon,
                c.icon_emoji,
                c.is_archived,
                GROUP_CONCAT(rt.tag_name) AS tags
            FROM records AS m
            LEFT JOIN categories AS c
                ON m.category_name = c.name AND m.category_type = c.category_type
            LEFT JOIN records_tags AS rt
                ON m.id = rt.record_id
            WHERE m.datetime >= ? AND m.datetime <= ?
            GROUP BY m.id
        """,
      [fromUnix, toUnix],
    );

    final records = List.generate(maps.length, (i) {
      Map<String, dynamic> currentRowMap = Map<String, dynamic>.from(maps[i]);
      currentRowMap["category"] = Category.fromNullableMap(currentRowMap);
      return Record.fromMap(currentRowMap);
    });

    final filteredRecords = records.where((record) {
      // Get the record's local date based on its stored timeZoneName.
      final recordLocation = getLocation(record.timeZoneName!);
      final recordLocalTime = tz.TZDateTime.from(
        record.utcDateTime,
        recordLocation,
      );
      final recordDate = DateTime(
        recordLocalTime.year,
        recordLocalTime.month,
        recordLocalTime.day,
        recordLocalTime.hour,
        recordLocalTime.minute,
      );
      return !recordDate.isBefore(localDateTimeFrom) &&
          !recordDate.isAfter(localDateTimeTo);
    }).toList();

    return filteredRecords;
  }

  @override
  Future<List<Map<String, dynamic>>> getAggregatedRecordsByTagInInterval(
    DateTime? from,
    DateTime? to,
  ) async {
    final db = (await database)!;

    final fromUtc = from!.subtract(const Duration(days: 1)).toUtc();
    final toUtc = to!.add(const Duration(days: 1)).toUtc();

    final fromUnix = fromUtc.millisecondsSinceEpoch;
    final toUnix = toUtc.millisecondsSinceEpoch;

    final List<Map<String, dynamic>> maps = await db.rawQuery(
      """
      SELECT
        rt.tag_name AS key,
        SUM(r.value) AS value
      FROM records_tags AS rt
      INNER JOIN records AS r
        ON rt.record_id = r.id
      WHERE r.datetime >= ? AND r.datetime <= ?
      GROUP BY rt.tag_name
      ORDER BY value DESC
    """,
      [fromUnix, toUnix],
    );
    return maps;
  }

  Future<void> deleteDatabase() async {
    final db = (await database)!;
    _logger.info('Deleting all database data');

    await db.execute("DELETE FROM records");
    await db.execute("DELETE FROM records_tags");
    await db.execute("DELETE FROM recurrent_record_patterns");
    await db.execute("DELETE FROM categories");
    await db.execute("DELETE FROM wallets");

    for (final table in [
      'records',
      'records_tags',
      'recurrent_record_patterns',
      'categories',
      'wallets',
    ]) {
      await db.execute("UPDATE SQLITE_SEQUENCE SET SEQ=0 WHERE NAME='$table'");
    }

    await db.rawInsert(
      "INSERT INTO wallets (name, is_default, is_predefined, sort_order) VALUES (?, 1, 1, 0)",
      [SqliteMigrationService.defaultWalletName],
    );

    _db = null;
    _logger.info('Database reset completed: default wallet recreated');
  }

  // Wallet implementation

  static String _walletBalanceQuery({bool hasAsOfDate = false}) {
    // When hasAsOfDate is true, the caller binds the as-of cutoff (as UTC
    // millis) twice, in textual order: once for the transfer subquery, once
    // for the main join.
    final asOfTransferFilter = hasAsOfDate ? "AND t.datetime <= ?" : "";
    final asOfRecordFilter = hasAsOfDate ? "AND r.datetime <= ?" : "";
    return """
    SELECT w.*,
           COALESCE(SUM(r.value), 0) +
           COALESCE((SELECT SUM(ABS(t.value)) FROM records t WHERE t.transfer_wallet_id = w.id $asOfTransferFilter), 0) +
           w.initial_amount AS balance
    FROM wallets w
    LEFT JOIN records r ON r.wallet_id = w.id $asOfRecordFilter
    GROUP BY w.id
    ORDER BY w.sort_order
  """;
  }

  @override
  Future<List<Wallet>> getAllWallets() async {
    final db = (await database)!;
    final maps = await db.rawQuery(_walletBalanceQuery());
    return maps
        .map((m) => Wallet.fromMap(Map<String, dynamic>.from(m)))
        .toList();
  }

  @override
  Future<List<Wallet>> getWalletsBalanceAsOf(DateTime asOfDate) async {
    // Accepted limitation (approach 1 of #391): initial_amount is applied
    // uniformly to every snapshot, matching the semantics the live balance
    // already has today. No schema change.
    final db = (await database)!;
    final asOfUnix = asOfDate.toUtc().millisecondsSinceEpoch;
    final maps = await db.rawQuery(
      _walletBalanceQuery(hasAsOfDate: true),
      [asOfUnix, asOfUnix],
    );
    return maps
        .map((m) => Wallet.fromMap(Map<String, dynamic>.from(m)))
        .toList();
  }

  @override
  Future<Wallet?> getWalletById(int id) async {
    final db = (await database)!;
    final maps = await db.rawQuery(
      """
      SELECT w.*,
             COALESCE(SUM(r.value), 0) +
             COALESCE((SELECT SUM(ABS(t.value)) FROM records t WHERE t.transfer_wallet_id = w.id), 0) +
             w.initial_amount AS balance
      FROM wallets w
      LEFT JOIN records r ON r.wallet_id = w.id
      WHERE w.id = ?
      GROUP BY w.id
    """,
      [id],
    );
    if (maps.isEmpty) return null;
    return Wallet.fromMap(Map<String, dynamic>.from(maps.first));
  }

  @override
  Future<Wallet?> getWalletByName(String name) async {
    final db = (await database)!;
    final maps = await db.rawQuery(
      """
      SELECT w.*,
             COALESCE(SUM(r.value), 0) +
             COALESCE((SELECT SUM(ABS(t.value)) FROM records t WHERE t.transfer_wallet_id = w.id), 0) +
             w.initial_amount AS balance
      FROM wallets w
      LEFT JOIN records r ON r.wallet_id = w.id
      WHERE w.name = ?
      GROUP BY w.id
      ORDER BY w.id
    """,
      [name],
    );
    if (maps.isEmpty) return null;
    return Wallet.fromMap(Map<String, dynamic>.from(maps.first));
  }

  @override
  Future<int> addWallet(Wallet wallet) async {
    _logger.debug('Adding wallet: ${wallet.name}');
    final db = (await database)!;
    final map = wallet.toMap()..remove('id');
    final id = await db.insert('wallets', map);
    await ChangeLog.created(db, 'wallets', 'id = ?', [id]);
    _logger.info('Wallet added: ID $id (${wallet.name})');
    _notifyDatabaseChanged();
    return id;
  }

  @override
  Future<void> updateWallet(int id, Wallet wallet) async {
    _logger.debug('Updating wallet ID $id: ${wallet.name}');
    final db = (await database)!;
    final map = wallet.toMap()..remove('id');
    final logged = await ChangeLog.before(db, 'wallets', 'id = ?', [id]);
    await db.update('wallets', map, where: 'id = ?', whereArgs: [id]);
    await logged?.commit(db);
    _logger.info('Wallet updated: ID $id (${wallet.name})');
    _notifyDatabaseChanged();
  }

  @override
  Future<void> deleteWalletAndRecords(int id) async {
    _logger.debug('Deleting wallet ID $id and its records');
    final db = (await database)!;
    final logged = [
      await ChangeLog.before(db, 'wallets', 'id = ?', [id]),
      await ChangeLog.before(
        db,
        'records',
        'wallet_id = ? OR transfer_wallet_id = ?',
        [id, id],
      ),
    ];
    final wasSystemDefault =
        Sqflite.firstIntValue(
          await db.rawQuery('SELECT is_default FROM wallets WHERE id = ?', [
            id,
          ]),
        ) ==
        1;
    final wasPredefined =
        Sqflite.firstIntValue(
          await db.rawQuery('SELECT is_predefined FROM wallets WHERE id = ?', [
            id,
          ]),
        ) ==
        1;

    // Records generated by the patterns being deleted go too, whatever
    // their wallet.
    final patternRows = await db.query(
      'recurrent_record_patterns',
      columns: ['id'],
      where: 'wallet_id = ?',
      whereArgs: [id],
    );
    final recurrenceIds = patternRows.map((r) => r['id'] as String).toList();

    for (final table in ['records', 'recurrent_record_patterns']) {
      await db.delete(table, where: 'wallet_id = ?', whereArgs: [id]);
      await db.delete(table, where: 'transfer_wallet_id = ?', whereArgs: [id]);
    }
    await db.delete('wallets', where: 'id = ?', whereArgs: [id]);

    // Delete any remaining records generated from the deleted patterns
    // whose wallet_id may not match (e.g. NULL wallet).
    if (recurrenceIds.isNotEmpty) {
      final placeholders = recurrenceIds.map((_) => '?').join(',');
      await db.delete(
        'records',
        where: 'recurrence_id IN ($placeholders)',
        whereArgs: recurrenceIds,
      );
    }

    if (wasSystemDefault) await _ensureDefaultWallet(db);
    if (wasPredefined) await _ensurePredefinedWallet(db);
    for (final snapshot in logged) {
      await snapshot?.commit(db);
    }
    _logger.info('Wallet ID $id deleted');
    _notifyDatabaseChanged();
  }

  @override
  Future<void> moveRecordsToWallet(int fromId, int toId) async {
    _logger.debug('Moving records from wallet ID $fromId to wallet ID $toId');
    final db = (await database)!;
    final logged = await ChangeLog.before(
      db,
      'records',
      'wallet_id = ? OR transfer_wallet_id = ?',
      [fromId, fromId],
    );
    for (final table in ['records', 'recurrent_record_patterns']) {
      await _migrateWalletRefsInTable(db, table, fromId, toId);
    }
    await logged?.commit(db);
    _logger.info('Records moved from wallet ID $fromId to wallet ID $toId');
    _notifyDatabaseChanged();
  }

  /// Migrates all wallet references from [fromId] to [toId] in [table].
  ///
  /// Transfers that would become self-referential (source == destination) are
  /// deleted on both sides. All other wallet_id and transfer_wallet_id
  /// references are updated to point to [toId].
  Future<void> _migrateWalletRefsInTable(
    dynamic db,
    String table,
    int fromId,
    int toId,
  ) async {
    // Transfers between the two wallets would become self-transfers — delete both sides.
    await db.delete(
      table,
      where: 'wallet_id = ? AND transfer_wallet_id = ?',
      whereArgs: [fromId, toId],
    );
    await db.delete(
      table,
      where: 'wallet_id = ? AND transfer_wallet_id = ?',
      whereArgs: [toId, fromId],
    );
    await db.rawUpdate('UPDATE $table SET wallet_id = ? WHERE wallet_id = ?', [
      toId,
      fromId,
    ]);
    await db.rawUpdate(
      'UPDATE $table SET transfer_wallet_id = ? WHERE transfer_wallet_id = ?',
      [toId, fromId],
    );
  }

  @override
  Future<void> archiveWallet(int id, bool isArchived) async {
    _logger.debug('${isArchived ? 'Archiving' : 'Unarchiving'} wallet ID $id');
    final db = (await database)!;
    final wasSystemDefault =
        Sqflite.firstIntValue(
          await db.rawQuery('SELECT is_default FROM wallets WHERE id = ?', [
            id,
          ]),
        ) ==
        1;
    final wasPredefined =
        Sqflite.firstIntValue(
          await db.rawQuery('SELECT is_predefined FROM wallets WHERE id = ?', [
            id,
          ]),
        ) ==
        1;
    final logged = await ChangeLog.before(db, 'wallets', 'id = ?', [id]);
    await db.update(
      'wallets',
      {'is_archived': isArchived ? 1 : 0},
      where: 'id = ?',
      whereArgs: [id],
    );
    if (isArchived && wasSystemDefault) await _ensureDefaultWallet(db);
    if (isArchived && wasPredefined) await _ensurePredefinedWallet(db);
    await logged?.commit(db);
    _logger.info('Wallet ID $id ${isArchived ? 'archived' : 'unarchived'}');
    _notifyDatabaseChanged();
  }

  /// Promotes the first active wallet to default.
  /// The original Default Wallet cannot be deleted, so there is always at least
  /// one active wallet available.
  Future<void> _ensureDefaultWallet(dynamic db) async {
    final rows = await db.rawQuery(
      'SELECT id FROM wallets WHERE is_archived = 0 AND person IS NULL '
      'ORDER BY sort_order LIMIT 1',
    );
    if (rows.isNotEmpty) {
      final nextId = rows.first['id'] as int;
      await db.rawUpdate(
        'UPDATE wallets SET is_default = 0 WHERE person IS NULL',
      );
      await db.rawUpdate('UPDATE wallets SET is_default = 1 WHERE id = ?', [
        nextId,
      ]);
    }
  }

  Future<void> _ensurePredefinedWallet(dynamic db) async {
    // If no predefined wallet, set the first non-archived wallet as predefined
    final existingPredefined = await db.rawQuery(
      'SELECT id FROM wallets WHERE is_predefined = 1',
    );
    if (existingPredefined.isEmpty) {
      final rows = await db.rawQuery(
        'SELECT id FROM wallets WHERE is_archived = 0 ORDER BY sort_order LIMIT 1',
      );
      if (rows.isNotEmpty) {
        final nextId = rows.first['id'] as int;
        await db.rawUpdate(
          'UPDATE wallets SET is_predefined = 1 WHERE id = ?',
          [nextId],
        );
      }
    }
  }

  @override
  Future<void> setDefaultWallet(int id) async {
    final db = (await database)!;
    // Each person keeps her own default wallet.
    await db.rawUpdate(
      'UPDATE wallets SET is_default = 0 '
      'WHERE person IS (SELECT person FROM wallets WHERE id = ?)',
      [id],
    );
    await db.rawUpdate('UPDATE wallets SET is_default = 1 WHERE id = ?', [id]);
    _logger.info('Default wallet set: ID $id');
  }

  @override
  Future<void> setPredefinedWallet(int id) async {
    final db = (await database)!;
    await db.rawUpdate('UPDATE wallets SET is_predefined = 0');
    await db.rawUpdate('UPDATE wallets SET is_predefined = 1 WHERE id = ?', [
      id,
    ]);
    _logger.info('Predefined wallet set: ID $id');
  }

  @override
  Future<Wallet?> getPredefinedWallet() async {
    final db = (await database)!;
    final maps = await db.rawQuery("""
      SELECT w.*,
             COALESCE(SUM(r.value), 0) +
             COALESCE((SELECT SUM(ABS(t.value)) FROM records t WHERE t.transfer_wallet_id = w.id), 0) +
             w.initial_amount AS balance
      FROM wallets w
      LEFT JOIN records r ON r.wallet_id = w.id
      WHERE w.is_predefined = 1
      GROUP BY w.id
      LIMIT 1
    """);
    if (maps.isEmpty) return null;
    return Wallet.fromMap(Map<String, dynamic>.from(maps.first));
  }

  @override
  Future<void> resetWalletOrderIndexes(List<Wallet> ordered) async {
    final db = (await database)!;
    _logger.debug('Resetting order for ${ordered.length} wallets');
    final batch = db.batch();
    for (int i = 0; i < ordered.length; i++) {
      batch.update(
        'wallets',
        {'sort_order': i},
        where: 'id = ?',
        whereArgs: [ordered[i].id],
      );
    }
    await batch.commit(noResult: true);
    _notifyDatabaseChanged();
  }

  @override
  Future<Wallet?> getDefaultWallet({String? person}) async {
    final db = (await database)!;
    // The main person's wallets have no person.
    final owner = person == null || person == People.mainPerson ? null : person;
    final maps = await db.rawQuery(
      """
      SELECT w.*,
             COALESCE(SUM(r.value), 0) +
             COALESCE((SELECT SUM(ABS(t.value)) FROM records t WHERE t.transfer_wallet_id = w.id), 0) +
             w.initial_amount AS balance
      FROM wallets w
      LEFT JOIN records r ON r.wallet_id = w.id
      WHERE w.is_default = 1 AND w.person IS ?
      GROUP BY w.id
      LIMIT 1
    """,
      [owner],
    );
    if (maps.isEmpty) return null;
    return Wallet.fromMap(Map<String, dynamic>.from(maps.first));
  }

  @override
  Future<List<Category>> getCategoriesByType(CategoryType categoryType) async {
    final db = (await database)!;
    List<Map> results = await db.query(
      "categories",
      where: "category_type = ?",
      whereArgs: [categoryType.index],
    );
    return List.generate(results.length, (i) {
      return Category.fromMap(results[i] as Map<String, dynamic>);
    });
  }

  Future<Record?> getRecordById(int id) async {
    final db = (await database)!;
    var maps = await db.rawQuery(
      """
            SELECT
                m.*,
                c.name,
                c.color,
                c.category_type,
                c.icon,
                c.icon_emoji,
                c.is_archived,
                GROUP_CONCAT(rt.tag_name) AS tags
            FROM records AS m
            LEFT JOIN categories AS c
                ON m.category_name = c.name AND m.category_type = c.category_type
            LEFT JOIN records_tags AS rt
                ON m.id = rt.record_id
            WHERE m.id = ?
            GROUP BY m.id
        """,
      [id],
    );

    var results = List.generate(maps.length, (i) {
      Map<String, dynamic> currentRowMap = Map<String, dynamic>.from(maps[i]);
      currentRowMap["category"] = Category.fromNullableMap(currentRowMap);
      return Record.fromMap(currentRowMap);
    });

    return results.isNotEmpty ? results[0] : null;
  }

  @override
  Future<int> updateRecordById(int? movementId, Record? newMovement) async {
    final db = (await database)!;
    var recordMap = newMovement!.toMap();
    if (recordMap['id'] == null) {
      recordMap['id'] = movementId;
    }
    final logged = await ChangeLog.before(db, 'records', 'id = ?', [movementId]);
    int updatedRows = await db.update(
      "records",
      recordMap,
      where: "id = ?",
      whereArgs: [movementId],
    );

    await db.delete(
      "records_tags",
      where: "record_id = ?",
      whereArgs: [movementId],
    );

    for (String tag in newMovement.tags) {
      if (movementId != null && tag.trim().isNotEmpty) {
        await db.insert("records_tags", {
          'record_id': movementId,
          'tag_name': tag,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    }
    await logged?.commit(db);
    _logger.info(
        'Record updated: ID $movementId (${newMovement.tags.length} tags)');
    _notifyDatabaseChanged();
    return updatedRows;
  }

  /// Deleting a purchase also deletes the part paid with a caixinha
  /// (`livre:split:<dinzo_id>`, see Record.splitPrefix), so nothing is left
  /// behind moving money for a record that no longer exists.
  Future<void> _deleteSplitPartsOf(Database db, List<Object?> ids) async {
    if (ids.isEmpty) return;
    final placeholders = List.filled(ids.length, '?').join(',');
    for (final prefix in [Record.splitPrefix]) {
      await db.rawDelete(
        "DELETE FROM records WHERE dinzo_id IN ("
        "SELECT '$prefix' || dinzo_id FROM records "
        "WHERE id IN ($placeholders) AND dinzo_id IS NOT NULL)",
        ids,
      );
    }
  }

  /// Deleting a refund takes it off its expense, and deleting an
  /// expense lets its refunds go ([RefundLink]).
  Future<void> _releaseRefundPartnersOf(Database db, List<Object?> ids) async {
    if (ids.isEmpty) return;
    final placeholders = List.filled(ids.length, '?').join(',');
    final rows = await db.rawQuery(
      'SELECT id FROM records WHERE id IN ($placeholders) '
      'AND refund_link IS NOT NULL',
      ids,
    );
    for (final row in rows) {
      final record = await getRecordById(row['id'] as int);
      if (record != null) await RefundLink.forget(record);
    }
  }

  @override
  Future<void> deleteRecordById(int? id) async {
    final db = (await database)!;
    final logged = await ChangeLog.before(db, 'records', 'id = ?', [id]);
    await _releaseRefundPartnersOf(db, [id]);
    await _deleteSplitPartsOf(db, [id]);
    await db.delete("records", where: "id = ?", whereArgs: [id]);
    await logged?.commit(db);
    // There is a db trigger, deleting a record automatically delete the associated tags
    _notifyDatabaseChanged();
  }

  @override
  Future<void> deleteRecordsInBatch(List<int> ids) async {
    if (ids.isEmpty) return;
    _logger.debug('Batch deleting ${ids.length} records');
    final db = (await database)!;
    final placeholders = List.filled(ids.length, '?').join(',');
    final logged = await ChangeLog.before(
      db,
      'records',
      'id IN ($placeholders)',
      ids,
    );
    await _releaseRefundPartnersOf(db, ids);
    await _deleteSplitPartsOf(db, ids);
    await db.delete("records", where: "id IN ($placeholders)", whereArgs: ids);
    await logged?.commit(db);
    _logger.info('Batch deleted ${ids.length} records');
    // There is a db trigger, deleting a record automatically delete the associated tags
    _notifyDatabaseChanged();
  }

  @override
  Future<void> updateRecordWalletInBatch(List<int> ids, int? walletId) async {
    if (ids.isEmpty) return;
    _logger.debug('Batch moving ${ids.length} records to wallet ID $walletId');
    final db = (await database)!;
    final placeholders = List.filled(ids.length, '?').join(',');
    final logged = await ChangeLog.before(
      db,
      'records',
      'id IN ($placeholders)',
      ids,
    );
    await db.update(
      "records",
      {"wallet_id": walletId},
      where: "id IN ($placeholders)",
      whereArgs: ids,
    );
    await logged?.commit(db);
    _logger.info('Batch moved ${ids.length} records to wallet ID $walletId');
    _notifyDatabaseChanged();
  }

  @override
  Future<void> duplicateRecordsInBatch(List<int> ids) async {
    if (ids.isEmpty) return;
    _logger.debug('Batch duplicating ${ids.length} records');
    final now = DateTime.now().toUtc();

    for (final id in ids) {
      final record = await getRecordById(id);
      if (record == null) continue;

      final duplicate = Record(
        record.value,
        record.title,
        record.category,
        now,
        description: record.description,
        tags: Set.from(record.tags),
        walletId: record.walletId,
        transferWalletId: record.transferWalletId,
        recurrencePatternId: record.recurrencePatternId,
        timeZoneName: record.timeZoneName,
      );
      await addRecord(duplicate);
    }
    _logger.info('Batch duplicated ${ids.length} records');
    _notifyDatabaseChanged();
  }

  @override
  Future<void> deleteFutureRecordsByPatternId(
    String recurrentPatternId,
    DateTime startingDate,
  ) async {
    final db = (await database)!;
    int millisecondsSinceEpoch = startingDate.millisecondsSinceEpoch;
    final logged = await ChangeLog.before(
      db,
      'records',
      'recurrence_id = ? AND datetime >= ?',
      [recurrentPatternId, millisecondsSinceEpoch],
    );
    await db.delete(
      "records",
      where: "recurrence_id = ? AND datetime >= ?",
      whereArgs: [recurrentPatternId, millisecondsSinceEpoch],
    );
    await logged?.commit(db);
    // There is a db trigger, deleting a record automatically delete the associated tags
    _logger.info('Future records deleted for pattern $recurrentPatternId');
    _notifyDatabaseChanged();
  }

  @override
  Future<List<RecurrentRecordPattern>> getRecurrentRecordPatterns() async {
    final db = (await database)!;
    var maps = await db.rawQuery("""
            SELECT m.*, c.name, c.color, c.category_type, c.icon, c.icon_emoji, c.is_archived, m.tags
            FROM recurrent_record_patterns as m LEFT JOIN categories as c ON m.category_name = c.name AND m.category_type = c.category_type
        """);

    var results = List.generate(maps.length, (i) {
      Map<String, dynamic> currentRowMap = Map<String, dynamic>.from(maps[i]);
      currentRowMap["category"] = Category.fromNullableMap(currentRowMap);
      return RecurrentRecordPattern.fromMap(currentRowMap);
    });

    return results;
  }

  @override
  Future<RecurrentRecordPattern?> getRecurrentRecordPattern(
    String? recurrentPatternId,
  ) async {
    final db = (await database)!;
    var maps = await db.rawQuery(
      """
            SELECT m.*, c.name, c.color, c.category_type, c.icon, c.icon_emoji, m.tags
            FROM recurrent_record_patterns as m LEFT JOIN categories as c ON m.category_name = c.name AND m.category_type = c.category_type
            WHERE m.id = ?
        """,
      [recurrentPatternId],
    );

    var results = List.generate(maps.length, (i) {
      Map<String, dynamic> currentRowMap = Map<String, dynamic>.from(maps[i]);
      currentRowMap["category"] = Category.fromNullableMap(currentRowMap);
      return RecurrentRecordPattern.fromMap(currentRowMap);
    });

    return results.isNotEmpty ? results[0] : null;
  }

  @override
  Future<int> addRecurrentRecordPattern(
    RecurrentRecordPattern recordPattern,
  ) async {
    final db = (await database)!;
    recordPattern.id ??= Uuid().v4();
    _notifyDatabaseChanged();
    final id = await db.insert("recurrent_record_patterns", recordPattern.toMap());
    await ChangeLog.created(db, 'recurrent_record_patterns', 'id = ?', [
      recordPattern.id,
    ]);
    _logger.info(
        'Recurrent pattern added: ID ${recordPattern.id} (${recordPattern.title})');
    return id;
  }

  @override
  Future<List<String>> getEstimateLinks() async {
    final db = (await database)!;
    final rows = await db.rawQuery(
        "SELECT estimate_link FROM records WHERE estimate_link IS NOT NULL");
    return [for (final r in rows) r['estimate_link'] as String];
  }

  @override
  Future<void> deleteRecurrentRecordPatternById(
    String? recurrentPatternId,
  ) async {
    final db = (await database)!;
    final logged = await ChangeLog.before(
      db,
      'recurrent_record_patterns',
      'id = ?',
      [recurrentPatternId],
    );
    await db.delete(
      "recurrent_record_patterns",
      where: "id = ?",
      whereArgs: [recurrentPatternId],
    );
    await logged?.commit(db);
    _logger.info('Recurrent pattern deleted: ID $recurrentPatternId');
    _notifyDatabaseChanged();
  }

  @override
  Future<int> updateRecordPatternById(
    String? recurrentPatternId,
    RecurrentRecordPattern pattern,
  ) async {
    final db = (await database)!;
    var patternMap = pattern.toMap();
    final logged = await ChangeLog.before(
      db,
      'recurrent_record_patterns',
      'id = ?',
      [recurrentPatternId],
    );
    final updated = await db.update(
      "recurrent_record_patterns",
      patternMap,
      where: "id = ?",
      whereArgs: [recurrentPatternId],
    );
    await logged?.commit(db);
    _logger.info('Recurrent pattern updated: ID $recurrentPatternId');
    _notifyDatabaseChanged();
    return updated;
  }

  @override
  Future<DateTime?> getDateTimeFirstRecord() async {
    final db = await database;
    final maps = await db?.rawQuery("""
        SELECT m.*, c.name, c.color, c.category_type, c.icon, c.icon_emoji
        FROM records as m LEFT JOIN categories as c ON m.category_name = c.name AND m.category_type = c.category_type
        ORDER BY m.datetime ASC
        LIMIT 1
      """);

    var results = List.generate(maps!.length, (i) {
      Map<String, dynamic> currentRowMap = Map<String, dynamic>.from(maps[i]);
      currentRowMap["category"] = Category.fromNullableMap(currentRowMap);
      return Record.fromMap(currentRowMap);
    });

    return results.isNotEmpty ? results[0].utcDateTime : null;
  }

  Future<void> archiveCategory(
    String categoryName,
    CategoryType categoryType,
    bool isArchived,
  ) async {
    final db = (await database)!;

    // Convert the boolean `isArchived` to integer (1 for true, 0 for false)
    int isArchivedInt = isArchived ? 1 : 0;
    final logged = await ChangeLog.before(
      db,
      'categories',
      'name = ? AND category_type = ?',
      [categoryName, categoryType.index],
    );

    await db.update(
      "categories",
      {"is_archived": isArchivedInt},
      where: "name = ? AND category_type = ?",
      whereArgs: [categoryName, categoryType.index],
    );
    await logged?.commit(db);
    _logger.info(
        'Category ${isArchived ? 'archived' : 'unarchived'}: $categoryName');
    _notifyDatabaseChanged();
  }

  @override
  Future<void> resetCategoryOrderIndexes(
    List<Category> orderedCategories,
  ) async {
    final db = (await database)!;
    _logger.debug('Resetting order for ${orderedCategories.length} categories');

    // Update the sortOrder of each category based on its index in the ordered list
    for (int i = 0; i < orderedCategories.length; i++) {
      Category category = orderedCategories[i];
      int sortOrder =
          i; // Index of category in the ordered list is the sortOrder

      await db.update(
        "categories",
        {"sort_order": sortOrder},
        where: "name = ? AND category_type = ?",
        whereArgs: [category.name, category.categoryType!.index],
      );
    }
    _notifyDatabaseChanged();
  }

  @override
  Future<Set<String>> getRecentlyUsedTags() async {
    final db = (await database)!;
    final List<Map<String, dynamic>> maps = await db.rawQuery('''
      SELECT DISTINCT rt.tag_name
      FROM records_tags AS rt
      INNER JOIN records AS r
        ON rt.record_id = r.id
      ORDER BY r.datetime DESC
      LIMIT 10
    ''');
    return List.generate(
      maps.length,
      (i) => maps[i]['tag_name'] as String,
    ).toSet();
  }

  Future<void> renameTag(String oldTagName, String newTagName) async {
    final db = (await database)!;

    await db.transaction((txn) async {
      // 1. Find all record IDs associated with the old tag.
      final recordsWithOldTag = await txn.query(
        'records_tags',
        columns: ['record_id'],
        where: 'tag_name = ?',
        whereArgs: [oldTagName],
      );

      // 2. Delete all existing associations for the old tag.
      await txn.delete(
        'records_tags',
        where: 'tag_name = ?',
        whereArgs: [oldTagName],
      );
      // A standalone tag follows the rename.
      final renamedStandalone = await txn.delete(
        'fork_tags',
        where: 'name = ?',
        whereArgs: [oldTagName],
      );
      if (renamedStandalone > 0) {
        await txn.rawInsert(
            'INSERT OR IGNORE INTO fork_tags (name) VALUES (?)', [newTagName]);
      }

      // 3. Insert the associations with the new tag name.
      final batch = txn.batch();
      for (var row in recordsWithOldTag) {
        batch.insert('records_tags', {
          'record_id': row['record_id'],
          'tag_name': newTagName,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit();
    });
    await ChangeLog.tagChanged(db, 'Editou', '$oldTagName → $newTagName');
    _logger.info('Tag renamed: $oldTagName -> $newTagName');
    _notifyDatabaseChanged();
  }

  Future<void> deleteTag(String tagName) async {
    final db = (await database)!;

    // Delete all entries with the given tag_name in records_tags
    await db.delete(
      'records_tags',
      where: 'tag_name = ?',
      whereArgs: [tagName],
    );
    await db.delete('fork_tags', where: 'name = ?', whereArgs: [tagName]);
    await ChangeLog.tagChanged(db, 'Excluiu', tagName);
    _logger.info('Tag deleted: $tagName');
    _notifyDatabaseChanged();
  }
}
