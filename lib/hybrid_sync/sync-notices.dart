import 'dart:async';
import 'dart:convert';

import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/logger.dart';
import 'package:aupp/services/secrets.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// While the app is open, one WebSocket per space to the server's notices:
/// when another device sends, the server tells at once and the data is
/// fetched now ([HybridSync.noticeFromServer]), not at the next check.
/// A dropped connection comes back by itself, and checks for what it may
/// have missed meanwhile.
class SyncNotices {
  static final _logger = Logger.withClass(SyncNotices);

  static final Map<String, WebSocketChannel> _open = {};
  static final Map<String, Timer> _retry = {};
  static final Map<String, int> _failures = {};
  static Timer? _ping;
  static bool _on = false;

  /// Connects every space of this device not connected yet, and drops the
  /// ones it no longer has. Nothing without a server.
  static void start() {
    _on = true;
    final spaces = HybridSync.server == null ? const <String>[] : Spaces.here;
    for (final space in _open.keys.toList()) {
      if (!spaces.contains(space)) _close(space);
    }
    for (final space in spaces) {
      if (!_open.containsKey(space) && !_retry.containsKey(space)) {
        _connect(space);
      }
    }
    _ping ??= Timer.periodic(const Duration(seconds: 45), (_) {
      for (final channel in _open.values) {
        channel.sink.add('ping');
      }
    });
  }

  /// The app went away (in the background on the phone): all closed.
  static void stop() {
    _on = false;
    _ping?.cancel();
    _ping = null;
    for (final timer in _retry.values) {
      timer.cancel();
    }
    _retry.clear();
    for (final space in _open.keys.toList()) {
      _close(space);
    }
  }

  static void _close(String space) {
    _open.remove(space)?.sink.close();
  }

  static Future<void> _connect(String space) async {
    final server = HybridSync.server;
    final token = Secrets.cached(Secrets.syncToken);
    if (server == null || token == null) return;
    final base = Uri.parse(server);
    final uri = base.replace(
      scheme: base.scheme == 'http' ? 'ws' : 'wss',
      path: '/v1/s/$space/avisos',
    );
    final WebSocketChannel channel;
    try {
      channel = WebSocketChannel.connect(uri, protocols: ['aupp', token]);
      await channel.ready;
    } catch (e) {
      _logger.warning('Avisos de $space: sem conexão ($e)');
      _again(space);
      return;
    }
    if (!_on) {
      channel.sink.close();
      return;
    }
    _open[space] = channel;
    final wasDown = _failures.remove(space) != null;
    // Back after a drop: what was sent meanwhile was not heard.
    if (wasDown) unawaited(HybridSync.check());
    channel.stream.listen(
      (message) {
        if (message is! String || message == 'pong') return;
        try {
          final notice = jsonDecode(message) as Map<String, dynamic>;
          HybridSync.noticeFromServer(
            space,
            notice['name'] as String,
            notice['etag'] as String,
          );
        } catch (e) {
          _logger.warning('Aviso ilegível: $e');
        }
      },
      onDone: () => _dropped(space, channel),
      onError: (Object e) => _dropped(space, channel),
      cancelOnError: true,
    );
  }

  static void _dropped(String space, WebSocketChannel channel) {
    if (_open[space] != channel) return;
    _open.remove(space);
    _again(space);
  }

  /// Tries again in 2 s, then 5, 15, 30 (and every 30 after).
  static void _again(String space) {
    if (!_on) return;
    final failures = (_failures[space] ?? 0) + 1;
    _failures[space] = failures;
    const waits = [2, 5, 15, 30];
    final wait = waits[(failures - 1).clamp(0, waits.length - 1)];
    _retry[space]?.cancel();
    _retry[space] = Timer(Duration(seconds: wait), () {
      _retry.remove(space);
      if (_on) _connect(space);
    });
  }
}
