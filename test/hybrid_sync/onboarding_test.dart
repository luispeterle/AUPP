// A new install: pulls from the server and keeps only the spaces it chooses,
// once (made-up people, data and keys; a local stand-in server).
// Each key is 600k PBKDF2 rounds: slow under the whole suite's load.
@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/automatic-writes.dart';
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

  /// The same device made anew: nothing local, nothing in the vault.
  Future<void> freshInstall() async {
    await HybridSync.disable();
    for (final space in Spaces.here) {
      await Spaces.runInSpace(space, () async {
        await (await SqliteDatabase.instance.database)?.close();
        SqliteDatabase.setDatabaseForTesting(null);
      });
    }
    final dir = Directory('${tmp.path}/aupp');
    if (await dir.exists()) await dir.delete(recursive: true);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Secrets.load();
  }

  Future<List<String>> titles() async => [
    for (final r in await ServiceConfig.database.getAllRecords()) '${r?.title}',
  ];

  test('a new install with her token sees only her space', () async {
    await HybridSync.check();
    await freshInstall();
    fake.spaces = [her];
    expect(await HybridSync.serverSpaces(fake.url, 'tok'), [her]);
    expect(
      await HybridSync.joinSpaces(url: fake.url, token: 'tok', keys: {her: herKey}),
      isNull,
    );
    expect(Spaces.here, [her]);
    expect(Spaces.active, her);
    expect(
      ServiceConfig.sharedPreferences!.getBool('hybridSyncApplyPending'),
      isTrue,
    );
    await AutomaticWrites.run(HybridSync.startup);
    expect(await titles(), ['dela']);
  });

  test('the choice happens once', () async {
    await HybridSync.check();
    await freshInstall();
    fake.spaces = [her];
    await HybridSync.joinSpaces(url: fake.url, token: 'tok', keys: {her: herKey});
    expect(HybridSync.spacesChosen, isTrue);
    fake.spaces = ['eu', her];
    expect(
      await HybridSync.joinSpaces(url: fake.url, token: 'tok', keys: {'eu': myKey}),
      isNotNull,
    );
    expect(Spaces.here, [her]);
  });

  test('an install with data has chosen already', () async {
    await HybridSync.check();
    expect(HybridSync.spacesChosen, isTrue);
  });

  test('no network at first: no empty space', () async {
    await HybridSync.check();
    await freshInstall();
    fake.spaces = [her];
    final before = fake.file(HybridSync.fileName, space: her);
    fake.online = false;
    expect(
      await HybridSync.joinSpaces(url: fake.url, token: 'tok', keys: {her: herKey}),
      'Sem conexão com o servidor.',
    );
    expect(Spaces.here, ['eu']);
    expect(HybridSync.spacesChosen, isFalse);
    expect(ServiceConfig.sharedPreferences!.getBool('hybridSyncDirty'), isNot(true));
    fake.online = true;
    await HybridSync.check();
    expect(fake.file(HybridSync.fileName, space: her), before);
  });

  test('her key on his install: a wrong one is refused, the right one syncs', () async {
    await HybridSync.check();
    final sent = fake.file(HybridSync.fileName, space: her);
    await Spaces.runInSpace(her, () => Secrets.write('${Secrets.syncKey}@$her', null));
    expect(HybridSync.keyOf(her), isNull);
    expect(
      await HybridSync.setSpaceKey(her, 'OUTRACHAVECOMMAISDEVINTECARACTERESAQUI'),
      'Essa chave não abre o arquivo que já está no servidor.',
    );
    expect(HybridSync.keyOf(her), isNull);
    expect(await HybridSync.setSpaceKey(her, herKey), isNull);
    expect(HybridSync.keyOf(her), herKey);
    expect(fake.file(HybridSync.fileName, space: her), sent);
  });

  test('the owner\'s space is home whatever the order', () async {
    await HybridSync.check();
    await freshInstall();
    expect(
      await HybridSync.joinSpaces(
        url: fake.url,
        token: 'tok',
        keys: {her: herKey, 'eu': myKey},
      ),
      isNull,
    );
    expect(Spaces.here, ['eu', her]);
  });

  test('one wrong key: nothing is chosen and nothing syncs', () async {
    await HybridSync.check();
    await freshInstall();
    final before = fake.requests;
    expect(
      await HybridSync.joinSpaces(
        url: fake.url,
        token: 'tok',
        keys: {'eu': myKey, her: 'OUTRACHAVECOMMAISDEVINTECARACTERESAQUI'},
      ),
      'Essa chave não abre o arquivo que já está no servidor.',
    );
    expect(Spaces.here, ['eu']);
    expect(HybridSync.spacesChosen, isFalse);
    expect(ServiceConfig.sharedPreferences!.getBool('hybridSyncApplyPending'), isNot(true));
    // Only reads: the two files.
    expect(fake.requests - before, lessThanOrEqualTo(2));
  });
}
