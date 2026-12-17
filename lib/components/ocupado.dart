import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Runs a tap's call to the server with the screen locked: no second tap, no
/// back, and only a small spinner in the corner, without darkening anything.
/// The lock is a layer on the root overlay, not a route: a `Navigator.pop`
/// inside the action closes the page as before, and the focus (an open
/// keyboard) stays where it was. Dialogs go before or after [rodar], never
/// inside: they would open under the lock. A second [rodar] while one runs
/// does nothing and returns null; called from inside the action, it just
/// runs.
class Ocupado {
  static bool _rodando = false;
  static int _vez = 0;
  static final _dentro = Object();

  /// Whether an action is running and the screen is locked.
  static bool get rodando => _rodando;

  /// [acao]'s result, or null when another action was already running. An
  /// error from [acao] closes the lock and goes to the caller.
  static Future<T?> rodar<T>(
    BuildContext context,
    Future<T> Function() acao,
  ) async {
    if (Zone.current[_dentro] == true) return acao();
    if (_rodando) return null;
    // Looked up first: a closed page throws here, before the lock is on.
    final overlay = Overlay.of(context, rootOverlay: true);
    final rota = ModalRoute.of(context);
    _rodando = true;
    final vez = ++_vez;
    final trava = _Trava();
    rota?.registerPopEntry(trava);
    late final OverlayEntry camada;
    var solto = false;
    void soltar() {
      if (solto) return;
      solto = true;
      if (vez == _vez) _rodando = false;
      if (rota != null && rota.isActive) rota.unregisterPopEntry(trava);
      camada.remove();
      camada.dispose();
    }

    camada = OverlayEntry(builder: (_) => _Carregando(liberar: soltar));
    overlay.insert(camada);
    try {
      await WidgetsBinding.instance.endOfFrame;
      return await runZoned(acao, zoneValues: {_dentro: true});
    } finally {
      soltar();
    }
  }
}

/// Holds the page's back (button, gesture, browser) while the lock is on.
class _Trava extends PopEntry<Object?> {
  @override
  final ValueListenable<bool> canPopNotifier = ValueNotifier(false);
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
    return Material(
      type: MaterialType.transparency,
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
    );
  }
}
