// The Dinzo through the sync server: the device sends its own token, never a
// Dinzo key; and a device that did not turn the bridge on has no Dinzo
// (made-up tokens).
import 'dart:convert';
import 'dart:io';

import 'package:aupp/dinzo/dinzo-api.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late HttpServer server;
  final seen = <(String, String?)>[];

  setUp(() async {
    seen.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      seen.add((req.uri.path, req.headers.value('authorization')));
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({'id': 'u1', 'name': 'Teste'}));
      await req.response.close();
    });
    FlutterSecureStorage.setMockInitialValues({
      Secrets.workerToken: 'tok-aparelho',
    });
    SharedPreferences.setMockInitialValues({
      'workerServidor': 'http://${server.address.host}:${server.port}',
    });
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Secrets.load();
  });

  tearDown(() => server.close(force: true));

  test('a device without the bridge on has no Dinzo', () {
    expect(DinzoSyncService.apiKey, isNull);
  });

  test('the bridge sends the device token, never a Dinzo key', () async {
    await ServiceConfig.sharedPreferences!.setBool(
      PreferencesKeys.dinzoBridge,
      true,
    );
    final key = DinzoSyncService.apiKey;
    expect(key, DinzoApi.bridgeKey);
    final api = DinzoApi(key!);
    expect((await api.me())['id'], 'u1');
    api.close();
    expect(seen.single.$1, '/v1/dinzo/v1/me');
    expect(seen.single.$2, 'Bearer tok-aparelho');
    expect(seen.single.$2, isNot(contains('dz_')));
  });

  test('with the bridge on, the bridge wins over a local key', () async {
    await ServiceConfig.sharedPreferences!.setBool(
      PreferencesKeys.dinzoBridge,
      true,
    );
    await Secrets.write(Secrets.dinzoKey, 'dz_live_local');
    expect(DinzoSyncService.apiKey, DinzoApi.bridgeKey);
    await ServiceConfig.sharedPreferences!.setBool(
      PreferencesKeys.dinzoBridge,
      false,
    );
    expect(DinzoSyncService.apiKey, 'dz_live_local');
  });
}
