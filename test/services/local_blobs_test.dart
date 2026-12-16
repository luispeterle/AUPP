// What the app keeps beside the database (caches, sync bases): files on a
// device, a table in the browser; the same calls for both.
import 'dart:io';
import 'dart:typed_data';

import 'package:aupp/services/local-blobs.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tmp = await Directory.systemTemp.createTemp('blobs');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => tmp.path,
        );
  });

  tearDown(() async {
    await LocalBlobs.closeForTesting();
    await tmp.delete(recursive: true);
  });

  for (final inTable in [false, true]) {
    final where = inTable ? 'in a table (the browser)' : 'in files';
    test('$where: write, read, list by prefix, delete', () async {
      LocalBlobs.tableForTesting = inTable;
      expect(await LocalBlobs.readText('cache.json'), isNull);
      await LocalBlobs.writeText('cache.json', '{"a":1}');
      await LocalBlobs.write('base/r1.db', Uint8List.fromList([1, 2, 3]));
      await LocalBlobs.write('base/r2.db', Uint8List.fromList([4]));
      expect(await LocalBlobs.readText('cache.json'), '{"a":1}');
      expect(await LocalBlobs.read('base/r1.db'), [1, 2, 3]);
      expect((await LocalBlobs.list('base/')).toSet(), {'base/r1.db', 'base/r2.db'});
      await LocalBlobs.delete('base/r1.db');
      expect(await LocalBlobs.list('base/'), ['base/r2.db']);
      expect(await LocalBlobs.exists('base/r1.db'), isFalse);
      await LocalBlobs.writeText('cache.json', '{"a":2}');
      expect(await LocalBlobs.readText('cache.json'), '{"a":2}');
    });
  }
}
