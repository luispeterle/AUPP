// The platform as the code sees it, safe in the browser, and the database
// carried as bytes (how the browser keeps and syncs it).
import 'dart:io';

import 'package:aupp/models/record.dart';
import 'package:aupp/services/app-platform.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;


void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
  });

  test('outside the browser it is the real platform', () {
    expect(AppPlatform.isWeb, isFalse);
    expect(AppPlatform.isLinux, Platform.isLinux);
    expect(AppPlatform.isAndroid, Platform.isAndroid);
    expect(AppPlatform.isDesktop, Platform.isLinux || Platform.isWindows || Platform.isMacOS);
  });

  test('database bytes round trip', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final tmp = await Directory.systemTemp.createTemp('bytes');
    addTearDown(() => tmp.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => tmp.path,
        );
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    SqliteDatabase.setDatabaseForTesting(null);
    addTearDown(SqliteDatabase.closeAll);
    await ServiceConfig.database.addRecord(
      Record(-10, 'guardado', null, DateTime.utc(2026, 12, 1), walletId: 1),
    );
    final bytes = await SqliteDatabase.databaseBytes();
    expect(bytes, isNotNull);
    final db = (await SqliteDatabase.instance.database)!;
    await db.delete('records');
    expect(await ServiceConfig.database.getCountRecords(), 0);
    await SqliteDatabase.replaceWithBytes(bytes!);
    final titles = (await ServiceConfig.database.getAllRecords()).map((r) => r?.title);
    expect(titles, ['guardado']);
  });
}
