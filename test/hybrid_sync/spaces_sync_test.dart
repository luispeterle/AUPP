// One file and one key per person; nothing of one space goes into another's
// file, and a space that is not this install's home never touches its
// preferences (made-up people, data and keys; a local stand-in server).
// Each key is 600k PBKDF2 rounds: slow under the whole suite's load.
@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aupp/hybrid_sync/hybrid-sync-core.dart';
import 'package:aupp/hybrid_sync/sync-pieces.dart';
import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/backup-service.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import '../helpers/fake_sync_server.dart';

const her = 'p-1234abcd';
const myKey = 'CHAVEDOESPACOEUCOMMAISDEVINTECARACTERES';
const herKey = 'CHAVEDOESPACODELACOMMAISDEVINTECARACTERES';

void main() {
  late Directory tmp;
  late FakeServer fake;

  Future<void> addRecord(String title) => ServiceConfig.database.addRecord(
    Record(-10, title, null, DateTime.utc(2026, 9, 1), walletId: 1),
  );

  /// What a space's file on the server holds, opened with [key]: the
  /// index, and the database put together from its pieces there.
  Future<({String preferences, Uint8List database})> open(String space, String key) async {
    final sealed = SealedSnapshot.parse(fake.file(HybridSync.fileName, space: space)!.$1);
    final plain = openSnapshot(sealed.openWith(deriveKeyIterated((
      password: key,
      salt: sealed.salt,
      iterations: sealed.iterations,
    ))));
    if (sealed.header.payload == payloadDatabase) return unpackDatabase(plain);
    final manifest = PieceManifest.decode(plain);
    final keys = pieceKeys(deriveKeyIterated((
      password: key,
      salt: manifest.salt,
      iterations: manifest.iterations,
    )));
    final pieces = {
      for (final MapEntry(key: piece, value: name) in manifest.pieces.entries)
        piece: openPiece(keys, name, fake.file(name, space: space)!.$1),
    };
    return (preferences: manifest.preferences, database: await assembleDatabase(pieces));
  }

  Future<List<String>> titlesIn(Uint8List database) async {
    final file = File('${tmp.path}/aberto-${database.length}.db');
    await file.writeAsBytes(database);
    final db = await databaseFactoryFfi.openDatabase(file.path);
    final titles = [
      for (final r in await db.query('records')) '${r['title']}',
    ];
    await db.close();
    return titles;
  }

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/package_info'),
      (call) async => {
        'appName': 'AUPP',
        'packageName': 'x',
        'version': '1.15.14',
        'buildNumber': '1',
      },
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('aupp/app'),
      (call) async => null,
    );
    tmp = await Directory.systemTemp.createTemp('spaces_sync');
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tmp.path,
    );
    fake = FakeServer()..spaces = ['eu', her];
    await fake.start();
    FlutterSecureStorage.setMockInitialValues({
      Secrets.syncToken: 'tok',
      Secrets.syncKey: myKey,
      '${Secrets.syncKey}@$her': herKey,
    });
    SharedPreferences.setMockInitialValues({
      'hybridSyncServer': fake.url,
      PreferencesKeys.companies: '{"empresas":[{"nome":"Empresa Teste"}]}',
    });
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Secrets.load();
    await Spaces.setHere(['eu', her]);
    HybridSync.clock = () => DateTime(2026, 10, 30, 9);
    BackupService.database = ServiceConfig.database;
    SqliteDatabase.onDatabaseChanged = HybridSync.noteDatabaseWrite;
    for (final space in Spaces.here) {
      await Spaces.runInSpace(space, () async {
        SqliteDatabase.setDatabaseForTesting(null);
        await addRecord(space == 'eu' ? 'meu' : 'dela');
      });
    }
  });

  tearDown(() async {
    SqliteDatabase.onDatabaseChanged = null;
    HybridSync.clock = DateTime.now;
    for (final space in Spaces.here) {
      await Spaces.runInSpace(space, () async {
        await (await SqliteDatabase.instance.database)?.close();
        SqliteDatabase.setDatabaseForTesting(null);
      });
    }
    await HybridSync.disable();
    await fake.server.close(force: true);
    await tmp.delete(recursive: true);
  });

  test('each space syncs with its own file and key', () async {
    await HybridSync.check();
    expect(fake.file(HybridSync.fileName), isNotNull);
    expect(fake.file(HybridSync.fileName, space: her), isNotNull);
    expect(await titlesIn((await open('eu', myKey)).database), ['meu']);
    expect(await titlesIn((await open(her, herKey)).database), ['dela']);
    await expectLater(open(her, myKey), throwsA(anything));
  });

  test('her file has nothing of his', () async {
    await HybridSync.check();
    final hers = await open(her, herKey);
    expect(await titlesIn(hers.database), isNot(contains('meu')));
    for (final key in [
      PreferencesKeys.people,
      PreferencesKeys.companies,
      PreferencesKeys.dinzoConfig,
      PreferencesKeys.dinzoApiKey,
    ]) {
      expect(hers.preferences, isNot(contains(key)));
    }
    expect(hers.preferences, isNot(contains('Empresa Teste')));
  });

  test('a file of a space that is not home never touches the preferences',
      () async {
    await HybridSync.check();
    // Her own install sent her preferences.
    final sealed = SealedSnapshot.parse(fake.file(HybridSync.fileName, space: her)!.$1);
    final salt = randomBytes(16);
    final mine = await open(her, herKey);
    fake.put(
      HybridSync.fileName,
      sealSnapshot((
        plain: packDatabase('{"empresas":"{\\"empresas\\":[]}"}', mine.database),
        header: SnapshotHeader(
          rev: 'dela-2',
          chain: [...sealed.header.chain, sealed.header.rev],
          device: 'Celular',
          at: DateTime(2026, 10, 30, 12),
          dbVersion: SqliteDatabase.version,
          compat: HybridSync.dataCompat,
          appVersion: '9.9.9',
        ),
        key: deriveKey((password: herKey, salt: salt)),
        salt: salt,
      )),
      space: her,
    );
    await HybridSync.check();
    expect(
      ServiceConfig.sharedPreferences!.getString(PreferencesKeys.companies),
      contains('Empresa Teste'),
    );
    // Sent back as it came.
    await Spaces.runInSpace(her, () => addRecord('outra dela'));
    await HybridSync.flush();
    expect(jsonDecode((await open(her, herKey)).preferences), {
      'empresas': '{"empresas":[]}',
    });
  });

  test('each space has its own state', () async {
    await HybridSync.check();
    final prefs = ServiceConfig.sharedPreferences!;
    expect(prefs.getStringList('hybridSyncChain'), isNotEmpty);
    expect(prefs.getStringList('hybridSyncChain@$her'), isNotEmpty);
    expect(
      prefs.getStringList('hybridSyncChain'),
      isNot(prefs.getStringList('hybridSyncChain@$her')),
    );
  });

  test('a derived key is kept in the vault and goes with the sync', () async {
    await HybridSync.check();
    expect(Secrets.cached('${Secrets.syncKey}.derivadas'), isNotNull);
    expect(Secrets.cached('${Secrets.syncKey}@$her.derivadas'), isNotNull);
    await HybridSync.disable();
    expect(Secrets.cached('${Secrets.syncKey}.derivadas'), isNull);
  });
}
