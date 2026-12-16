// In the browser the login lasts 30 days, and the Dinzo key never lives
// there (made-up values).
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/services/app-platform.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    AppPlatform.webForTesting = true;
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Secrets.load();
  });

  tearDown(() {
    AppPlatform.webForTesting = null;
    Secrets.clock = DateTime.now;
  });

  test('web secrets older than 30 days are gone', () async {
    Secrets.clock = () => DateTime(2026, 12, 1);
    await Secrets.write(Secrets.syncToken, 'token-do-navegador');
    await Secrets.write(Secrets.syncKey, 'CHAVEDOESPACOCOMMAISDEVINTECARACTERES');
    Secrets.clock = () => DateTime(2026, 12, 30);
    await Secrets.load();
    expect(Secrets.cached(Secrets.syncToken), 'token-do-navegador');
    expect(Secrets.sessionEnded, isFalse);
    Secrets.clock = () => DateTime(2027, 1, 1);
    await Secrets.load();
    expect(Secrets.cached(Secrets.syncToken), isNull);
    expect(Secrets.cached(Secrets.syncKey), isNull);
    expect(Secrets.sessionEnded, isTrue);
  });

  test('the Dinzo key is never kept in the browser', () async {
    await DinzoSyncService.setApiKey('dz_live_teste');
    expect(Secrets.cached(Secrets.dinzoKey), isNull);
    expect(
      ServiceConfig.sharedPreferences!.getString('dinzoApiKey'),
      isNull,
    );
    expect(DinzoSyncService.apiKey, isNull);
  });

  test('outside the browser nothing expires', () async {
    AppPlatform.webForTesting = false;
    Secrets.clock = () => DateTime(2026, 1, 1);
    await Secrets.write(Secrets.syncToken, 'token-do-computador');
    Secrets.clock = () => DateTime(2027, 6, 1);
    await Secrets.load();
    expect(Secrets.cached(Secrets.syncToken), 'token-do-computador');
  });
}
