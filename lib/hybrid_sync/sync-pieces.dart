import 'dart:convert';
import 'dart:typed_data';

import 'package:aupp/services/database/sqlite-database.dart';
import 'package:sqflite/sqflite.dart';

/// The data split into pieces, each a file of its own on the server, so a
/// change sends (and the other devices fetch) only the piece it touched:
///
/// * `lancamentos/AAAA-MM`: that month's records and their tags;
/// * `historico/AAAA-MM`: that month's change history;
/// * `resto`: the database file without those rows (accounts, categories,
///   recurring records, settings… and the schema itself).
///
/// The index ([PieceManifest]) says which file holds each piece now.
/// Splitting and putting together are exact: [assembleDatabase] of
/// [splitDatabase] gives the same rows.
const restPiece = 'resto';

/// A month of UTC, as the piece names use.
String _monthOf(int? epochMs) {
  if (epochMs == null) return 'sem-data';
  final d = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true);
  return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';
}

/// Row values as JSON keeps them; a blob (none today) as base64.
Object? _cell(Object? value) =>
    value is Uint8List ? {'b64': base64Encode(value)} : value;

Object? _uncell(Object? value) => value is Map && value['b64'] is String
    ? base64Decode(value['b64'] as String)
    : value;

List<Map<String, Object?>> _rows(List<Map<String, Object?>> rows) => [
  for (final row in rows) {for (final e in row.entries) e.key: _cell(e.value)},
];

/// The triggers of [db] (counts of use, tags that go with their record): off
/// while rows are moved in or out, or they would count each row again.
Future<List<String>> _dropTriggers(Database db) async {
  final triggers = await db.rawQuery(
    "SELECT name, sql FROM sqlite_master WHERE type = 'trigger' AND sql IS NOT NULL",
  );
  for (final t in triggers) {
    await db.execute('DROP TRIGGER "${t['name']}"');
  }
  return [for (final t in triggers) t['sql'] as String];
}

Future<void> _restoreTriggers(Database db, List<String> triggers) async {
  for (final sql in triggers) {
    await db.execute(sql);
  }
}

/// [database] (a whole file) as pieces: name → content.
Future<Map<String, Uint8List>> splitDatabase(Uint8List database) async {
  final path = await SqliteDatabase.scratch('divisao.db', database);
  try {
    final db = await databaseFactory.openDatabase(path);
    final months = <String, Map<String, List<Map<String, Object?>>>>{};
    void add(String piece, String table, Map<String, Object?> row) =>
        ((months[piece] ??= {})[table] ??= []).add(row);
    try {
      final monthOfRecord = <Object?, String>{};
      for (final row in _rows(await db.rawQuery('SELECT * FROM records ORDER BY id'))) {
        final month = _monthOf(row['datetime'] as int?);
        monthOfRecord[row['id']] = month;
        add('lancamentos/$month', 'records', row);
      }
      for (final row in _rows(await db.rawQuery(
        'SELECT * FROM records_tags ORDER BY record_id, tag_name',
      ))) {
        add('lancamentos/${monthOfRecord[row['record_id']] ?? 'sem-data'}', 'records_tags', row);
      }
      for (final row in _rows(await db.rawQuery('SELECT * FROM change_log ORDER BY id'))) {
        add('historico/${_monthOf(row['at'] as int?)}', 'change_log', row);
      }
      // The rest: the same file without those rows (the sequences stay).
      final triggers = await _dropTriggers(db);
      await db.execute('DELETE FROM records_tags');
      await db.execute('DELETE FROM records');
      await db.execute('DELETE FROM change_log');
      await _restoreTriggers(db, triggers);
      await db.execute('VACUUM');
    } finally {
      await db.close();
    }
    final rest = await databaseFactory.readDatabaseBytes(path);
    return {
      restPiece: rest,
      for (final MapEntry(:key, :value) in months.entries)
        key: Uint8List.fromList(utf8.encode(jsonEncode(value))),
    };
  } finally {
    await SqliteDatabase.dropScratch(path);
  }
}

