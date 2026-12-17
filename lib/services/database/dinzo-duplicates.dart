import 'dart:convert';

import 'package:sqflite/sqflite.dart';

/// One record per Dinzo transaction: its id is what says two records are the
/// same, never the value or the day (two equal C6 Tag charges are two).
/// Keeps, of each repeated Dinzo id, the record with a link (estimate,
/// refund, category chosen by hand), else the lowest id: every device
/// decides the same. The tags of the others move to it, and each removal
/// goes in the change log, unless [log] is false (a copy only read, such as
/// the other device's file: its log would join this one's). Returns how many
/// records went.
Future<int> removeDinzoDuplicates(
  DatabaseExecutor db, {
  required String device,
  bool log = true,
}) async {
  final repeated = await db.rawQuery('''
    SELECT dinzo_id FROM records WHERE dinzo_id IS NOT NULL
    GROUP BY dinzo_id HAVING COUNT(*) > 1
  ''');
  var removed = 0;
  for (final row in repeated) {
    final records = await db.query(
      'records',
      where: 'dinzo_id = ?',
      whereArgs: [row['dinzo_id']],
      orderBy: 'id',
    );
    bool linked(Map<String, Object?> r) =>
        r['estimate_link'] != null ||
        r['refund_link'] != null ||
        r['iof_link'] != null ||
        r['category_manual'] == 1;
    final kept = records.firstWhere(linked, orElse: () => records.first);
    for (final r in records) {
      if (r['id'] == kept['id']) continue;
      final tags = [
        for (final t in await db.query(
          'records_tags',
          where: 'record_id = ?',
          whereArgs: [r['id']],
        ))
          t['tag_name'] as String,
      ];
      for (final tag in tags) {
        await db.insert('records_tags', {
          'record_id': kept['id'],
          'tag_name': tag,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await db.delete('records', where: 'id = ?', whereArgs: [r['id']]);
      removed++;
      if (!log) continue;
      await db.insert('change_log', {
        'at': DateTime.now().millisecondsSinceEpoch,
        'device': device,
        'action': 'Excluiu',
        'target': 'records',
        'title': (r['title'] as String?) ?? 'Lançamento ${r['id']}',
        'before_values': jsonEncode({
          for (final e in r.entries)
            if (e.value != null && e.key != 'dinzo_snapshot') e.key: e.value,
          'tags': tags.join(', '),
          'motivo': 'repetido: mesma transação da Dinzo que o ${kept['id']}',
        }),
      });
    }
  }
  return removed;
}
