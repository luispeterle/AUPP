// The view is a person's database; "Juntos" reads all of them and writes
// nothing (made-up people and data).
import 'package:aupp/models/record.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/people/view-database.dart';
import 'package:aupp/people/person-view.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/backup-service.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import '../helpers/test_database.dart';

const her = 'p-1234abcd';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'pessoas': '{"pessoas":[{"id":"eu","nome":"Eu"},{"id":"$her","nome":"Ana"}]}',
    });
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Spaces.setHere(['eu', her]);
    for (final space in Spaces.here) {
      await Spaces.runInSpace(space, () async {
        await TestDatabaseHelper.setupTestDatabase();
        await ServiceConfig.database.addRecord(Record(
          space == 'eu' ? -10 : -20,
          space == 'eu' ? 'meu' : 'dela',
          null,
          DateTime.utc(2026, 12, 5),
          walletId: 1,
        ));
      });
    }
  });

  Future<List<String?>> titles() async =>
      (await ServiceConfig.database.getAllRecords()).map((r) => r?.title).toList();

  test('switching the view switches the database', () async {
    await PersonView.set(her);
    expect(await titles(), ['dela']);
    await PersonView.set('eu');
    expect(await titles(), ['meu']);
  });

  test('together reads both, ids apart', () async {
    await PersonView.set(null);
    expect(Spaces.together, isTrue);
    expect(ServiceConfig.database, isA<ViewDatabase>());
    final records = (await ServiceConfig.database.getAllRecords()).whereType<Record>();
    expect(records.map((r) => r.title).toSet(), {'meu', 'dela'});
    final wallets = await ServiceConfig.database.getAllWallets();
    expect(wallets.map((w) => w.id).toSet().length, wallets.length);
    for (final r in records) {
      expect(wallets.map((w) => w.id), contains(r.walletId));
    }
    final hers = records.firstWhere((r) => r.title == 'dela');
    expect((await ServiceConfig.database.getRecordById(hers.id!))!.title, 'dela');
    expect(await ServiceConfig.database.getCountRecords(), 2);
  });

  test('together never writes', () async {
    await PersonView.set(null);
    expect(
      () => ServiceConfig.database.addRecord(
        Record(-1, 'x', null, DateTime.utc(2026, 12, 6), walletId: 1),
      ),
      throwsStateError,
    );
    expect(() => ServiceConfig.database.addWallet(Wallet('x')), throwsStateError);
    await PersonView.set('eu');
    expect(await titles(), ['meu']);
  });

  test('work in a space ignores the view', () async {
    await PersonView.set(null);
    final inHer = await Spaces.runInSpace(her, titles);
    expect(inHer, ['dela']);
  });

  test('a database kept from one view follows the next', () async {
    final kept = ServiceConfig.database;
    await PersonView.set(null);
    expect((await kept.getAllRecords()).length, 2);
    await PersonView.set(her);
    expect((await kept.getAllRecords()).map((r) => r?.title), ['dela']);
    await kept.addRecord(Record(-1, 'nova', null, DateTime.utc(2026, 12, 6), walletId: 1));
    expect(await Spaces.runInSpace('eu', titles), ['meu']);
  });

  test('a write in a space off screen does not reach the screens', () async {
    await PersonView.set('eu');
    var seen = 0;
    String? zoneSeen = 'nada';
    void listener() {
      seen++;
      zoneSeen = Spaces.zone;
    }
    SqliteDatabase.dataChangeNotifier.addListener(listener);
    addTearDown(() => SqliteDatabase.dataChangeNotifier.removeListener(listener));
    await Spaces.runInSpace(her, () => ServiceConfig.database.addRecord(
      Record(-1, 'fora da tela', null, DateTime.utc(2026, 12, 7), walletId: 1),
    ));
    expect(seen, 0);
    await Spaces.runInSpace('eu', () => ServiceConfig.database.addRecord(
      Record(-1, 'na tela', null, DateTime.utc(2026, 12, 7), walletId: 1),
    ));
    expect(seen, 1);
    expect(zoneSeen, isNull);
  });

  test('together changes no one\'s preferences', () async {
    await PersonView.set(her);
    await SpacePrefs.setString(PreferencesKeys.cashWallet, 'Carteira dela');
    await PersonView.set(null);
    await SpacePrefs.setString(PreferencesKeys.cashWallet, 'Outra');
    await PersonView.set(her);
    expect(SpacePrefs.getString(PreferencesKeys.cashWallet), 'Carteira dela');
  });

  test('a space off screen reads its own preferences', () async {
    await PersonView.set(her);
    await SpacePrefs.setString(PreferencesKeys.cashWallet, 'Carteira dela');
    await PersonView.set('eu');
    await SpacePrefs.load();
    expect(
      await Spaces.runInSpace(her, () async => SpacePrefs.getString(PreferencesKeys.cashWallet)),
      'Carteira dela',
    );
    expect(SpacePrefs.getString(PreferencesKeys.cashWallet), isNot('Carteira dela'));
  });

  test('a backup goes back only into the main database, alone', () async {
    await PersonView.set(her);
    expect(BackupService.restoreHere, isFalse);
    await PersonView.set(null);
    expect(BackupService.restoreHere, isFalse);
    await PersonView.set('eu');
    expect(BackupService.restoreHere, isTrue);
  });
}
