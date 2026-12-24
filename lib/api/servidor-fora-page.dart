import 'dart:async';

import 'package:aupp/api/worker.dart';
import 'package:aupp/api/app-restart.dart';
import 'package:aupp/api/api-session.dart';
import 'package:aupp/api/extrato-dinzo-page.dart';
import 'package:aupp/api/status-servidores.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/material.dart';

/// The home server did not answer: close, or see the Dinzo's statement
/// through the Worker. Nothing else of the app works without it. When the
/// server comes back, the app starts again by itself.
class ServidorForaPage extends StatefulWidget {
  const ServidorForaPage({
    super.key,
    this.onClose = closeApp,
    this.onBack = restartApp,
    this.isOnline,
    this.every = const Duration(seconds: 15),
  });

  final Future<void> Function() onClose;
  final Future<void> Function() onBack;

  /// Whether the server answers again (by default [ApiSession.online]).
  final Future<bool> Function()? isOnline;
  final Duration every;

  static Route<void> route() => MaterialPageRoute(
    builder: (_) => const ServidorForaPage(),
    settings: const RouteSettings(name: '/fora'),
  );

  /// The Worker's login is there: the Dinzo can be seen through it.
  static bool get canConsult =>
      Secrets.cached(Secrets.workerToken) != null &&
      (ServiceConfig.sharedPreferences?.getString(Worker.serverKey) ?? '')
          .isNotEmpty;

  @override
  State<ServidorForaPage> createState() => _ServidorForaPageState();
}

class _ServidorForaPageState extends State<ServidorForaPage> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(widget.every, (_) => _check());
  }

  Future<void> _check() async {
    final server = ApiSession.server;
    final online =
        widget.isOnline ??
        (() async =>
            server != null && await ApiSession.online(Uri.parse(server)));
    if (await online()) {
      _timer?.cancel();
      await widget.onBack();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(
                    Icons.cloud_off,
                    size: 48,
                    color: theme.colorScheme.error,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Servidor fora do ar',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleLarge,
                  ),
                  const SizedBox(height: 24),
                  if (ServidorForaPage.canConsult) ...[
                    FilledButton.icon(
                      icon: const Icon(Icons.receipt_long),
                      label: const Text('Consultar extrato'),
                      onPressed: () =>
                          Navigator.of(context).push(ExtratoDinzoPage.route()),
                    ),
                    const SizedBox(height: 12),
                  ],
                  OutlinedButton.icon(
                    icon: const Icon(Icons.network_check),
                    label: const Text('Status'),
                    onPressed: () => mostrarStatusServidores(context),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: widget.onClose,
                    child: const Text('Fechar'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
