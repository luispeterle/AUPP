import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:aupp/people/spaces.dart';
import 'package:aupp/demo/demo-mode.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-taxes.dart';
import 'package:aupp/services/logger.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart';

/// Someone who shares the Dinzo subscription.
class Person {
  final String id;
  String name;

  Person(this.id, this.name);
}

/// The people sharing the Dinzo subscription and what is whose. A Dinzo
/// account belongs to whoever owns its connection (the connection says
/// nothing about it: the user marks it), unless the account itself was
/// marked (accounts with no connection). A card final can be marked as used
/// by someone else (an additional card).
///
/// Nothing marked is the first person's. This install can be locked to one
/// person: then it works with that person's things only, and that person is
/// the main one here ([mainPerson]: the owner of the wallets with no person).
class People {
  People._();

  static final _logger = Logger.withClass(People);

  /// Id of the first person, the one everything unmarked belongs to.
  static const mainId = 'eu';

  /// Tag of a purchase made by someone else on the owner's card (an
  /// additional card), shown as an icon ([KnownTag]).
  static const otherPersonTag = 'Outra pessoa';

  /// Raised when people or owners change, for the screens to reload.
  static final changes = ValueNotifier<int>(0);

  static Map<String, dynamic> _read() {
    final raw = ServiceConfig.sharedPreferences?.getString(
      PreferencesKeys.people,
    );
    if (raw == null) return {};
    try {
      final json = jsonDecode(raw);
      return json is Map<String, dynamic> ? json : {};
    } catch (e, st) {
      _logger.handle(e, st, 'Unreadable people preference');
      return {};
    }
  }

  static Future<void> _write(Map<String, dynamic> json) async {
    await ServiceConfig.sharedPreferences?.setString(
      PreferencesKeys.people,
      jsonEncode(json),
    );
    changes.value++;
  }

  static Map<String, String> _map(Map<String, dynamic> json, String key) => {
    for (final e in ((json[key] as Map?) ?? const {}).entries)
      if (e.value is String) '${e.key}': e.value as String,
  };

  /// Everyone, the first person first. Never empty.
  static List<Person> get all {
    final list = [
      for (final p in (_read()['pessoas'] as List?) ?? const [])
        if (p is Map && p['id'] is String && p['nome'] is String)
          Person(p['id'] as String, p['nome'] as String),
    ];
    if (!list.any((p) => p.id == mainId)) list.insert(0, Person(mainId, 'Eu'));
    return list;
  }

  static bool get several => all.length > 1;

  static String nameOf(String id) =>
      all.where((p) => p.id == id).firstOrNull?.name ?? id;

  static Future<void> _savePeople(
    Map<String, dynamic> json,
    List<Person> people,
  ) => _write({
    ...json,
    'pessoas': [
      for (final p in people) {'id': p.id, 'nome': p.name},
    ],
  });

  static Future<Person> add(String name) async {
    final random = Random.secure();
    final id =
        'p-${List.generate(8, (_) => random.nextInt(16).toRadixString(16)).join()}';
    final person = Person(id, name.trim());
    await _savePeople(_read(), [...all, person]);
    // On the owner's install, each person gets her own database.
    if (locked == null && !Spaces.here.contains(id)) {
      await Spaces.setHere([...Spaces.here, id]);
    }
    return person;
  }

  /// Makes sure [id] is someone, named [name] (a [PersonBuild]'s person).
  static Future<void> ensure(String id, String name) async {
    final people = all;
    final there = people.where((p) => p.id == id).firstOrNull;
    if (there?.name == name) return;
    if (there != null) {
      there.name = name;
    } else {
      people.add(Person(id, name));
    }
    await _savePeople(_read(), people);
  }

  static Future<void> rename(String id, String name) async {
    final people = all;
    for (final p in people) {
      if (p.id == id) p.name = name.trim();
    }
    await _savePeople(_read(), people);
  }

  /// Takes [id] out; what was marked as theirs goes back to the first
  /// person. The first person cannot be removed.
  static Future<void> remove(String id) async {
    if (id == mainId) throw StateError('A primeira pessoa não sai');
    final json = _read();
    for (final key in ['conexoes', 'contas', 'cartoes']) {
      json[key] = {
        for (final e in _map(json, key).entries)
          if (e.value != id) e.key: e.value,
      };
    }
    json['documentos'] = {
      for (final e in ((json['documentos'] as Map?) ?? const {}).entries)
        if (e.key != id) e.key: e.value,
    };
    if (locked == id) await lock(null);
    if (Spaces.here.contains(id)) {
      await Spaces.setHere([
        for (final s in Spaces.here)
          if (s != id) s,
      ]);
    }
    await _savePeople(json, [
      for (final p in all)
        if (p.id != id) p,
    ]);
  }

