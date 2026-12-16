import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;

/// The platform the app runs on, safe to ask in the browser (where
/// `Platform` from dart:io throws). Use this, never `Platform.isX`.
class AppPlatform {
  AppPlatform._();

  /// Tests of what the browser shows set this.
  static bool? webForTesting;

  static bool get isWeb => webForTesting ?? kIsWeb;
  static bool get isAndroid => !isWeb && Platform.isAndroid;
  static bool get isIOS => !isWeb && Platform.isIOS;
  static bool get isLinux => !isWeb && Platform.isLinux;
  static bool get isWindows => !isWeb && Platform.isWindows;
  static bool get isMacOS => !isWeb && Platform.isMacOS;
  static bool get isDesktop => isLinux || isWindows || isMacOS;
}
