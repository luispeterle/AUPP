// Logging in with user and password: the keys come wrapped from the server
// and open here; nothing changes on a wrong password, and an install that
// must only join (the browser) never makes a space (made-up people and keys).
// Each key is 600k PBKDF2 rounds: slow under the whole suite's load.
@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/hybrid_sync/login-crypto.dart';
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

  /// The server knows [name] with [password], for [spaces].
  void addUser(String name, String password, Map<String, String> spaces, {List<String> extra = const []}) {
    final derived = LoginKeys.derive(name, password);
    fake.users[name] = (
      auth: derived.auth,
      scopes: [...spaces.keys, ...extra],
      keys: {
        for (final e in spaces.entries)
          e.key: LoginKeys.wrapSpaceKey(derived.wrap, e.value, user: name, space: e.key),
      },
    );
  }

  test('logging in joins her spaces and pulls her data', () async {
    await HybridSync.check();
    await freshInstall();
    fake.spaces = [her];
    addUser('ana', 'senha muito boa da ana', {her: herKey});
    expect(
      await HybridSync.login(url: fake.url, user: 'Ana', password: 'senha muito boa da ana'),
      isNull,
    );
    expect(Spaces.here, [her]);
    expect(HybridSync.user, 'ana');
    expect(HybridSync.signedIn, isTrue);
    // Her data is in at once, with the app open.
    expect(await titles(), ['dela']);
  });

  test('the owner gets both spaces and the Dinzo through the server', () async {
    await HybridSync.check();
    await freshInstall();
    addUser('eu', 'senha muito boa do dono', {'eu': myKey, her: herKey}, extra: ['dinzo']);
    expect(
      await HybridSync.login(url: fake.url, user: 'eu', password: 'senha muito boa do dono'),
      isNull,
    );
    expect(Spaces.here, ['eu', her]);
    expect(HybridSync.scopes, contains('dinzo'));
    expect(ServiceConfig.sharedPreferences!.getBool('dinzoPonte'), isTrue);
  });

  test('a wrong password changes nothing', () async {
    await HybridSync.check();
    await freshInstall();
    addUser('ana', 'senha muito boa da ana', {her: herKey});
    expect(
      await HybridSync.login(url: fake.url, user: 'ana', password: 'errada'),
      'Usuário ou senha errados.',
    );
    expect(HybridSync.signedIn, isFalse);
    expect(Spaces.here, ['eu']);
  });

  test('an install that only joins never makes a space on the server', () async {
    await freshInstall();
    expect(fake.file(HybridSync.fileName, space: 'eu'), isNull);
    expect(
      await HybridSync.joinSpaces(
        url: fake.url,
        token: 'tok',
        keys: {'eu': myKey},
        onlyExisting: true,
      ),
      contains('sincronize primeiro pelo computador'),
    );
    expect(fake.file(HybridSync.fileName, space: 'eu'), isNull);
    expect(HybridSync.spacesChosen, isFalse);
  });

  test('logging out ends the session and keeps the data on a device', () async {
    await HybridSync.check();
    await freshInstall();
    addUser('ana', 'senha muito boa da ana', {'eu': myKey, her: herKey});
    await HybridSync.login(url: fake.url, user: 'ana', password: 'senha muito boa da ana');
    await HybridSync.logout();
    expect(fake.loggedOut, 1);
    expect(HybridSync.signedIn, isFalse);
    expect(HybridSync.user, isNull);
  });

  test('on a device with someone else\'s data, another login is refused', () async {
    await HybridSync.check();
    await freshInstall();
    addUser('eu', 'senha muito boa do dono', {'eu': myKey, her: herKey});
    addUser('ana', 'senha muito boa da ana', {her: herKey});
    await HybridSync.login(url: fake.url, user: 'eu', password: 'senha muito boa do dono');
    await HybridSync.logout();
    expect(
      await HybridSync.login(url: fake.url, user: 'ana', password: 'senha muito boa da ana'),
      contains('tem os dados de eu'),
    );
    expect(HybridSync.signedIn, isFalse);
    expect(Spaces.here, ['eu', her]);
  });

  test('in the browser, another login forgets the data before', () async {
    await HybridSync.check();
    await freshInstall();
    addUser('eu', 'senha muito boa do dono', {'eu': myKey, her: herKey});
    addUser('ana', 'senha muito boa da ana', {her: herKey});
    await HybridSync.login(url: fake.url, user: 'eu', password: 'senha muito boa do dono');
    expect(
      await HybridSync.login(
        url: fake.url,
        user: 'ana',
        password: 'senha muito boa da ana',
        wipeOthers: true,
      ),
      isNull,
    );
    expect(Spaces.here, [her]);
    expect(HybridSync.user, 'ana');
    expect(Secrets.cached('${Secrets.syncKey}@eu'), isNull);
    expect(Secrets.cached(Secrets.syncKey), isNot(myKey));
  });

  test('the same user logs in again: keys renewed, data kept', () async {
    await HybridSync.check();
    await freshInstall();
    addUser('ana', 'senha muito boa da ana', {her: herKey});
    await HybridSync.login(url: fake.url, user: 'ana', password: 'senha muito boa da ana');
    await AutomaticWrites.run(HybridSync.startup);
    await HybridSync.logout();
    expect(
      await HybridSync.login(url: fake.url, user: 'ana', password: 'senha muito boa da ana'),
      isNull,
    );
    expect(await titles(), ['dela']);
  });

  test('a device with data on an empty server sends nothing until asked', () async {
    // This device has its data (synced before by a folder), the server none.
    await ServiceConfig.sharedPreferences!.setBool('espacosEscolhidos', true);
    await Spaces.setHere(['eu']);
    addUser('eu', 'senha muito boa do dono', {'eu': myKey});
    fake.spaces = ['eu'];
    expect(
      await HybridSync.login(url: fake.url, user: 'eu', password: 'senha muito boa do dono'),
      isNull,
    );
    await HybridSync.check();
    expect(fake.file(HybridSync.fileName), isNull);
    expect(HybridSync.awaitingUpload, ['eu']);
    expect(await HybridSync.uploadLocal(), isNull);
    expect(fake.file(HybridSync.fileName), isNotNull);
    expect(HybridSync.awaitingUpload, isEmpty);
  });

  test('a renewed login brings the user\'s spaces this device lacks', () async {
    await HybridSync.check();
    await freshInstall();
    // A device of the owner that never had her database.
    await ServiceConfig.sharedPreferences!.setBool('espacosEscolhidos', true);
    await Spaces.setHere(['eu']);
    addUser('eu', 'senha muito boa do dono', {'eu': myKey, her: herKey});
    expect(
      await HybridSync.login(url: fake.url, user: 'eu', password: 'senha muito boa do dono'),
      isNull,
    );
    expect(Spaces.here, ['eu', her]);
    // Her data arrives in the background: once the sync is done, it is here.
    await HybridSync.whenIdle();
    await HybridSync.check();
    expect(
      await Spaces.runInSpace(her, titles),
      ['dela'],
    );
  });
}