/// The whole database file again from its [pieces].
Future<Uint8List> assembleDatabase(Map<String, Uint8List> pieces) async {
  final rest = pieces[restPiece];
  if (rest == null) throw const FormatException('No rest piece');
  final path = await SqliteDatabase.scratch('montagem.db', rest);
  try {
    final db = await databaseFactory.openDatabase(path);
    try {
      final triggers = await _dropTriggers(db);
      await db.transaction((tx) async {
        final batch = tx.batch();
        for (final MapEntry(:key, :value) in pieces.entries) {
          if (key == restPiece) continue;
          final tables = jsonDecode(utf8.decode(value)) as Map<String, dynamic>;
          // Records before their tags.
          for (final table in ['records', 'records_tags', 'change_log']) {
            for (final row in (tables[table] as List? ?? const [])) {
              batch.insert(table, {
                for (final e in (row as Map<String, dynamic>).entries)
                  e.key: _uncell(e.value),
              });
            }
          }
        }
        await batch.commit(noResult: true);
      });
      await _restoreTriggers(db, triggers);
    } finally {
      await db.close();
    }
    return await databaseFactory.readDatabaseBytes(path);
  } finally {
    await SqliteDatabase.dropScratch(path);
  }
}

/// What the main file holds when the data goes in pieces: which file each
/// piece is in, how the pieces' key is derived, and the portable
/// preferences (small, so inline).
class PieceManifest {
  final Uint8List salt;
  final int iterations;
  final Map<String, String> pieces;
  final String preferences;

  const PieceManifest({
    required this.salt,
    required this.iterations,
    required this.pieces,
    required this.preferences,
  });

  Uint8List encode() => Uint8List.fromList(utf8.encode(jsonEncode({
    'v': 1,
    'salt': base64Encode(salt),
    'iter': iterations,
    'pieces': pieces,
    'prefs': preferences,
  })));

  /// Throws [FormatException] on anything [encode] did not write.
  factory PieceManifest.decode(Uint8List bytes) {
    try {
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      if (json['v'] != 1) throw const FormatException('Unknown index');
      final pieces = (json['pieces'] as Map).cast<String, String>();
      if (!pieces.containsKey(restPiece)) {
        throw const FormatException('Index without the rest');
      }
      return PieceManifest(
        salt: base64Decode(json['salt'] as String),
        iterations: json['iter'] as int,
        pieces: pieces,
        preferences: json['prefs'] as String,
      );
    } on FormatException {
      rethrow;
    } catch (e) {
      throw FormatException('Invalid index: $e');
    }
  }
}

/// What differs between two whole databases, table by table and row by row
/// (rows matched by their primary key): one line per difference, in
/// Portuguese, as many as there are. Empty when they hold the same data.
Future<List<String>> compareDatabases(
  Uint8List here,
  Uint8List there, {
  String hereName = 'aqui',
  String thereName = 'no servidor',
}) async {
  final pathA = await SqliteDatabase.scratch('conferencia-a.db', here);
  final pathB = await SqliteDatabase.scratch('conferencia-b.db', there);
  final out = <String>[];
  try {
    final a = await databaseFactory.openDatabase(pathA);
    final b = await databaseFactory.openDatabase(pathB);
    try {
      Future<Set<String>> tables(Database db) async => {
        for (final r in await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name NOT IN ('android_metadata', 'sqlite_sequence')",
        ))
          r['name'] as String,
      };
      final inA = await tables(a);
      final inB = await tables(b);
      for (final t in inA.difference(inB)) {
        out.add('Tabela $t só $hereName');
      }
      for (final t in inB.difference(inA)) {
        out.add('Tabela $t só $thereName');
      }
      for (final table in inA.intersection(inB).toList()..sort()) {
        final info = await a.rawQuery('PRAGMA table_info("$table")');
        final keys = [
          for (final c in info)
            if ((c['pk'] as int) > 0) c['name'] as String,
        ];
        String keyOf(Map<String, Object?> row) => keys.isEmpty
            ? row.toString()
            : keys.map((k) => '$k=${row[k]}').join(', ');
        Map<String, Map<String, Object?>> byKey(List<Map<String, Object?>> rows) =>
            {for (final row in rows) keyOf(row): row};
        final rowsA = byKey(await a.rawQuery('SELECT * FROM "$table"'));
        final rowsB = byKey(await b.rawQuery('SELECT * FROM "$table"'));
        for (final k in rowsA.keys) {
          final ra = rowsA[k]!;
          final rb = rowsB[k];
          if (rb == null) {
            out.add('$table ($k): só $hereName');
            continue;
          }
          for (final column in ra.keys) {
            if (rb.containsKey(column) && '${ra[column]}' != '${rb[column]}') {
              out.add(
                '$table ($k): $column é "${ra[column]}" $hereName e '
                '"${rb[column]}" $thereName',
              );
            }
          }
        }
        for (final k in rowsB.keys) {
          if (!rowsA.containsKey(k)) out.add('$table ($k): só $thereName');
        }
      }
    } finally {
      await a.close();
      await b.close();
    }
  } finally {
    await SqliteDatabase.dropScratch(pathA);
    await SqliteDatabase.dropScratch(pathB);
  }
  return out;
}
