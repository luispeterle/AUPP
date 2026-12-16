import 'package:aupp/casa/casa-client.dart';
import 'package:aupp/casa/casa-sql.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aupp/services/app-platform.dart';
import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/database/sqlite-migration-service.dart';
import 'package:aupp/services/logger.dart';
import 'package:aupp/services/service-config.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

import 'spaces.dart';

final _logger = Logger.withContext('splitIntoSpaces');

/// Wallet ids each person had in the home database before her split, kept so
/// rows that come back later (another device's data, an old app) find her.
const _splitWalletsKey = 'carteirasDivididas';

Map<String, List<int>> _splitWallets() {
  final raw = ServiceConfig.sharedPreferences?.getString(_splitWalletsKey);
  if (raw == null) return {};
  try {
    return {
      for (final e in (jsonDecode(raw) as Map).entries)
        e.key as String: (e.value as List).cast<int>(),
    };
  } catch (_) {
    return {};
  }
}

Future<void> _rememberSplit(String person, List<int> ids) async {
  final all = _splitWallets();
  all[person] = {...?all[person], ...ids}.toList()..sort();
  await ServiceConfig.sharedPreferences?.setString(
    _splitWalletsKey,
    jsonEncode(all),
  );
}

/// Splits the home database into one per person: every person whose
/// wallets are in it (`wallets.person`) gets `movements-<person>.db` with
/// her wallets, her records and recurrences and the categories she uses, and
/// they leave the home database. Her copy keeps nothing of anyone else's:
/// not their rows, their categories' use, their preferences, the change log,
/// the counters, nor their bytes in free pages (VACUUM).
///
/// Her history starts at `split-<person>` on every device, from what that
/// device last shared (the home space's base, split the same way), so what
/// was changed here and not yet sent still goes. She is registered before
/// the home database loses her rows: a crash in between ends in the next
/// start moving what is left. A person already split never gets her file
/// replaced: rows of hers that came back to the home database (another
/// device's data, an old app, a restored backup) move into it.
///
/// A transfer between two people stops it with [StateError]. Returns the
/// spaces made.
Future<List<String>> splitIntoSpaces() =>
    Spaces.runInSpace(Spaces.home, () async {
      // The home server's spaces are apart already: nothing to split here.
      if (CasaClient.instance != null) {
        throw UnsupportedError('Não disponível com o servidor de casa');
      }
      final home = await spaceSqlDatabase();
      final remembered = _splitWallets();
      final marked = <String, List<int>>{};
      for (final row in await home.rawQuery(
        'SELECT id, person FROM wallets WHERE person IS NOT NULL ORDER BY id',
      )) {
        (marked[row['person'] as String] ??= []).add(row['id'] as int);
      }
      final people = {...marked.keys, ...remembered.keys}.toList()..sort();
      final idsOf = {
        for (final person in people)
          person: {...?marked[person], ...?remembered[person]}.toList()..sort(),
      };
      for (final person in people) {
        final mine = idsOf[person]!.join(',');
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
      final made = <String>[];
      for (final person in people) {
        final ids = idsOf[person]!;
        final target = join(dir, Spaces.fileOf(person));
        if (await File(target).exists()) {
          // Split before: what came back moves in, her file stays.
          await _moveBack(home, person, ids, target);
          if (!Spaces.here.contains(person)) {
            await Spaces.setHere([...Spaces.here, person]);
          }
          continue;
        }
        if (!marked.containsKey(person)) continue;
        final staged = '$target.novo';
        await _deleteFiles(staged);
        await home.execute("VACUUM INTO '${staged.replaceAll("'", "''")}'");
        await _keepOnly(staged, person, ids);
        final base = await _splitBase(person, ids, dir);
        await File(staged).rename(target);
        await _rememberSplit(person, ids);
        if (!Spaces.here.contains(person)) {
          await Spaces.setHere([...Spaces.here, person]);
        }
        await Spaces.runInSpace(
          person,
          () => HybridSync.startSpaceFrom('split-$person', base: base),
        );
        await _deleteFrom(home, ids);
        made.add(person);
        _logger.info('Split $person into ${Spaces.fileOf(person)}');
      }
      return made;
    });

/// [path] with only [person]'s rows ([ids] her wallets), as her own database.
Future<void> _keepOnly(String path, String person, List<int> ids) async {
  final db = await databaseFactory.openDatabase(
    path,
    options: OpenDatabaseOptions(
      singleInstance: AppPlatform.isWeb,
      version: SqliteDatabase.version,
      onUpgrade: SqliteMigrationService.onUpgradeCopy,
    ),
  );
  try {
    final mine = ids.join(',');
    final prefix = 'livre:ajuste:$person:';
    await db.transaction((tx) async {
      await tx.execute(
        'DELETE FROM records WHERE wallet_id IS NULL '
        'OR wallet_id NOT IN ($mine)',
      );
      await tx.execute(
        'DELETE FROM recurrent_record_patterns WHERE '
        'wallet_id IS NULL OR wallet_id NOT IN ($mine)',
      );
      await tx.execute(
        'DELETE FROM records_tags WHERE record_id NOT IN '
        '(SELECT id FROM records)',
      );
      await tx.execute(
        'DELETE FROM fork_tags WHERE name NOT IN '
        '(SELECT tag_name FROM records_tags)',
      );
      await tx.execute('DELETE FROM wallets WHERE id NOT IN ($mine)');
      await tx.execute('UPDATE wallets SET person = NULL');
      await tx.rawUpdate(
        "UPDATE records SET dinzo_id = 'livre:ajuste:' || "
        'substr(dinzo_id, ?) WHERE dinzo_id LIKE ?',
        [prefix.length + 1, '$prefix%'],
      );
      // Only the categories she uses (and their parents), with her own use.
      await tx.execute(
        'DELETE FROM categories WHERE name NOT IN ('
        'SELECT category_name FROM records WHERE category_name IS NOT NULL '
        'UNION SELECT category_name FROM recurrent_record_patterns '
        'WHERE category_name IS NOT NULL) AND name NOT IN ('
        'SELECT c.parent_name FROM categories c WHERE c.parent_name IS NOT NULL '
        'AND c.name IN (SELECT category_name FROM records '
        'WHERE category_name IS NOT NULL))',
      );
      await tx.execute(
        'UPDATE categories SET last_used = (SELECT MAX(r.datetime) FROM records r '
        'WHERE r.category_name = categories.name AND r.category_type = '
        'categories.category_type), record_count = (SELECT COUNT(*) FROM '
        'records r WHERE r.category_name = categories.name AND '
        'r.category_type = categories.category_type)',
      );
      await tx.execute('DELETE FROM space_prefs');
      await tx.execute('DELETE FROM change_log');
      // The counters told how many rows someone else had.
      await tx.execute('DELETE FROM sqlite_sequence');
    });
    // What was deleted must not stay readable in free pages.
    await db.execute('VACUUM');
  } finally {
    await db.close();
  }
}

/// Her part of what this device last shared of the home space, or null.
Future<Uint8List?> _splitBase(String person, List<int> ids, String dir) async {
  final bytes = await HybridSync.homeBase();
  if (bytes == null) return null;
  final path = join(dir, 'base-${Spaces.fileOf(person)}.tmp');
  await _deleteFiles(path);
  try {
    await File(path).writeAsBytes(bytes, flush: true);
    await _keepOnly(path, person, ids);
    return await File(path).readAsBytes();
  } catch (e, st) {
    // An unreadable base: start from the data as it is.
    _logger.handle(e, st, 'Could not split the last base');
    return null;
  } finally {
    await _deleteFiles(path);
  }
}

Future<void> _deleteFrom(Database home, List<int> ids) async {
  final mine = ids.join(',');
  await home.transaction((tx) async {
    await tx.execute('DELETE FROM records WHERE wallet_id IN ($mine)');
    await tx.execute(
      'DELETE FROM recurrent_record_patterns WHERE wallet_id IN ($mine)',
    );
    await tx.execute(
      'DELETE FROM records_tags WHERE record_id NOT IN '
      '(SELECT id FROM records)',
    );
    await tx.execute('DELETE FROM wallets WHERE id IN ($mine)');
  });
}

/// Rows of an already split [person] that are in the home database again:
/// each goes into her database unless she has it already (the same Dinzo
/// transaction, or the same id, day and value), then leaves the home one.
Future<void> _moveBack(
  Database home,
  String person,
  List<int> ids,
  String target,
) async {
  final mine = ids.join(',');
  final records = await home.rawQuery(
    'SELECT * FROM records WHERE wallet_id IN ($mine)',
  );
  final patterns = await home.rawQuery(
    'SELECT * FROM recurrent_record_patterns WHERE wallet_id IN ($mine)',
  );
  final wallets = await home.rawQuery(
    'SELECT id FROM wallets WHERE id IN ($mine)',
  );
  if (records.isEmpty && patterns.isEmpty && wallets.isEmpty) return;
  await Spaces.runInSpace(person, () async {
    final hers = await spaceSqlDatabase();
    await hers.transaction((tx) async {
      for (final row in records) {
        final dinzo = row['dinzo_id'];
        final same = dinzo != null
            ? await tx.query(
                'records',
                where: 'dinzo_id = ?',
                whereArgs: [dinzo],
              )
            : await tx.query(
                'records',
                where: 'id = ? AND datetime = ? AND value = ?',
                whereArgs: [row['id'], row['datetime'], row['value']],
              );
        if (same.isNotEmpty) continue;
        final values = Map<String, Object?>.of(row);
        final taken = await tx.query(
          'records',
          where: 'id = ?',
          whereArgs: [row['id']],
        );
        if (taken.isNotEmpty) values.remove('id');
        final id = await tx.insert('records', values);
        for (final tag in await home.query(
          'records_tags',
          where: 'record_id = ?',
          whereArgs: [row['id']],
        )) {
          await tx.insert('records_tags', {
            ...tag,
            'record_id': id,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }
      }
      for (final row in patterns) {
        await tx.insert(
          'recurrent_record_patterns',
          row,
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
    });
  });
  await _deleteFrom(home, ids);
  SqliteDatabase.notifyChanged();
  _logger.info(
    'Moved ${records.length} records back into ${Spaces.fileOf(person)}',
  );
}

Future<void> _deleteFiles(String path) async {
  for (final suffix in ['', '-wal', '-shm', '-journal']) {
    final old = File('$path$suffix');
    if (await old.exists()) await old.delete();
  }
}
