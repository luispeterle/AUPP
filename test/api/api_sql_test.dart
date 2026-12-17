// ApiSql: sqflite's Database, every call answered by the home server (the
// real binary, on a database the app created).
import 'dart:io';

import 'package:aupp/api/api-sql.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'api_server.dart';

void main() {
  late StartedApi servidor;
  late Directory dir;
  final db = ApiSql.forSpace('eu');

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('api-sql');
    await createAppDatabase('${dir.path}/eu.db');
    servidor = await startApiServer({'eu': '${dir.path}/eu.db'});
  });

  tearDownAll(() async {
    await servidor.stop();
    await dir.delete(recursive: true);
  });

  test('query builds the SELECT the way sqflite does', () async {
    await db.delete('space_prefs');
    for (final k in ['c', 'a', 'b']) {
      await db.insert('space_prefs', {'key': k, 'value': 'v$k'});
    }
    final rows = await db.query(
      'space_prefs',
      columns: ['key'],
      where: 'key != ?',
      whereArgs: ['b'],
      orderBy: 'key DESC',
      limit: 1,
    );
    expect(rows, [
      {'key': 'c'},
    ]);
    expect(await db.rawQuery('SELECT count(*) AS n FROM space_prefs'), [
      {'n': 3},
    ]);
  });

  test('insert gives the id; update and delete count', () async {
    final id = await db.insert('fork_tags', {'name': 'x'});
    expect(id, greaterThan(0));
    expect(
      await db.insert('fork_tags', {
        'name': 'x',
      }, conflictAlgorithm: ConflictAlgorithm.ignore),
      isA<int>(),
    );
    expect(
      await db.update(
        'fork_tags',
        {'name': 'y'},
        where: 'name = ?',
        whereArgs: ['x'],
      ),
      1,
    );
    expect(
      await db.delete('fork_tags', where: 'name = ?', whereArgs: ['y']),
      1,
    );
    expect(
      await db.rawUpdate('UPDATE fork_tags SET name = ? WHERE name = ?', [
        'z',
        'nenhuma',
      ]),
      0,
    );
  });

  test('a batch goes as one request, all or nothing', () async {
    final batch = db.batch();
    batch.insert('fork_tags', {'name': 'l1'});
    batch.rawInsert('INSERT INTO fork_tags (name) VALUES (?)', ['l2']);
    batch.update('fork_tags', {'name': 'l3'}, where: "name = 'l2'");
    final results = await batch.commit();
    expect(results, hasLength(3));
    expect(results[2], 1);
    final failing = db.batch()
      ..insert('fork_tags', {'name': 'l9'})
      ..rawInsert('INSERT INTO no_such_table VALUES (1)');
    await expectLater(failing.commit(noResult: true), throwsA(anything));
    expect(await db.query('fork_tags', where: "name = 'l9'"), isEmpty);
  });

  test('a transaction says it is not available', () async {
    await expectLater(
      db.transaction((tx) async {}),
      throwsA(
        isA<UnsupportedError>().having(
          (e) => e.message,
          'message',
          contains('servidor'),
        ),
      ),
    );
  });
}
