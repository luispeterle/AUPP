// A build for one person: her connections, name, documents and key come in
// the app, and it works with her things only from the first start, with
// nothing to set up (made-up data).
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/person-build.dart';
import 'package:aupp/people/person-sync.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    ConnectionsCache.use([
      const DinzoConnection(id: 'c1', accountIds: ['a1']),
      const DinzoConnection(id: 'c2', accountIds: ['a2']),
      const DinzoConnection(id: 'c3', accountIds: ['a3']),
    ]);
  });

  Future<void> apply() => PersonBuild.applyWith(
    connections: 'c2, c3',
    name: 'Ana',
    documents: 'Ana Lima;123.456',
    key: 'dz_live_teste',
  );

  test('locked to her, with her connections', () async {
    await apply();
    expect(People.locked, PersonBuild.id);
    expect(People.mainPerson, PersonBuild.id);
    expect(People.nameOf(PersonBuild.id), 'Ana');
    expect(PersonSync.includes('a2'), isTrue);
    expect(PersonSync.includes('a3'), isTrue);
    // Anyone else's (or a new connection) stays out.
    expect(PersonSync.includes('a1'), isFalse);
  });

  test('her names and key, ready', () async {
    await apply();
    expect(
      DinzoSyncService.loadConfig().selfIdentifiers,
      ['Ana Lima', '123.456'],
    );
    expect(DinzoSyncService.apiKey, 'dz_live_teste');
  });

  test('every start the same, without repeating anyone', () async {
    await apply();
    await apply();
    expect(People.all.where((p) => p.id == PersonBuild.id), hasLength(1));
  });

  test('a key typed in the app is kept', () async {
    await DinzoSyncService.setApiKey('dz_live_outra');
    await apply();
    expect(DinzoSyncService.apiKey, 'dz_live_outra');
  });
}
