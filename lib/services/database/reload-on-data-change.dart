import 'dart:async';

import 'package:aupp/api/api-client.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:flutter/widgets.dart';

/// A screen that shows saved data loads it again whenever it changes: a
/// save here, a Dinzo or extension sync, another device's data arriving.
/// A burst of writes (a sync writes hundreds) reloads once.
mixin ReloadOnDataChange<T extends StatefulWidget> on State<T> {
  /// Loads again what the screen shows.
  FutureOr<void> reloadData();

  Timer? _reloadSoon;
  bool _reloading = false;
  StreamSubscription<ApiChange>? _api;

  /// A write: unless it is the screen's own load writing (a recount it
  /// keeps), which would load again forever.
  void _dataChanged() {
    if (_reloading) return;
    _schedule();
  }

  void _schedule() {
    _reloadSoon?.cancel();
    _reloadSoon = Timer(const Duration(milliseconds: 300), () async {
      if (!mounted) return;
      _reloading = true;
      try {
        await reloadData();
      } finally {
        _reloading = false;
      }
    });
  }

  @override
  void initState() {
    super.initState();
    SqliteDatabase.dataChangeNotifier.addListener(_dataChanged);
    // The home server says a write changed something (this device's too):
    // like a local write, never while the screen's own load runs.
    _api = ApiClient.changes.listen((_) => _dataChanged());
  }

  @override
  void dispose() {
    _reloadSoon?.cancel();
    _api?.cancel();
    SqliteDatabase.dataChangeNotifier.removeListener(_dataChanged);
    super.dispose();
  }
}
