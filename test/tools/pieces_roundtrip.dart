// Splits a COPY of a database into pieces and puts it together again, then
// compares every table row by row: the pieces must lose nothing and add
// nothing (the use counts the triggers keep included). Not part of the
// suite. Run with AUPP_DB=<copy of a database> flutter test test/tools/pieces_roundtrip.dart
import 'dart:io';

import 'package:aupp/hybrid_sync/sync-pieces.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  final source = Platform.environment['AUPP_DB'];
  test('pieces round trip', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final tmp = await Directory.systemTemp.createTemp('aupp_pedacos');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => tmp.path,
        );
    final original = await File(source!).readAsBytes();
    final watch = Stopwatch()..start();
    final pieces = await splitDatabase(original);
    final splitMs = watch.elapsedMilliseconds;
    final second = await splitDatabase(original);
    final unstable = [
      for (final k in pieces.keys)
        if (second[k] == null || !_same(second[k]!, pieces[k]!)) k,
    ];
    // ignore: avoid_print
    print('pedaços que mudam entre duas divisões iguais: $unstable');
    watch.reset();
    final again = await assembleDatabase(pieces);
    final assembleMs = watch.elapsedMilliseconds;
    final a = await databaseFactory.openDatabase(source, options: OpenDatabaseOptions(readOnly: true));
    final bPath = '${tmp.path}/montado.db';
    await File(bPath).writeAsBytes(again);
    final b = await databaseFactory.openDatabase(bPath, options: OpenDatabaseOptions(readOnly: true));
    final tables = [
      for (final r in await a.rawQuery("SELECT name FROM sqlite_master WHERE type IN ('table','trigger','index') ORDER BY name"))
        r['name'] as String,
    ];
    final tablesB = [
      for (final r in await b.rawQuery("SELECT name FROM sqlite_master WHERE type IN ('table','trigger','index') ORDER BY name"))
        r['name'] as String,
    ];
    expect(tablesB, tables, reason: 'mesmos objetos no esquema');
    var differences = 0;
    for (final r in await a.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'")) {
      final t = r['name'] as String;
      final rowsA = (await a.rawQuery('SELECT * FROM "$t"')).map((e) => e.toString()).toList()..sort();
      final rowsB = (await b.rawQuery('SELECT * FROM "$t"')).map((e) => e.toString()).toList()..sort();
      final setB = rowsB.toSet();
      final setA = rowsA.toSet();
      final missing = rowsA.where((x) => !setB.contains(x)).toList();
      final extra = rowsB.where((x) => !setA.contains(x)).toList();
      if (missing.isNotEmpty || extra.isNotEmpty || rowsA.length != rowsB.length) {
        differences++;
        // ignore: avoid_print
        print('DIFERENÇA em $t: ${rowsA.length} vs ${rowsB.length}; faltam ${missing.take(2)}; sobram ${extra.take(2)}');
      }
    }
    final sizes = pieces.values.map((v) => v.length).toList()..sort();
    // ignore: avoid_print
    print('pedaços=${pieces.length} resto=${pieces[restPiece]!.length ~/ 1024} KB '
        'maior mês=${sizes.last ~/ 1024} KB dividir=$splitMs ms montar=$assembleMs ms diferenças=$differences');
    expect(differences, 0);
    await a.close();
    await b.close();
    await tmp.delete(recursive: true);
  }, skip: source == null ? 'Needs AUPP_DB' : false);
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
