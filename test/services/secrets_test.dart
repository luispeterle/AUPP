// Secrets live in the system's vault, not in the preferences file (made-up
// values).
import 'package:aupp/demo/demo-mode.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'hybridSyncPassword': 'senha-de-teste-bem-comprida',
      PreferencesKeys.dinzoApiKey: 'dz_live_teste',
    });
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Secrets.load();
  });

  test('migrates the password and the Dinzo key out of preferences', () async {
    await Secrets.migrateFromPreferences();
    final prefs = ServiceConfig.sharedPreferences!;
    expect(prefs.getString('hybridSyncPassword'), isNull);
    expect(prefs.getString(PreferencesKeys.dinzoApiKey), isNull);
    expect(await Secrets.read(Secrets.syncKey), 'senha-de-teste-bem-comprida');
    expect(await Secrets.read(Secrets.dinzoKey), 'dz_live_teste');
    // What reads them sees the same values.
    expect(HybridSync.password, 'senha-de-teste-bem-comprida');
    expect(DinzoSyncService.apiKey, 'dz_live_teste');
  });

  test('before migrating, the old place still works', () {
    expect(HybridSync.password, 'senha-de-teste-bem-comprida');
    expect(DinzoSyncService.apiKey, 'dz_live_teste');
  });

  test('setting the Dinzo key writes the vault only', () async {
    await Secrets.migrateFromPreferences();
    await DinzoSyncService.setApiKey('dz_live_outra');
    expect(await Secrets.read(Secrets.dinzoKey), 'dz_live_outra');
    expect(
      ServiceConfig.sharedPreferences!.getString(PreferencesKeys.dinzoApiKey),
      isNull,
    );
    await DinzoSyncService.setApiKey(null);
    expect(DinzoSyncService.apiKey, isNull);
  });

  test('the header names the kind of device only', () {
    expect(HybridSync.deviceName, anyOf('Computador', 'Celular'));
  });

  test('the demo never touches the real vault', () async {
    await Secrets.migrateFromPreferences();
    DemoMode.active = true;
    try {
      await Secrets.load();
      expect(Secrets.cached(Secrets.syncKey), isNull);
      await Secrets.write(Secrets.syncKey, 'senha-da-demo-bem-comprida');
      await Secrets.write(Secrets.dinzoKey, null);
    } finally {
      DemoMode.active = false;
    }
    await Secrets.load();
    expect(await Secrets.read(Secrets.syncKey), 'senha-de-teste-bem-comprida');
    expect(await Secrets.read(Secrets.dinzoKey), 'dz_live_teste');
  });
}
