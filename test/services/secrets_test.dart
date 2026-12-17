// Secrets live in the system's vault, not in the preferences file (made-up
// values).
import 'package:aupp/dinzo/dinzo-sync-service.dart';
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
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Secrets.load();
  });

  test('setting the Dinzo key writes the vault only', () async {
    await DinzoSyncService.setApiKey('dz_live_outra');
    expect(await Secrets.read(Secrets.dinzoKey), 'dz_live_outra');
    expect(
      ServiceConfig.sharedPreferences!.getString(PreferencesKeys.dinzoApiKey),
      isNull,
    );
    await DinzoSyncService.setApiKey(null);
    expect(DinzoSyncService.apiKey, isNull);
  });
}
