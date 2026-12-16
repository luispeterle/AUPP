// Syncing through the server: conditional sends, a device that arrives
// second joins and sends again, no network keeps the change to send, and a
// refused token stops (made-up data, a local stand-in for the server).
// Each key is 600k PBKDF2 rounds: slow under the whole suite's load.
@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';

import 'package:aupp/hybrid_sync/hybrid-sync-core.dart';
import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/hybrid_sync/sync-store.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/services/automatic-writes.dart';
import 'package:aupp/services/backup-service.dart';
import 'package:aupp/services/preferences-backup-service.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import '../helpers/fake_sync_server.dart';

void main() {
  late Directory tmp;
  late FakeServer fake;
  const password = 'chave-de-teste-com-mais-de-vinte';

  Future<List<String>> titles() async =>
      (await ServiceConfig.database.getAllRecords())
          .whereType<Record>()
          .map((r) => r.title ?? '')
          .toList();

  Future<void> addRecord(String title) => ServiceConfig.database.addRecord(
    Record(-10, title, null, DateTime.utc(2026, 9, 1), walletId: 1),
  );

  SealedSnapshot onServer() =>
      SealedSnapshot.parse(fake.file(HybridSync.fileName)!.$1);

  /// Another device's version on the server: this data with a record added.
  Future<void> otherDeviceWrites(String title) async {
    final current = onServer();
    final copy = (await SqliteDatabase.createDatabaseSnapshot())!;
    final other = await databaseFactory.openDatabase(
      copy.path,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    await other.insert('records', {
      'id': 9000 + title.length,
      'datetime': DateTime.utc(2026, 9, 2).millisecondsSinceEpoch,
      'value': -1,
      'title': title,
      'category_name': null,
      'wallet_id': 1,
    });
    await other.close();
    final salt = randomBytes(16);
    fake.put(
      HybridSync.fileName,
      sealSnapshot((
        plain: packDatabase('{}', await copy.readAsBytes()),
        header: SnapshotHeader(
          rev: 'outro-${title.length}',
          chain: [...current.header.chain, current.header.rev],
          device: 'Celular',
          at: DateTime(2026, 10, 30, 12),
          dbVersion: SqliteDatabase.version,
          compat: HybridSync.dataCompat,
          appVersion: '9.9.9',
        ),
        key: deriveKey((password: password, salt: salt)),
        salt: salt,
      )),
    );
    await copy.delete();
  }

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // The test binding answers every request with 400: this talks to the
    // local stand-in for real.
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
    // A restart to apply arriving data is only recorded here: the real one
    // would end the test process.
    messenger.setMockMethodCallHandler(
      const MethodChannel('aupp/app'),
      (call) async => null,
    );
    tmp = await Directory.systemTemp.createTemp('hybrid_cloud');
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tmp.path,
    );
    fake = FakeServer();
    await fake.start();
    FlutterSecureStorage.setMockInitialValues({
      Secrets.syncToken: 'tok',
      Secrets.syncKey: password,
    });
    SharedPreferences.setMockInitialValues({'hybridSyncServer': fake.url});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Secrets.load();
    HybridSync.clock = () => DateTime(2026, 10, 30, 9);
    SqliteDatabase.setDatabaseForTesting(null);
    BackupService.database = ServiceConfig.database;
    SqliteDatabase.onDatabaseChanged = HybridSync.noteDatabaseWrite;
    await addRecord('segredo local');
  });

  tearDown(() async {
    SqliteDatabase.onDatabaseChanged = null;
    HybridSync.clock = DateTime.now;
    await HybridSync.disable();
    await (await SqliteDatabase.instance.database)?.close();
    SqliteDatabase.setDatabaseForTesting(null);
    await fake.server.close(force: true);
    await tmp.delete(recursive: true);
  });

  test('first device creates the file, never in the clear', () async {
    await HybridSync.check();
    expect(fake.file(HybridSync.fileName), isNotNull);
    expect(fake.file(HybridSync.fileName)!.$1, isNot(contains('segredo local')));
    final puts = fake.seen.where((h) => h.value('if-none-match') == '*');
    expect(puts, isNotEmpty);
  });

  test('a check with nothing new downloads nothing; news still come', () async {
    await HybridSync.check();
    await HybridSync.check();
    final before = fake.notModified;
    await HybridSync.check();
    expect(fake.notModified, before + 1);
    // After this device sends, the next read is of what it sent.
    await addRecord('meu');
    await HybridSync.flush();
    final afterSend = fake.notModified;
    await HybridSync.check();
    expect(fake.notModified, afterSend + 1);
    await otherDeviceWrites('do celular');
    await HybridSync.check();
    expect(await titles(), containsAll(['segredo local', 'meu', 'do celular']));
  });

  test('the monthly check: same data says nothing, a difference is found, '
      'an unused piece goes only at the next check', () async {
    await HybridSync.check();
    await addRecord('meu');
    await HybridSync.flush();
    expect(await HybridSync.monthlyCheck(force: true), isEmpty);

    // Something here the server does not have, not marked to send.
    await AutomaticWrites.run(() => addRecord('só aqui'));
    await ServiceConfig.sharedPreferences!.setBool('hybridSyncDirty', false);
    final found = await HybridSync.monthlyCheck(force: true);
    expect(found.where((l) => l.contains('records') && l.contains('só aqui')), isNotEmpty);

    // A piece no index uses: kept at the first check, gone at the next.
    fake.put('c-00000000000000000000000000000000.enc', 'velho');
    await HybridSync.monthlyCheck(force: true);
    expect(fake.file('c-00000000000000000000000000000000.enc'), isNotNull);
    await HybridSync.monthlyCheck(force: true);
    expect(fake.file('c-00000000000000000000000000000000.enc'), isNull);
    // The pieces in use stay.
    final index = fake.files.keys.where((k) => k.startsWith('eu/c-'));
    expect(index, isNotEmpty);
  });

  test('both send at once and nothing is lost', () async {
    await HybridSync.check();
    await addRecord('meu');
    // The other device sends right after this one read the server.
    fake.beforePut = () => otherDeviceWrites('do celular');
    await HybridSync.flush();
    await HybridSync.check();
    expect(await titles(), containsAll(['segredo local', 'meu', 'do celular']));
    expect(ServiceConfig.sharedPreferences!.getBool('hybridSyncDirty'), isFalse);
    expect(onServer().header.chain, contains('outro-10'));
  });

  test('offline keeps it to send, and it goes later', () async {
    await HybridSync.check();
    final before = fake.file(HybridSync.fileName)!.$2;
    fake.online = false;
    await addRecord('lançado sem rede');
    await HybridSync.flush();
    expect(ServiceConfig.sharedPreferences!.getBool('hybridSyncDirty'), isTrue);
    fake.online = true;
    await HybridSync.check();
    expect(fake.file(HybridSync.fileName)!.$2, isNot(before));
    expect(ServiceConfig.sharedPreferences!.getBool('hybridSyncDirty'), isFalse);
  });

  test('a refused token stops asking', () async {
    await HybridSync.check();
    fake.token = 'outro-token';
    await addRecord('x');
    await HybridSync.flush();
    expect(HybridSync.lastEvent.value, contains('Servidor recusou o acesso'));
    final asked = fake.requests;
    await HybridSync.check();
    expect(fake.requests, asked);
    expect(await titles(), contains('x'));
  });

  group('setting up the server', () {
    test('a wrong key keeps the old settings', () async {
      await HybridSync.check();
      final error = await HybridSync.configureServer(
        url: fake.url,
        token: 'tok',
        newPassword: 'outra-chave-que-nao-abre-o-arquivo',
      );
      expect(error, 'Essa chave não abre o arquivo que já está no servidor.');
      expect(HybridSync.password, password);
    });

    test('a refused token keeps the old token', () async {
      final error = await HybridSync.configureServer(
        url: fake.url,
        token: 'ruim',
        newPassword: password,
      );
      expect(error, 'Servidor recusou o token.');
      expect(await Secrets.read(Secrets.syncToken), 'tok');
    });

    test('no network is said as such', () async {
      fake.online = false;
      final error = await HybridSync.configureServer(
        url: fake.url,
        token: 'tok',
        newPassword: password,
      );
      expect(error, 'Sem conexão com o servidor.');
    });

    test('a short key is refused', () async {
      final error = await HybridSync.configureServer(
        url: fake.url,
        token: 'tok',
        newPassword: 'curta',
      );
      expect(error, contains('20 caracteres'));
    });

    test('a new install pulls the data', () async {
      await HybridSync.check();
      // A fresh device: same server and key, nothing local.
      await HybridSync.disable();
      final db = (await SqliteDatabase.instance.database)!;
      await db.delete('records');
      expect(
        await HybridSync.configureServer(
          url: fake.url,
          token: 'tok',
          newPassword: password,
        ),
        isNull,
      );
      // In at once, with the app open: no restart, nothing left for the
      // next start.
      expect(await titles(), contains('segredo local'));
      expect(
        ServiceConfig.sharedPreferences!.getBool('hybridSyncApplyPending'),
        isNot(true),
      );
      // What came is not sent back.
      expect(ServiceConfig.sharedPreferences!.getBool('hybridSyncDirty'), isNot(true));
    });

    test('opening the app never waits for the server', () async {
      await HybridSync.check();
      fake.online = false;
      final before = fake.requests;
      final watch = Stopwatch()..start();
      await AutomaticWrites.run(HybridSync.startup);
      expect(fake.requests, before);
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      fake.online = true;
    });

    test('backups come from the server', () async {
      await HybridSync.check();
      final backups = await HybridSync.listBackups();
      expect(backups, isNotEmpty);
      expect(fake.file(backups.first.name), isNotNull);
    });

    test('server and token are not portable', () async {
      await HybridSync.check();
      final exported = PreferencesBackupService.exportPreferences(
        ServiceConfig.sharedPreferences!,
      );
      expect(exported.containsKey('hybridSyncServer'), isFalse);
      expect(exported.values.map((v) => '$v'), isNot(contains('tok')));
    });
  });

  group('review fixes', () {
    test('an app before 600k iterations goes read-only (dataCompat)', () {
      expect(HybridSync.dataCompat, greaterThanOrEqualTo(23));
    });

    test('choosing the folder leaves the server', () async {
      await HybridSync.check();
      final folder = await Directory('${tmp.path}/pasta').create();
      expect(
        await HybridSync.configure(path: folder.path, newPassword: password),
        isNull,
      );
      expect(HybridSync.server, isNull);
      expect(await Secrets.read(Secrets.syncToken), isNull);
      expect(HybridSync.store, isNot(isA<CloudStore>()));
    });

    test('the mark to send stays on while the upload is on its way', () async {
      await HybridSync.check();
      await addRecord('no meio');
      bool? dirtyDuringUpload;
      fake.beforePut = () async {
        dirtyDuringUpload = ServiceConfig.sharedPreferences!.getBool(
          'hybridSyncDirty',
        );
      };
      await HybridSync.flush();
      expect(dirtyDuringUpload, isTrue);
      expect(ServiceConfig.sharedPreferences!.getBool('hybridSyncDirty'), isFalse);
    });

    test('a write during the upload is sent next time', () async {
      await HybridSync.check();
      await addRecord('primeiro');
      fake.beforePut = () => addRecord('durante o envio');
      await HybridSync.flush();
      expect(ServiceConfig.sharedPreferences!.getBool('hybridSyncDirty'), isTrue);
    });

    test('no key in the vault: it says so and keeps marking', () async {
      await HybridSync.check();
      FlutterSecureStorage.setMockInitialValues({Secrets.syncToken: 'tok'});
      await Secrets.load();
      await ServiceConfig.sharedPreferences!.setBool('hybridSyncDirty', false);
      await addRecord('sem cofre');
      expect(ServiceConfig.sharedPreferences!.getBool('hybridSyncDirty'), isTrue);
      await HybridSync.check();
      expect(HybridSync.lastEvent.value, contains('Cofre de senhas'));
    });

    test('a forged header does not make it read-only', () async {
      await HybridSync.check();
      final real = onServer();
      final forged = jsonDecode(fake.file(HybridSync.fileName)!.$1) as Map;
      forged['header'] = jsonEncode({
        ...jsonDecode(forged['header'] as String) as Map,
        'compat': 999,
        'rev': 'falso',
        'chain': [...real.header.chain, real.header.rev],
      });
      fake.put(HybridSync.fileName, jsonEncode(forged));
      await HybridSync.check();
      expect(HybridSync.readOnly.value, isNull);
    });
  });
}
