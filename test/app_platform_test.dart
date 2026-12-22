// The platform as the code sees it.
import 'dart:io';

import 'package:aupp/services/app-platform.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('outside the browser it is the real platform', () {
    expect(AppPlatform.isWeb, isFalse);
    expect(AppPlatform.isLinux, Platform.isLinux);
    expect(AppPlatform.isAndroid, Platform.isAndroid);
    expect(
      AppPlatform.isDesktop,
      Platform.isLinux || Platform.isWindows || Platform.isMacOS,
    );
  });
}
