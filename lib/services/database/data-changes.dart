import 'dart:async';

import 'package:aupp/people/spaces.dart';
import 'package:flutter/foundation.dart';

/// Says to the screens that the data changed: a write here that the home
/// server's notice ([ApiClient.changes]) has not brought yet.
class DataChanges {
  DataChanges._();

  static final ValueNotifier<int> notifier = ValueNotifier(0);

  /// Whether a write now is in what the screens show: the space on view,
  /// or any when they show everyone together. Work in another space
  /// ([Spaces.runInSpace]) changes no screen.
  static bool get writeIsOnScreen =>
      Spaces.zone == null || Spaces.zone == Spaces.active || Spaces.together;

  /// Outside any space's zone, so nothing a screen starts (a reload, a
  /// timer) inherits the space of the write.
  static void notify() {
    if (!writeIsOnScreen) return;
    Zone.root.run(() => notifier.value++);
  }
}
