// The person's own preferences (space_prefs) with the home server: read from
// it, and read again when a write anywhere changes them.
import 'dart:io';

import 'package:aupp/casa/casa-sql.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:flutter_test/flutter_test.dart';

import 'casa_server.dart';

void main() {
  late StartedCasa casa;
  late Directory dir;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('casa-prefs');
    await createAppDatabase('${dir.path}/eu.db');
    casa = await startCasaServer({'eu': '${dir.path}/eu.db'});
  });

  tearDownAll(() async {
    await casa.stop();
    await dir.delete(recursive: true);
  });

  test('space_prefs come from the server and follow its changes', () async {
    await CasaSql.forSpace('eu')
        .insert('space_prefs', {'key': 'k', 'value': 'antes'});
    await SpacePrefs.load();
    expect(SpacePrefs.getString('k'), 'antes');
    // Another device changes it: the server says so and the cache reads again.
    await CasaSql.forSpace('eu')
        .update('space_prefs', {'value': 'depois'}, where: "key = 'k'");
    for (var i = 0; i < 50 && SpacePrefs.getString('k') != 'depois'; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(SpacePrefs.getString('k'), 'depois');
  });
}
