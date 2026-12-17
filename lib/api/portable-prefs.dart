import 'package:aupp/api/api-client.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/service-config.dart';

/// The preferences that go with the person, not the device (people,
/// companies, banks of the day, Dinzo settings…). Without the home server,
/// the device's preferences as always; with it, the home space's
/// `space_prefs`, whatever space the screens show (a yes/no as
/// `"true"`/`"false"`).
class PortablePrefs {
  PortablePrefs._();

  static bool get _onServer => ApiClient.instance != null;

  static String? getString(String key) => _onServer
      ? Spaces.runInSpaceSync(Spaces.home, () => SpacePrefs.getString(key))
      : ServiceConfig.sharedPreferences?.getString(key);

  static Future<void> setString(String key, String? value) async {
    if (_onServer) {
      await Spaces.runInSpace(
        Spaces.home,
        () => SpacePrefs.setString(key, value),
      );
      return;
    }
    final prefs = ServiceConfig.sharedPreferences;
    if (value == null) {
      await prefs?.remove(key);
    } else {
      await prefs?.setString(key, value);
    }
  }

  /// The family's, the same to everyone: in the home server's
  /// [Spaces.global] when it has one, else as [getString].
  static String? getShared(String key) => SpacePrefs.hasGlobal
      ? Spaces.runInSpaceSync(Spaces.global, () => SpacePrefs.getString(key))
      : getString(key);

  static Future<void> setShared(String key, String? value) =>
      SpacePrefs.hasGlobal
      ? Spaces.runInSpace(
          Spaces.global,
          () => SpacePrefs.setString(key, value),
        )
      : setString(key, value);

  static bool? getBool(String key) {
    if (!_onServer) return ServiceConfig.sharedPreferences?.getBool(key);
    return switch (getString(key)) {
      'true' => true,
      'false' => false,
      _ => null,
    };
  }

  static Future<void> setBool(String key, bool value) async {
    if (_onServer) return setString(key, '$value');
    await ServiceConfig.sharedPreferences?.setBool(key, value);
  }
}
