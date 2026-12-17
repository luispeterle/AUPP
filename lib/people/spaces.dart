import 'dart:async';

import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';

import 'people.dart';

/// One database per person ("space"). This install holds some of them
/// ([here]); the screens show one ([active]); a piece of work can run on
/// another without changing the screens ([runInSpace]), and everything that
/// reads [ServiceConfig.database] inside it uses that space's database.
class Spaces {
  Spaces._();

  static const _zoneKey = #auppSpace;

  /// The home server's space of the whole family (who is who in the Dinzo,
  /// the family's lists): never one to show.
  static const global = 'global';

  /// The spaces of this install, the first one being its home. Without a
  /// list, the first person alone (an install from before the spaces).
  static List<String> get here {
    final saved = ServiceConfig.sharedPreferences?.getStringList(
      PreferencesKeys.spacesHere,
    );
    return saved == null || saved.isEmpty ? [People.mainId] : saved;
  }

  static Future<void> setHere(List<String> spaces) async {
    await ServiceConfig.sharedPreferences?.setStringList(
      PreferencesKeys.spacesHere,
      spaces,
    );
  }

  /// The install's own space: its database is the file of today.
  static String get home => here.first;

  /// The space the screens show; always one of [here].
  static String get active {
    final saved = ServiceConfig.sharedPreferences?.getString(
      PreferencesKeys.activeSpace,
    );
    return saved != null && here.contains(saved) ? saved : home;
  }

  static Future<void> setActive(String space) async {
    await ServiceConfig.sharedPreferences?.setString(
      PreferencesKeys.activeSpace,
      space,
    );
  }

  /// The view is everyone together ("Juntos"): the screens read every
  /// database and write none. Work in a space ([runInSpace]) always has its
  /// own database.
  /// Only to look at: the view of everyone together, or another person's
  /// space (each one edits only her own; the server refuses the rest).
  static bool get viewOnly => together || (zone == null && active != home);

  static bool get together =>
      zone == null &&
      here.length > 1 &&
      ServiceConfig.sharedPreferences?.getString(PreferencesKeys.personView) ==
          'juntos';

  /// The space of the work running now: [runInSpace]'s, else [active].
  static String get current => zone ?? active;

  /// The space [runInSpace] set for the work running now, if any.
  static String? get zone => Zone.current[_zoneKey] as String?;

  /// Runs [body] with [space] as the current space.
  static Future<T> runInSpace<T>(String space, Future<T> Function() body) =>
      runZoned(body, zoneValues: {_zoneKey: space});

  /// [runInSpace] for work that does not wait (a read from a cache).
  static T runInSpaceSync<T>(String space, T Function() body) =>
      runZoned(body, zoneValues: {_zoneKey: space});

  /// The database file of [space].
  static String fileOf(String space) =>
      space == home ? 'movements.db' : 'movements-$space.db';
}
