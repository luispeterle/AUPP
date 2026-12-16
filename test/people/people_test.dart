// Who owns each Dinzo connection, account and card (made-up people).
import 'dart:convert';

import 'package:aupp/people/spaces.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/services/preferences-backup-service.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

DinzoConnection connection(String id, List<String> accounts) => DinzoConnection(
  id: id,
  connectorName: 'Banco $id',
  status: 'UPDATED',
  accountIds: accounts,
);

void main() {
  late Person ana;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    ConnectionsCache.use([
      connection('c1', ['a1', 'a2']),
      connection('c2', ['a3']),
      connection('c3', []),
    ]);
    ana = await People.add('Ana');
  });

  test('account follows its connection', () async {
    await People.setConnectionOwner('c2', ana.id);
    expect(People.ownerOfAccount('a3'), ana.id);
    expect(People.ownerOfAccount('a1'), People.mainId);
  });

  test('hand-picked account wins', () async {
    await People.setAccountOwner('a9', ana.id);
    expect(People.ownerOfAccount('a9'), ana.id);
    expect(People.ownerOfAccount('nope'), People.mainId);
    expect(People.ownerOfAccount(null), People.mainId);
  });

  test('locked install makes that person the main one', () async {
    expect(People.mainPerson, People.mainId);
    await Spaces.setHere([ana.id]);
    expect(People.mainPerson, ana.id);
    expect(People.mainPerson, ana.id);
    // Unmarked stays with the first person: the locked install leaves it out.
    expect(People.ownerOfAccount('a1'), People.mainId);
    await Spaces.setHere([People.mainId, ana.id]);
    expect(People.mainPerson, People.mainId);
  });

  test('card user defaults to the account owner', () async {
    expect(People.userOfCard('a1', '1234'), People.mainId);
    await People.setCardUser('a1', '1234', ana.id);
    expect(People.userOfCard('a1', '1234'), ana.id);
    expect(People.userOfCard('a1', '9999'), People.mainId);
    expect(People.userOfCard('a1', null), People.mainId);
  });

  test('removing a person gives her accounts back', () async {
    await People.setConnectionOwner('c2', ana.id);
    await People.setCardUser('a1', '1234', ana.id);
    await People.remove(ana.id);
    expect(People.ownerOfAccount('a3'), People.mainId);
    expect(People.userOfCard('a1', '1234'), People.mainId);
    expect(People.all.map((p) => p.id), [People.mainId]);
    expect(() => People.remove(People.mainId), throwsStateError);
  });

  test('is new until it has an owner', () async {
    expect(People.isNew('c1'), isTrue);
    await People.setConnectionOwner('c1', People.mainId);
    expect(People.isNew('c1'), isFalse);
    expect(People.isNew('c3'), isFalse);
  });

  test('people list never empty, names editable', () async {
    expect(People.all.first.id, People.mainId);
    expect(People.all.first.name, 'Eu');
    await People.rename(ana.id, 'Ana Lima');
    expect(People.nameOf(ana.id), 'Ana Lima');
    expect(ana.id, startsWith('p-'));
  });

  test('connection json', () {
    final c = DinzoConnection.fromJson({
      'id': 'c9',
      'connector_name': null,
      'status': 'LOGIN_ERROR',
      'accounts': [
        {'id': 'a1', 'title': 'X', 'type': 'BANK'},
      ],
    });
    expect(c.accountIds, ['a1']);
    expect(c.connectorName, isNull);
    expect(DinzoConnection.fromJson(c.toJson()).accountIds, ['a1']);
  });

  test('card finals come with the account', () {
    final card = DinzoAccount.fromJson({
      'id': 'k1',
      'type': 'CREDIT',
      'title': 'Cartão',
      'card_finals': ['1234', '5678'],
    });
    expect(card.cardFinals, ['1234', '5678']);
    expect(
      DinzoAccount.fromJson({'id': 'b', 'type': 'BANK', 'title': 'C'})
          .cardFinals,
      isEmpty,
    );
  });

  test('pessoas is portable, the lock and the view are not', () async {
    await Spaces.setHere([ana.id]);
    await ServiceConfig.sharedPreferences!.setString(
      PreferencesKeys.personView,
      ana.id,
    );
    final exported = PreferencesBackupService.exportPreferences(
      ServiceConfig.sharedPreferences!,
    );
    expect(exported.containsKey(PreferencesKeys.people), isTrue);
    expect(jsonEncode(exported), isNot(contains(PreferencesKeys.personView)));
    expect(exported.containsKey(PreferencesKeys.installationPerson), isFalse);
  });
}
