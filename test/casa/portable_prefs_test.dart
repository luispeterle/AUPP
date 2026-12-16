// The preferences that go with the person (people, companies, banks of the
// day, Dinzo settings…): the device's preferences without the home server;
// with it, the home space's space_prefs, whatever space the screens show.
import 'dart:io';

import 'package:aupp/casa/casa-client.dart';
import 'package:aupp/casa/casa-sql.dart';
import 'package:aupp/casa/portable-prefs.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'casa_server.dart';

void main() {
  test('without the server, the device preferences', () async {
    SharedPreferences.setMockInitialValues({PreferencesKeys.people: '{"a":1}'});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    expect(PortablePrefs.getString(PreferencesKeys.people), '{"a":1}');
    await PortablePrefs.setBool(PreferencesKeys.disguiseEnabled, true);
    expect(
      ServiceConfig.sharedPreferences!.getBool(PreferencesKeys.disguiseEnabled),
      true,
    );
    expect(PortablePrefs.getBool(PreferencesKeys.disguiseEnabled), true);
  });

  group('with the server', () {
    late StartedCasa casa;
    late Directory dir;

    setUpAll(() async {
      dir = await Directory.systemTemp.createTemp('casa-portateis');
      await createAppDatabase('${dir.path}/eu.db');
      await createAppDatabase('${dir.path}/outra.db');
      casa = await startCasaServer({
        'eu': '${dir.path}/eu.db',
        'p-outra': '${dir.path}/outra.db',
      });
    });

    tearDownAll(() async {
      await casa.stop();
      await dir.delete(recursive: true);
    });

    test('they go to the home space even when another is on screen', () async {
      SharedPreferences.setMockInitialValues({
        PreferencesKeys.spacesHere: ['eu', 'p-outra'],
        PreferencesKeys.activeSpace: 'p-outra',
      });
      ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
      expect(CasaClient.instance, isNotNull);
      await SpacePrefs.load();
      await PortablePrefs.setString(PreferencesKeys.people, '{"b":2}');
      await PortablePrefs.setBool(PreferencesKeys.disguiseEnabled, false);
      final home = await CasaSql.forSpace('eu')
          .query('space_prefs', orderBy: 'key');
      expect(
        {for (final r in home) r['key']: r['value']},
        {
          PreferencesKeys.disguiseEnabled: 'false',
          PreferencesKeys.people: '{"b":2}',
        },
      );
      expect(await CasaSql.forSpace('p-outra').query('space_prefs'), isEmpty);
      expect(PortablePrefs.getString(PreferencesKeys.people), '{"b":2}');
      expect(PortablePrefs.getBool(PreferencesKeys.disguiseEnabled), false);
      // Not on the device.
      expect(
        ServiceConfig.sharedPreferences!.getString(PreferencesKeys.people),
        isNull,
      );
    });
  });
}
