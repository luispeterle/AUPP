import 'dart:async';

import 'package:aupp/api/api-client.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/logger.dart';
import 'package:flutter/foundation.dart';

/// The home server's work for the screens: the last news of the space on
/// screen ([status]), and asking it to sync the Dinzo now.
class ApiTrabalhos {
  ApiTrabalhos._();

  static final _logger = Logger.withClass(ApiTrabalhos);

  static final status = ValueNotifier<ApiJob?>(null);
  static StreamSubscription<ApiJob>? _listening;

  static void _listen() {
    _listening ??= ApiClient.jobs.listen((job) {
      if (job.space == Spaces.active) status.value = job;
    });
  }

  /// Asks the server for a Dinzo sync ([full]: everything it has, as on the
  /// 1st). It answers when done; the screens follow [status].
  static void runDinzo(String space, {bool full = false}) {
    _listen();
    final name = full ? 'dinzo_completa' : 'dinzo_rapida';
    status.value = ApiJob(
      space,
      name,
      ApiJobState.running,
      'Sincronizando com a Dinzo…',
    );
    final client = ApiClient.instance;
    if (client == null) return;
    unawaited(
      client
          .call(space, 'trabalho.dinzo', {'modo': full ? 'completa' : 'rapida'})
          .then(
            (r) {
              final text = r is Map ? r['resumo'] as String? ?? '' : '';
              status.value = ApiJob(space, name, ApiJobState.done, text);
            },
            onError: (Object e) {
              // A long sync outlasts the call's wait: the notice says when it ends.
              if (e is ApiUnavailable) return;
              _logger.warning('Dinzo pelo servidor: $e');
              status.value = ApiJob(space, name, ApiJobState.failed, '$e');
            },
          ),
    );
  }

  static void start() => _listen();
}
