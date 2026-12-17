// Each one edits only her own space: another person's, and everyone
// together, are only to look at.
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<void> showing(String space, {String? view}) async {
    SharedPreferences.setMockInitialValues({
      PreferencesKeys.spacesHere: ['eu', 'p-ana'],
      PreferencesKeys.activeSpace: space,
      if (view != null) PreferencesKeys.personView: view,
    });
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
  }

  test('my own space is mine to edit', () async {
    await showing('eu');
    expect(Spaces.viewOnly, isFalse);
  });

  test("another person's space is only to look at", () async {
    await showing('p-ana');
    expect(Spaces.viewOnly, isTrue);
    // Work done in my own space while hers is on screen still writes.
    expect(Spaces.runInSpaceSync('eu', () => Spaces.viewOnly), isFalse);
  });

  test('everyone together is only to look at', () async {
    await showing('eu', view: 'juntos');
    expect(Spaces.viewOnly, isTrue);
  });
}
