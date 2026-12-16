// The one database of today split into one per person: hers gets her
// wallets and records and nothing of his (made-up people and data).
import 'dart:io';

import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/people/space-split.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' show basename;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;

const her = 'p-1234abcd';

void main() {
  late Directory tmp;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
    tmp = await Directory.systemTemp.createTemp('space_split');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => tmp.path,
        );
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    SqliteDatabase.setDatabaseForTesting(null);
    final db = (await SqliteDatabase.instance.database)!;
    // His: the default wallet (id 1) and a caixinha; hers: two wallets.
    await db.insert('wallets', {'id': 2, 'name': 'Viagem'});
    await db.insert('wallets', {
      'id': 21, 'name': 'Carteira de Ana', 'is_default': 1, 'person': her,
    });
    await db.insert('wallets', {
      'id': 22, 'name': 'Para investir de Ana', 'kind': 'toInvest',
      'person': her,
    });
    Future<void> record(int id, int wallet, String title, {String? dinzo}) =>
        db.insert('records', {
          'id': id,
          'datetime': DateTime.utc(2026, 12, 5).millisecondsSinceEpoch,
          'value': -10.0,
          'title': title,
          'wallet_id': wallet,
          'dinzo_id': dinzo,
        });
    await record(1, 1, 'segredo dele');
    await record(2, 2, 'caixinha dele');
    for (var i = 0; i < 5; i++) {
      await record(10 + i, 21, 'compra dela $i', dinzo: 'tx-$i');
    }
    await record(20, 22, 'Ajuste', dinzo: 'livre:ajuste:$her:2026-12');
    await db.insert('records_tags', {'record_id': 10, 'tag_name': 'Nubank'});
    await db.insert('space_prefs', {'key': 'budgetPlan', 'value': '{"dele":1}'});
  });

  tearDown(() async {
    for (final space in Spaces.here) {
      await Spaces.runInSpace(space, () async {
        await (await SqliteDatabase.instance.database)?.close();
        SqliteDatabase.setDatabaseForTesting(null);
      });
    }
    await tmp.delete(recursive: true);
  });

  Future<List<Map<String, Object?>>> rows(String space, String table) =>
      Spaces.runInSpace(space, () async {
        final db = (await SqliteDatabase.instance.database)!;
        const withId = {'records', 'wallets', 'recurrent_record_patterns'};
        return db.query(table, orderBy: withId.contains(table) ? 'id' : null);
      });

  test('splits her wallets and records', () async {
    expect(await splitIntoSpaces(), [her]);
    expect(Spaces.here, ['eu', her]);
    final hers = await rows(her, 'records');
    expect(hers.map((r) => r['id']), [10, 11, 12, 13, 14, 20]);
    expect(hers.last['dinzo_id'], 'livre:ajuste:2026-12');
    final herWallets = await rows(her, 'wallets');
    expect(herWallets.map((w) => w['id']), [21, 22]);
    expect(herWallets.map((w) => w['person']), [null, null]);
    expect((await rows('eu', 'records')).map((r) => r['id']), [1, 2]);
    expect((await rows('eu', 'wallets')).map((w) => w['id']), [1, 2]);
  });

  test('her file keeps nothing of his, not even in free pages', () async {
    await splitIntoSpaces();
    expect(await rows(her, 'space_prefs'), isEmpty);
    expect(await rows(her, 'change_log'), isEmpty);
    final bytes = await File('${tmp.path}/aupp/movements-$her.db').readAsBytes();
    expect(String.fromCharCodes(bytes), isNot(contains('segredo dele')));
    expect(String.fromCharCodes(bytes), isNot(contains('caixinha dele')));
  });

  test('her tags go with her records', () async {
    await splitIntoSpaces();
    expect(await rows(her, 'records_tags').then((r) => r.length), 1);
  });

  test('twice is once', () async {
    await splitIntoSpaces();
    expect(await splitIntoSpaces(), isEmpty);
    expect((await rows(her, 'records')).length, 6);
  });

  test('a transfer between the two people stops the split', () async {
    final db = (await SqliteDatabase.instance.database)!;
    await db.update('records', {'transfer_wallet_id': 21}, where: 'id = 2');
    await expectLater(splitIntoSpaces(), throwsStateError);
    expect((await rows('eu', 'records')).length, 8);
  });

  test('both devices start her space from the same revision', () async {
    await splitIntoSpaces();
    final prefs = ServiceConfig.sharedPreferences!;
    expect(prefs.getStringList('hybridSyncChain@$her'), ['split-$her']);
  });

  Future<Database> homeDb() async =>
      Spaces.runInSpace('eu', () async => (await SqliteDatabase.instance.database)!);

  test('her rows that come back to the home database move into hers', () async {
    await splitIntoSpaces();
    await Spaces.runInSpace(her, () async {
      final db = (await SqliteDatabase.instance.database)!;
      await db.insert('records', {
        'datetime': DateTime.utc(2026, 12, 9).millisecondsSinceEpoch,
        'value': -3.0, 'title': 'nova no espaço dela', 'wallet_id': 21,
      });
    });
    final home = await homeDb();
    // Another device's old app sent her wallet and two of her purchases.
    await home.insert('wallets', {'id': 21, 'name': 'Carteira de Ana', 'person': her});
    await home.insert('records', {
      'id': 14, 'datetime': DateTime.utc(2026, 12, 5).millisecondsSinceEpoch,
      'value': -10.0, 'title': 'compra dela 4', 'wallet_id': 21, 'dinzo_id': 'tx-4',
    });
    await home.insert('records', {
      'id': 30, 'datetime': DateTime.utc(2026, 12, 8).millisecondsSinceEpoch,
      'value': -7.0, 'title': 'do celular antigo', 'wallet_id': 21, 'dinzo_id': 'tx-9',
    });
    expect(await splitIntoSpaces(), isEmpty);
    expect((await rows('eu', 'records')).map((r) => r['id']), [1, 2]);
    expect((await rows('eu', 'wallets')).map((r) => r['id']), [1, 2]);
    final titles = (await rows(her, 'records')).map((r) => r['title']).toList();
    expect(titles, contains('nova no espaço dela'));
    expect(titles, contains('do celular antigo'));
    expect(titles.where((t) => t == 'compra dela 4'), hasLength(1));
  });

  test('a split stopped before the home clean-up ends on the next start', () async {
    await splitIntoSpaces();
    final home = await homeDb();
    // As if it stopped after making her file: her rows are still home.
    await home.insert('wallets', {'id': 21, 'name': 'Carteira de Ana', 'person': her});
    for (var i = 0; i < 5; i++) {
      await home.insert('records', {
        'id': 10 + i, 'datetime': DateTime.utc(2026, 12, 5).millisecondsSinceEpoch,
        'value': -10.0, 'title': 'compra dela $i', 'wallet_id': 21, 'dinzo_id': 'tx-$i',
      });
    }
    await splitIntoSpaces();
    expect((await rows('eu', 'records')).map((r) => r['id']), [1, 2]);
    expect(await rows(her, 'records'), hasLength(6));
  });

  test('her categories are only hers, with her own use; no counters', () async {
    final home = await homeDb();
    await home.delete('categories');
    await home.insert('categories', {
      'name': 'Clínica dele', 'category_type': 0, 'record_count': 40, 'last_used': 99,
    });
    await home.insert('categories', {
      'name': 'Mercado', 'category_type': 0, 'record_count': 70, 'last_used': 99,
    });
    await home.update('records', {'category_name': 'Clínica dele', 'category_type': 0},
        where: 'id = 1');
    await home.update('records', {'category_name': 'Mercado', 'category_type': 0},
        where: 'id IN (2, 10)');
    await splitIntoSpaces();
    final cats = await rows(her, 'categories');
    expect(cats.map((c) => c['name']), ['Mercado']);
    expect(cats.single['record_count'], 1);
    expect(cats.single['last_used'], DateTime.utc(2026, 12, 5).millisecondsSinceEpoch);
    expect(await rows(her, 'sqlite_sequence'), isEmpty);
  });

  test('what was not sent before the split still goes as a change', () async {
    await Spaces.runInSpace('eu', () => HybridSync.startSpaceFrom('r1'));
    final home = await homeDb();
    await home.insert('records', {
      'id': 15, 'datetime': DateTime.utc(2026, 12, 6).millisecondsSinceEpoch,
      'value': -2.0, 'title': 'lançada sem rede', 'wallet_id': 21,
    });
    await splitIntoSpaces();
    final base = tmp
        .listSync(recursive: true)
        .whereType<File>()
        .firstWhere((f) => basename(f.path) == 'split-$her.db');
    final db = await databaseFactoryFfi.openDatabase(base.path);
    final titles = [for (final r in await db.query('records')) r['title']];
    await db.close();
    expect(titles, isNot(contains('lançada sem rede')));
    expect(titles, hasLength(6));
    expect(
      (await rows(her, 'records')).map((r) => r['title']),
      contains('lançada sem rede'),
    );
  });
}
