// With the home server, renaming or recategorizing in the Dinzo goes through
// the server (its key), so whoever has no key of their own edits too; the
// server only touches transactions of the space's records.
import 'dart:io';

import 'package:aupp/dinzo/dinzo-api.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/models/record.dart';
import 'package:flutter_test/flutter_test.dart';

import 'api_server.dart';

void main() {
  late StartedApi servidor;
  late Directory dir;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('api-dinzo-edicao');
    await createAppDatabase('${dir.path}/eu.db');
    servidor = await startApiServer({'eu': '${dir.path}/eu.db'});
  });

  tearDownAll(() async {
    await servidor.stop();
    await dir.delete(recursive: true);
  });

  Record outra() =>
      Record(-10, 'Mercado', null, DateTime.utc(2026, 12, 16), dinzoId: 'tx-x');

  test(
    'renaming a transaction of no record here is refused by the server',
    () async {
      expect(DinzoSyncService.apiKey, isNull);
      await expectLater(
        DinzoSyncService.pushTitle(outra()),
        throwsA(
          isA<DinzoApiException>().having((e) => e.code, 'code', 'negado'),
        ),
      );
    },
  );

  test('so is changing its category', () async {
    await expectLater(
      DinzoSyncService.pushCategory(outra()),
      throwsA(isA<DinzoApiException>().having((e) => e.code, 'code', 'negado')),
    );
  });
}
