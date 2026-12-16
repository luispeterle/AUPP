// With neither server nor folder there is nowhere to write: never the
// current directory (a sync still running when the user logs out).
import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/hybrid_sync/sync-store.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/service-config.dart';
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

  test('no server and no folder: no place to write', () {
    expect(() => HybridSync.store, throwsStateError);
  });

  test('a folder is a place', () async {
    await ServiceConfig.sharedPreferences!.setString('hybridSyncFolderPath', '/tmp/pasta');
    expect(HybridSync.store, isA<FolderStore>());
  });
}
