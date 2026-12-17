// With the home server, the app stores no recurrence: the due ones show as
// upcoming and the server is asked to store them (once).
import 'dart:io';

import 'package:aupp/api/api-client.dart';
import 'package:aupp/api/api-database.dart';
import 'package:aupp/models/category-type.dart';
import 'package:aupp/models/category.dart';
import 'package:aupp/models/recurrent-period.dart';
import 'package:aupp/models/recurrent-record-pattern.dart';
import 'package:aupp/services/recurrent-record-service.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import 'api_server.dart';

void main() {
  late StartedApi servidor;
  late Directory dir;

  setUpAll(() async {
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
    SharedPreferences.setMockInitialValues({
      PreferencesKeys.spacesHere: ['eu'],
    });
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    dir = await Directory.systemTemp.createTemp('api-recorrentes');
    await createAppDatabase('${dir.path}/eu.db');
    servidor = await startApiServer({'eu': '${dir.path}/eu.db'});
  });

  tearDownAll(() async {
    await servidor.stop();
    await dir.delete(recursive: true);
  });

  test('com_o_servidor_nao_grava_as_passadas', () async {
    final db = ApiDatabase.forSpace('eu');
    final start = DateTime.now().toUtc().subtract(const Duration(days: 40));
    await db.addRecurrentRecordPattern(
      RecurrentRecordPattern(
        -100,
        'Aluguel',
        Category('Casa', categoryType: CategoryType.expense),
        start,
        RecurrentPeriod.EveryMonth,
        timeZoneName: 'America/Sao_Paulo',
      ),
    );
    final end = DateTime.now().add(const Duration(days: 60));
    final shown = await RecurrentRecordService().updateRecurrentRecords(end);
    // Due ones (2) and the next ones show; none stored by the app.
    expect(
      shown.where((r) => r.utcDateTime.isBefore(DateTime.now().toUtc())),
      hasLength(2),
    );
    expect(shown.every((r) => r.isFutureRecord), isTrue);
    // The server stores them, once, however often asked.
    await RecurrentRecordService().updateRecurrentRecords(end);
    Future<int> stored() async =>
        ((await ApiClient.instance!.call('eu', 'sql.consultar', {
              'sql':
                  "SELECT count(*) AS n FROM records WHERE title = 'Aluguel'",
            })) as List).single['n']
            as int;
    for (var i = 0; i < 50 && await stored() < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await stored(), 2);
  });
}
