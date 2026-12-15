// One record per Dinzo transaction: the schema refuses a second one, and the
// upgrade to it keeps one of each pair already there. Records without a Dinzo
// id are never compared by content: two equal C6 Tag charges are two.
import 'dart:io';

import 'package:aupp/services/database/dinzo-duplicates.dart';
import 'package:aupp/services/database/sqlite-migration-service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<Database> fresh() => databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      singleInstance: false,
      version: 37,
      onCreate: SqliteMigrationService.onCreate,
    ),
  );

  Future<void> insert(
    DatabaseExecutor db,
    int id, {
    String? dinzo,
    Set<String> tags = const {},
    String? refundLink,
    double value = -58.85,
    String title = 'Cabide',
  }) async {
    await db.insert('records', {
      'id': id,
      'datetime': 1795000000000,
      'value': value,
      'title': title,
      'wallet_id': 1,
      'dinzo_id': dinzo,
      'refund_link': refundLink,
    });
    for (final t in tags) {
      await db.insert('records_tags', {'record_id': id, 'tag_name': t});
    }
  }

  Future<Set<String>> tagsOf(Database db, int id) async => {
    for (final r in await db.query(
      'records_tags',
      where: 'record_id = ?',
      whereArgs: [id],
    ))
      r['tag_name'] as String,
  };

  Future<List<int>> ids(Database db) async => [
    for (final r in await db.query('records', orderBy: 'id')) r['id'] as int,
  ];

  /// A database with the schema-36 index, where repeats could get in.
  Future<Database> withOldIndex() async {
    final db = await fresh();
    await db.execute('DROP INDEX idx_records_dinzo_id');
    await db.execute('CREATE INDEX idx_records_dinzo_id ON records(dinzo_id)');
    return db;
  }

  test('keeps the lowest id and moves the tags', () async {
    final db = await withOldIndex();
    await insert(db, 10, dinzo: 'a', tags: {'C6'});
    await insert(db, 20, dinzo: 'a', tags: {'C6', 'Crédito'});

    expect(await removeDinzoDuplicates(db, device: 'Atualização do app'), 1);

    expect(await ids(db), [10]);
    expect(await tagsOf(db, 10), {'C6', 'Crédito'});
    final log = await db.query('change_log');
    expect(log, hasLength(1));
    expect(log.single['action'], 'Excluiu');
    expect(log.single['device'], 'Atualização do app');
  });

  test('keeps the one with a link', () async {
    final db = await withOldIndex();
    await insert(db, 10, dinzo: 'a');
    await insert(db, 20, dinzo: 'a', refundLink: '{"role":"expense"}');

    await removeDinzoDuplicates(db, device: 'Atualização do app');

    expect(await ids(db), [20]);
  });

  test('never touches records without a dinzo id', () async {
    final db = await withOldIndex();
    await insert(db, 10, title: 'C6 Tag', value: -7.5);
    await insert(db, 20, title: 'C6 Tag', value: -7.5);

    expect(await removeDinzoDuplicates(db, device: 'Atualização do app'), 0);

    expect(await ids(db), [10, 20]);
  });

  test('the schema refuses a second record with the same dinzo id', () async {
    final db = await fresh();
    await insert(db, 10, dinzo: 'b');
    await expectLater(
      insert(db, 20, dinzo: 'b'),
      throwsA(isA<DatabaseException>()),
    );
    // Without a Dinzo id, equal records are fine.
    await insert(db, 30);
    await insert(db, 40);
    expect(await ids(db), [10, 30, 40]);
  });

  test('upgrades a version 36 database', () async {
    final dir = await Directory.systemTemp.createTemp('aupp_dinzo_dup_');
    final path = '${dir.path}/movements.db';
    final old = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 36,
        onCreate: (db, version) async {
          await SqliteMigrationService.onCreate(db, version);
          await db.execute('DROP INDEX idx_records_dinzo_id');
          await db.execute(
            'CREATE INDEX idx_records_dinzo_id ON records(dinzo_id)',
          );
          await insert(db, 2391, dinzo: 'c', tags: {'Nubank'});
          await insert(db, 2427, dinzo: 'c', tags: {'Nubank'});
        },
      ),
    );
    await old.close();

    final db = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 37,
        onUpgrade: SqliteMigrationService.onUpgrade,
      ),
    );
    expect(await ids(db), [2391]);
    final index = await db.rawQuery(
      "SELECT sql FROM sqlite_master WHERE name = 'idx_records_dinzo_id'",
    );
    expect(index.single['sql'] as String, contains('UNIQUE'));
    await db.close();
  });
}
