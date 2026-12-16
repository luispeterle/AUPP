import 'dart:io';

import 'package:aupp/services/app-platform.dart';
import 'package:aupp/services/web/page-reload.dart';
import 'package:flutter/services.dart';

const _appChannel = MethodChannel('aupp/app');

/// Starts the app again: the page in the browser, the activity on Android,
/// a new process on the computer.
Future<void> restartApp() async {
  if (AppPlatform.isWeb) {
    reloadPage();
    return;
  }
  try {
    await _appChannel.invokeMethod<void>('restart');
  } catch (_) {
    await Process.start(
      Platform.resolvedExecutable,
      const [],
      mode: ProcessStartMode.detached,
    );
    exit(0);
  }
}

/// Leaves the app: the browser goes to Google; Android and the computer
/// close it.
Future<void> closeApp() async {
  if (AppPlatform.isWeb) {
    goToPage('https://www.google.com');
    return;
  }
  if (AppPlatform.isAndroid) {
    await SystemNavigator.pop();
    return;
  }
  exit(0);
}
