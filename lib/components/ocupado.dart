import 'dart:async';

import 'package:flutter/material.dart';

/// Runs a tap's call to the server with the screen locked: no second tap, no
/// back, no keys, and only a small spinner in the corner, without darkening
/// anything. A second [rodar] while one runs does nothing and returns null.
class Ocupado {
  static bool _rodando = false;
  static int _vez = 0;

  /// Whether an action is running and the screen is locked.
  static bool get rodando => _rodando;

  /// [acao]'s result, or null when another action was already running. An
  /// error from [acao] closes the lock and goes to the caller.
  static Future<T?> rodar<T>(
    BuildContext context,
    Future<T> Function() acao,
  ) async {
    if (_rodando) return null;
    _rodando = true;
    final vez = ++_vez;
    final nav = Navigator.of(context, rootNavigator: true);
    late final RawDialogRoute<void> rota;
    void soltar() {
      if (vez == _vez) _rodando = false;
      if (rota.isActive) nav.removeRoute(rota);
    }

    rota = RawDialogRoute<void>(
      barrierColor: Colors.transparent,
      barrierDismissible: false,
      transitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => _Carregando(liberar: soltar),
    );
    unawaited(nav.push(rota));
    try {
      await WidgetsBinding.instance.endOfFrame;
      return await acao();
    } finally {
      soltar();
    }
  }
}

class _Carregando extends StatefulWidget {
  const _Carregando({required this.liberar});

  final VoidCallback liberar;

  @override
  State<_Carregando> createState() => _CarregandoState();
}

class _CarregandoState extends State<_Carregando> {
  late final Timer _demora;
  var _liberavel = false;

  @override
  void initState() {
    super.initState();
    _demora = Timer(
      const Duration(seconds: 15),
      () => setState(() => _liberavel = true),
    );
  }

  @override
  void dispose() {
    _demora.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cores = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, _) => KeyEventResult.handled,
        child: Stack(
          children: [
            const Positioned.fill(child: AbsorbPointer()),
            SafeArea(
              child: Align(
                alignment: Alignment.topRight,
                child: Container(
                  margin: const EdgeInsets.all(12),
                  width: 36,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: cores.surface.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: cores.primary,
                    ),
                  ),
                ),
              ),
            ),
            if (_liberavel)
              SafeArea(
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: TextButton(
                      onPressed: widget.liberar,
                      child: const Text('Liberar'),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
