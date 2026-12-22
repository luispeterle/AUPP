// One database per person: the zone's space wins over the active one
// (made-up data).
import 'package:aupp/models/record.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import '../helpers/test_database.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Spaces.setHere(['eu', 'p-12345678']);
    for (final space in Spaces.here) {
      await Spaces.runInSpace(space, TestDatabaseHelper.setupTestDatabase);
    }
  });

  Future<List<String>> titles() async =>
      (await ServiceConfig.database.getAllRecords())
          .whereType<Record>()
          .map((r) => r.title ?? '')
          .toList();

  Record record(String title) =>
      Record(-1, title, null, DateTime.utc(2026, 12, 1), walletId: 1);

  test('each space has its own database', () async {
    await Spaces.runInSpace(
      'eu',
      () => ServiceConfig.database.addRecord(record('meu')),
    );
    await TestDatabaseHelper.asOwnerOf(
      'p-12345678',
      () => ServiceConfig.database.addRecord(record('dela')),
    );
    expect(await Spaces.runInSpace('eu', titles), ['meu']);
    expect(await Spaces.runInSpace('p-12345678', titles), ['dela']);
  });

  test('the zone wins over the active space', () async {
    await Spaces.setActive('eu');
    await TestDatabaseHelper.asOwnerOf('p-12345678', () async {
      expect(Spaces.current, 'p-12345678');
      expect(People.mainPerson, 'p-12345678');
      await ServiceConfig.database.addRecord(record('dela'));
    });
    expect(Spaces.current, 'eu');
    expect(await titles(), isEmpty);
  });

  test('the active space is one of here', () async {
    await Spaces.setActive('p-12345678');
    expect(Spaces.current, 'p-12345678');
    await Spaces.setActive('outro');
    expect(Spaces.active, 'eu');
  });

  test('without a list, this install is the first person alone', () async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    expect(Spaces.here, [People.mainId]);
  });
}
