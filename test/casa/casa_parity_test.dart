// The home server and the local database, side by side: the same writes,
// step by step, leave the same rows in both (and the server logs a change
// exactly when the app did), and every read answers the same. The server
// is the real binary (server/casa), on a copy of a database the app itself
// created.
import 'dart:convert';
import 'dart:io';

import 'package:aupp/casa/casa-client.dart';
import 'package:aupp/casa/casa-database.dart';
import 'package:aupp/models/category-type.dart';
import 'package:aupp/models/category.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/models/recurrent-period.dart';
import 'package:aupp/models/recurrent-record-pattern.dart';
import 'package:aupp/services/database/database-interface.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/database/sqlite-migration-service.dart';
import 'package:aupp/services/service-config.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import 'parity_fixture.dart';

/// Set by a trigger with the clock of whoever wrote: never the same.
const _clockColumns = {'last_used'};

void main() {
  late Directory dir;
  late Process server;
  late Database local;
  late String serverFile;
  final remote = CasaDatabase.forSpace('eu');

  setUpAll(() async {
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final build = await Process.run('cargo', [
      'build',
      '--manifest-path',
      'server/casa/Cargo.toml',
    ]);
    expect(build.exitCode, 0, reason: '${build.stderr}');

    // One empty database made by the app, copied to the server.
    dir = await Directory.systemTemp.createTemp('casa-paridade');
    final localFile = '${dir.path}/local.db';
    final created = await databaseFactory.openDatabase(
      localFile,
      options: OpenDatabaseOptions(
        version: SqliteDatabase.version,
        onCreate: SqliteMigrationService.onCreate,
      ),
    );
    await created.close();
    await Directory('${dir.path}/dados/bancos').create(recursive: true);
    serverFile = '${dir.path}/dados/bancos/eu.db';
    await File(localFile).copy(serverFile);
    local = await databaseFactory.openDatabase(localFile);
    SqliteDatabase.setDatabaseForTesting(local);

    await File('${dir.path}/dados/usuarios.json').writeAsString(
      jsonEncode({
        'teste': {
          'auth': sha256.convert(utf8.encode('abc')).toString(),
          'scopes': ['eu'],
        },
      }),
    );
    final port = 7600 + DateTime.now().millisecond % 300;
    server = await Process.start(
      'server/casa/target/debug/aupp-casa',
      [],
      environment: {
        'AUPP_DADOS': '${dir.path}/dados',
        'AUPP_PORTA': '$port',
        'RUST_LOG': 'warn',
      },
    );
    server.stderr.transform(utf8.decoder).listen(stderr.write);
    final base = Uri.parse('http://127.0.0.1:$port');
    http.Response? login;
    for (var i = 0; i < 50 && login == null; i++) {
      try {
        login = await http.post(
          base.replace(path: '/v1/login'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({'user': 'teste', 'auth': 'abc', 'device': 'app'}),
        );
      } on SocketException {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    final token = jsonDecode(login!.body)['token'] as String;
    CasaClient.instance = CasaClient(base, () => token, device: 'Teste');
  });

  tearDownAll(() async {
    await CasaClient.instance?.close();
    server.kill();
    await dir.delete(recursive: true);
  });

  /// Every row of every table (but the log), [_clockColumns] left out.
  Future<Map<String, List<Map<String, Object?>>>> dump(Database db) async {
    final tables = [
      for (final t in await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT IN ('change_log', 'sqlite_sequence', 'android_metadata') ORDER BY name",
      ))
        t['name'] as String,
    ];
    return {
      for (final t in tables)
        t: [
          for (final row in await db.rawQuery(
            'SELECT * FROM "$t" ORDER BY rowid',
          ))
            {
              for (final e in row.entries)
                if (!_clockColumns.contains(e.key)) e.key: e.value,
            },
        ],
    };
  }

  Future<int> logCount(Database db) async =>
      (await db.rawQuery('SELECT count(*) AS n FROM change_log')).first['n']
          as int;

  /// A value equal enough: numbers by value, and the time of a record made
  /// "now" (each side has its own clock) within a minute.
  bool same(String column, Object? a, Object? b) {
    if (a is num && b is num) {
      if (column == 'datetime') return (a - b).abs() < 60000;
      return a == b;
    }
    return a == b;
  }

  Future<void> expectSameRows(String step) async {
    final there = await databaseFactory.openDatabase(
      serverFile,
      options: OpenDatabaseOptions(readOnly: true),
    );
    try {
      final a = await dump(local), b = await dump(there);
      expect(b.keys, a.keys, reason: '$step: tabelas');
      for (final t in a.keys) {
        expect(b[t]!.length, a[t]!.length, reason: '$step: linhas em $t');
        for (var i = 0; i < a[t]!.length; i++) {
          final x = a[t]![i], y = b[t]![i];
          for (final c in x.keys) {
            if (!same(c, x[c], y[c]))
              fail(
                '$step: $t linha $i coluna $c: local ${x[c]} servidor ${y[c]}',
              );
          }
        }
      }
    } finally {
      await there.close();
    }
  }

  test(
    'the same writes leave the same rows; every read answers the same',
    () async {
      final db = SqliteDatabase.instance;
      final wallets = await fillFixture(db);
      expect(await fillFixture(remote), wallets);
      await expectSameRows('dados iniciais');

      final there = () => databaseFactory.openDatabase(
        serverFile,
        options: OpenDatabaseOptions(readOnly: true),
      );
      final steps = <String, Future<void> Function(DatabaseInterface db)>{
        'editar título': (db) async {
          final r = (await db.getRecordById(5))!;
          r.title = 'Mudado';
          r.tags = {'nova', 'casa'};
          await db.updateRecordById(5, r);
        },
        'carteira em lote': (db) =>
            db.updateRecordWalletInBatch([6, 7, 8], wallets[2]),
        'duplicar em lote': (db) => db.duplicateRecordsInBatch([9, 10]),
        'renomear etiqueta': (db) => db.renameTag('viagem', 'passeio'),
        'apagar etiqueta': (db) => db.deleteTag('presente'),
        'arquivar categoria': (db) =>
            db.archiveCategory('Bar', CategoryType.expense, true),
        'editar categoria': (db) => db.updateCategory(
          'Feira',
          CategoryType.expense,
          Category(
            'Hortifruti',
            iconCodePoint: 4,
            categoryType: CategoryType.expense,
            parentName: 'Mercado',
          ),
        ),
        'mover lançamentos de carteira': (db) =>
            db.moveRecordsToWallet(wallets[1], wallets[2]),
        'apagar carteira com lançamentos': (db) =>
            db.deleteWalletAndRecords(wallets[2]),
        'padrão e predefinida': (db) async {
          await db.setDefaultWallet(wallets[1]);
          await db.setPredefinedWallet(wallets[1]);
        },
        'reordenar': (db) async {
          await db.resetWalletOrderIndexes(
            (await db.getAllWallets()).reversed.toList(),
          );
          final cats = (await db.getCategoriesByType(CategoryType.expense))
              .whereType<Category>()
              .toList();
          await db.resetCategoryOrderIndexes(cats.reversed.toList());
        },
        'recorrente nova': (db) => db.addRecurrentRecordPattern(
          RecurrentRecordPattern(
            -70.0,
            'Internet',
            Category('Casa', categoryType: CategoryType.expense),
            fixtureStart,
            RecurrentPeriod.EveryMonth,
            id: 'p-internet',
            walletId: wallets[0],
          ),
        ),
        'editar recorrente': (db) async {
          final p = (await db.getRecurrentRecordPattern('p-salario'))!;
          p.value = 5500.0;
          await db.updateRecordPatternById('p-salario', p);
        },
        'apagar futuros da recorrente': (db) =>
            db.deleteFutureRecordsByPatternId(
              'p-aluguel',
              DateTime.utc(2026, 6, 1),
            ),
        'apagar recorrente': (db) =>
            db.deleteRecurrentRecordPatternById('p-curso'),
        'apagar categoria': (db) =>
            db.deleteCategory('Pedágio', CategoryType.expense),
        'lote repetido não entra': (db) => db.addRecordsInBatch([
          Record(
            -12.5,
            'Repetido',
            Category('Mercado', categoryType: CategoryType.expense),
            fixtureStart,
            timeZoneName: 'America/Sao_Paulo',
            walletId: wallets[0],
          ),
        ]),
        'apagar em lote': (db) => db.deleteRecordsInBatch([11, 12, 13, 400]),
      };
      for (final MapEntry(key: step, value: run) in steps.entries) {
        final logBefore = await logCount(local);
        final serverDb = await there();
        final serverLogBefore = await logCount(serverDb);
        await serverDb.close();
        await run(db);
        await run(remote);
        await expectSameRows(step);
        final serverAfter = await there();
        final serverLogged = await logCount(serverAfter) > serverLogBefore;
        final device = await serverAfter.rawQuery(
          "SELECT count(*) AS n FROM change_log WHERE device != 'Teste' AND id > ?",
          [serverLogBefore],
        );
        await serverAfter.close();
        expect(
          serverLogged,
          await logCount(local) > logBefore,
          reason: '$step: Histórico',
        );
        expect(device.first['n'], 0, reason: '$step: aparelho no Histórico');
      }

      // Every read, with the same arguments.
      Future<void> sameRead(
        String name,
        Future<Object?> Function(DatabaseInterface db) read,
      ) async {
        expect(
          _plain(await read(remote)),
          _plain(await read(db)),
          reason: name,
        );
      }

      final months = [
        DateTime(2026, 12),
        DateTime(2030, 1),
        DateTime(2025, 10),
      ];
      for (final from in months) {
        final to = DateTime(
          from.year,
          from.month + (from.year == 2025 ? 14 : 1),
        ).subtract(const Duration(minutes: 1));
        await sameRead(
          'getAllRecordsInInterval $from',
          (db) => db.getAllRecordsInInterval(from, to),
        );
        await sameRead(
          'getAggregatedRecordsByTagInInterval $from',
          (db) => db.getAggregatedRecordsByTagInInterval(from, to),
        );
      }
      for (final asOf in [
        DateTime.utc(2025, 12, 1),
        DateTime.utc(2026, 6, 15),
        DateTime.utc(2027, 1, 1),
      ]) {
        await sameRead(
          'getWalletsBalanceAsOf $asOf',
          (db) => db.getWalletsBalanceAsOf(asOf),
        );
      }
      final expense = CategoryType.expense;
      final reads = <String, Future<Object?> Function(DatabaseInterface db)>{
        'getAllCategories': (db) => db.getAllCategories(),
        'getCategoriesByType': (db) =>
            db.getCategoriesByType(CategoryType.income),
        'getCategory': (db) => db.getCategory('Mercado', expense),
        'getCategory ausente': (db) => db.getCategory('Nada', expense),
        'getRecordById': (db) => db.getRecordById(5),
        'getRecordById ausente': (db) => db.getRecordById(99999),
        'getAllRecords': (db) => db.getAllRecords(),
        'getCountRecords': (db) => db.getCountRecords(),
        'getDateTimeFirstRecord': (db) => db.getDateTimeFirstRecord(),
        'getMatchingRecord': (db) async =>
            db.getMatchingRecord(await db.getRecordById(20)),
        'suggestedRecordTitles': (db) =>
            db.suggestedRecordTitles('1', 'Mercado'),
        'getTagsForRecord': (db) => db.getTagsForRecord(5),
        'getAllTags': (db) => db.getAllTags(),
        'getRecentlyUsedTags': (db) => db.getRecentlyUsedTags(),
        'getMostUsedTagsForCategory': (db) =>
            db.getMostUsedTagsForCategory('Mercado', expense),
        'getAllRecordTagAssociations': (db) => db.getAllRecordTagAssociations(),
        'getRecurrentRecordPatterns': (db) => db.getRecurrentRecordPatterns(),
        'getRecurrentRecordPattern': (db) =>
            db.getRecurrentRecordPattern('p-aluguel'),
        'getEstimateLinks': (db) => db.getEstimateLinks(),
        'getAllWallets': (db) => db.getAllWallets(),
        'getWalletById': (db) => db.getWalletById(wallets[0]),
        'getWalletByName': (db) => db.getWalletByName('Reserva'),
        'getPredefinedWallet': (db) => db.getPredefinedWallet(),
        'getDefaultWallet': (db) => db.getDefaultWallet(),
      };
      for (final MapEntry(key: name, value: read) in reads.entries) {
        await sameRead(name, read);
      }
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

/// A read result as plain data to compare: models by their maps (and a
/// record's tags, sorted), sets sorted.
Object? _plain(Object? v) {
  if (v is Record) {
    // A record made "now" has each side's own clock: to the minute.
    final map = v.toMap()
      ..['datetime'] = (v.toMap()['datetime'] as int) ~/ 60000;
    return {
      ...map,
      'tags': (v.tags.toList()..sort()),
      'category': v.category?.toMap()?..remove('last_used'),
    };
  }
  if (v is RecurrentRecordPattern)
    return {
      ...v.toMap(),
      'category': v.category?.toMap()?..remove('last_used'),
    };
  if (v is Category) return v.toMap()..remove('last_used');
  if (v is Iterable && v is! List)
    return [for (final x in v) _plain(x)]..sort((a, b) => '$a'.compareTo('$b'));
  if (v is List) return [for (final x in v) _plain(x)];
  if (v is Map) return {for (final e in v.entries) e.key: _plain(e.value)};
  try {
    return (v as dynamic).toMap();
  } on NoSuchMethodError {
    return v;
  }
}
