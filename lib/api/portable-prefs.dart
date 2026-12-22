import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/people/spaces.dart';

/// The preferences that go with the person, not the device (people,
/// companies, banks of the day, Dinzo settings…): the home space's
/// `space_prefs`, whatever space the screens show (a yes/no as
/// `"true"`/`"false"`).
class PortablePrefs {
  PortablePrefs._();

  static String? getString(String key) =>
      Spaces.runInSpaceSync(Spaces.home, () => SpacePrefs.getString(key));

  static Future<void> setString(String key, String? value) =>
      Spaces.runInSpace(Spaces.home, () => SpacePrefs.setString(key, value));

  /// The family's, the same to everyone: in [Spaces.global].
  static String? getShared(String key) =>
      Spaces.runInSpaceSync(Spaces.global, () => SpacePrefs.getString(key));

  static Future<void> setShared(String key, String? value) =>
      Spaces.runInSpace(Spaces.global, () => SpacePrefs.setString(key, value));

  static bool? getBool(String key) => switch (getString(key)) {
    'true' => true,
    'false' => false,
    _ => null,
  };

  static Future<void> setBool(String key, bool value) =>
      setString(key, '$value');
}