  /// The person this install is locked to, if any.
  static String? get locked => ServiceConfig.sharedPreferences?.getString(
    PreferencesKeys.installationPerson,
  );

  static Future<void> lock(String? personId) async {
    final prefs = ServiceConfig.sharedPreferences;
    if (personId == null) {
      await prefs?.remove(PreferencesKeys.installationPerson);
    } else {
      await prefs?.setString(PreferencesKeys.installationPerson, personId);
    }
    changes.value++;
  }

  /// The owner of the wallets with no person on this install.
  static String get mainPerson => Spaces.zone ?? locked ?? Spaces.active;

  static Future<void> _set(String key, String id, String personId) async {
    final json = _read();
    json[key] = {..._map(json, key), id: personId};
    await _write(json);
  }

  static Future<void> setConnectionOwner(
    String connectionId,
    String personId,
  ) => _set('conexoes', connectionId, personId);

  static Future<void> setAccountOwner(String accountId, String personId) =>
      _set('contas', accountId, personId);

  static Future<void> setCardUser(
    String accountId,
    String cardFinal,
    String personId,
  ) => _set('cartoes', '$accountId|$cardFinal', personId);

  /// The names and documents of [personId] as bank statements show them
  /// (who she is in a Pix between her own accounts). The main person's are
  /// the Dinzo config's ([DinzoConfig.selfIdentifiers]).
  static List<String> documentsOf(String personId) => [
    for (final d in ((_read()['documentos'] as Map?)?[personId] as List?) ??
        const [])
      if (d is String && d.trim().isNotEmpty) d,
  ];

  static Future<void> setDocuments(String personId, List<String> ids) async {
    final json = _read();
    json['documentos'] = {
      ...((json['documentos'] as Map?) ?? const {}),
      personId: [
        for (final d in ids)
          if (d.trim().isNotEmpty) d.trim(),
      ],
    };
    await _write(json);
  }

  /// Who owns the connection, when marked.
  static String? connectionOwner(String connectionId) =>
      _map(_read(), 'conexoes')[connectionId];

  /// Whose the account is: marked by hand, else its connection's owner,
  /// else the first person.
  static String ownerOfAccount(String? accountId) {
    final first = all.first.id;
    if (accountId == null) return first;
    final json = _read();
    final byHand = _map(json, 'contas')[accountId];
    if (byHand != null) return byHand;
    final owners = _map(json, 'conexoes');
    for (final c in ConnectionsCache.last) {
      if (c.accountIds.contains(accountId)) return owners[c.id] ?? first;
    }
    return first;
  }

  /// Whose a position is: its connection's owner, else the first person.
  static String ownerOfPosition(DinzoInvestment investment) {
    final first = all.first.id;
    final connection = investment.connectionId;
    if (connection == null) return first;
    return connectionOwner(connection) ?? first;
  }

  /// Who uses the card ending in [cardFinal] of [accountId]: marked, else
  /// the account's owner.
  static String userOfCard(String accountId, String? cardFinal) {
    if (cardFinal != null) {
      final marked = _map(_read(), 'cartoes')['$accountId|${cardFinal.trim()}'];
      if (marked != null) return marked;
    }
    return ownerOfAccount(accountId);
  }

  /// Whether some card final was marked as used by someone.
  static bool get anyCardUsers => _map(_read(), 'cartoes').isNotEmpty;

  /// A connection with accounts that nobody marked yet.
  static bool isNew(String connectionId) {
    final connection = ConnectionsCache.last
        .where((c) => c.id == connectionId)
        .firstOrNull;
    if (connection == null || connection.accountIds.isEmpty) return false;
    return connectionOwner(connectionId) == null;
  }
}

/// The Dinzo connections last read, kept on the device so whose each
/// account is can be told without the network.
class ConnectionsCache {
  ConnectionsCache._();

  static final _logger = Logger.withClass(ConnectionsCache);
  static const _fileName = 'dinzo_connections.json';

  static List<DinzoConnection> _last = const [];

  static List<DinzoConnection> get last => _last;

  /// Uses [connections] from now on, without saving them.
  static void use(List<DinzoConnection> connections) => _last = connections;

  static Future<File> _file() async =>
      File(join((await DemoMode.supportDirectory()).path, _fileName));

  static Future<List<DinzoConnection>> load() async {
    try {
      final file = await _file();
      if (!await file.exists()) return _last;
      return _last = [
        for (final c in jsonDecode(await file.readAsString()) as List)
          DinzoConnection.fromJson(c as Map<String, dynamic>),
      ];
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to read the connections cache');
      return _last;
    }
  }

  static Future<void> store(List<DinzoConnection> connections) async {
    _last = connections;
    try {
      final file = await _file();
      await file.writeAsString(
        jsonEncode([for (final c in connections) c.toJson()]),
      );
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to save the connections cache');
    }
  }
}
