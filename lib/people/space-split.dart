import 'dart:io';

import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/logger.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

import 'spaces.dart';

final _logger = Logger.withContext('splitIntoSpaces');

/// Splits the home database into one per person: every person whose
/// wallets are in it (`wallets.person`) gets `movements-<person>.db` with
/// her wallets, her records and recurrences and the categories, and they
/// leave the home database. Her copy keeps nothing of anyone else's: not
/// their rows, their preferences, the change log, nor their bytes in free
/// pages (VACUUM). The same data gives the same files on any device, and
/// both start her history from the same revision ([HybridSync.startSpaceFrom]).
/// A transfer between two people stops it with [StateError]. Returns the
/// spaces made.
Future<List<String>> splitIntoSpaces() => Spaces.runInSpace(Spaces.home, () async {
  final home = (await SqliteDatabase.instance.database)!;
  final people = [
    for (final row in await home.rawQuery(
      'SELECT DISTINCT person FROM wallets WHERE person IS NOT NULL '
      'ORDER BY person',
    ))
      row['person'] as String,
  ];
  for (final person in people) {
    final ids = [
      for (final row in await home.rawQuery(
        'SELECT id FROM wallets WHERE person = ?',
        [person],
      ))
        row['id'] as int,
    ];
    final mine = ids.join(',');
    final crossing = await home.rawQuery(
      'SELECT id FROM records WHERE transfer_wallet_id IS NOT NULL AND '
      '((wallet_id IN ($mine)) <> (transfer_wallet_id IN ($mine))) '
      'UNION ALL SELECT id FROM recurrent_record_patterns '
      'WHERE transfer_wallet_id IS NOT NULL AND '
      '((wallet_id IN ($mine)) <> (transfer_wallet_id IN ($mine)))',
    );
    if (crossing.isNotEmpty) {
      throw StateError(
        'Transferência entre duas pessoas: a divisão em bancos parou',
      );
    }
  }

  final dir = await SqliteDatabase.getDatabaseDirectory();
  for (final person in people) {
    final ids = [
      for (final row in await home.rawQuery(
        'SELECT id FROM wallets WHERE person = ?',
        [person],
      ))
        row['id'] as int,
    ].join(',');
    final target = join(dir, Spaces.fileOf(person));
    for (final suffix in ['', '-wal', '-shm', '-journal']) {
      final old = File('$target$suffix');
      if (await old.exists()) await old.delete();
    }
    await home.execute("VACUUM INTO '${target.replaceAll("'", "''")}'");
    final hers = await databaseFactory.openDatabase(
      target,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    try {
      final prefix = 'livre:ajuste:$person:';
      await hers.transaction((tx) async {
        await tx.execute('DELETE FROM records WHERE wallet_id IS NULL '
            'OR wallet_id NOT IN ($ids)');
        await tx.execute('DELETE FROM recurrent_record_patterns WHERE '
            'wallet_id IS NULL OR wallet_id NOT IN ($ids)');
        await tx.execute('DELETE FROM records_tags WHERE record_id NOT IN '
            '(SELECT id FROM records)');
        await tx.execute('DELETE FROM wallets WHERE id NOT IN ($ids)');
        await tx.execute('UPDATE wallets SET person = NULL');
        await tx.rawUpdate(
          "UPDATE records SET dinzo_id = 'livre:ajuste:' || "
          'substr(dinzo_id, ?) WHERE dinzo_id LIKE ?',
          [prefix.length + 1, '$prefix%'],
        );
        await tx.execute('DELETE FROM space_prefs');
        await tx.execute('DELETE FROM change_log');
      });
      // What was deleted must not stay readable in free pages.
      await hers.execute('VACUUM');
    } finally {
      await hers.close();
    }
    await home.transaction((tx) async {
      await tx.execute('DELETE FROM records WHERE wallet_id IN ($ids)');
      await tx.execute(
        'DELETE FROM recurrent_record_patterns WHERE wallet_id IN ($ids)',
      );
      await tx.execute('DELETE FROM records_tags WHERE record_id NOT IN '
          '(SELECT id FROM records)');
      await tx.execute('DELETE FROM wallets WHERE id IN ($ids)');
    });
    if (!Spaces.here.contains(person)) {
      await Spaces.setHere([...Spaces.here, person]);
    }
    await Spaces.runInSpace(person, () => HybridSync.startSpaceFrom('split-$person'));
    _logger.info('Split $person into ${Spaces.fileOf(person)}');
  }
  return people;
});
