import 'package:aupp/api/api-trabalhos.dart';
import 'package:aupp/components/ocupado.dart';
import 'package:aupp/people/spaces.dart';
import 'package:flutter/material.dart';

/// Before anything that spends the Dinzo's requests: quick (false) or
/// complete (true); null when the sheet is dismissed, and nothing runs.
Future<bool?> perguntarSincronizar(BuildContext context) =>
    showModalBottomSheet<bool>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.bolt),
              title: const Text('Rápido'),
              onTap: () => Navigator.pop(context, false),
            ),
            ListTile(
              leading: const Icon(Icons.history),
              title: const Text('Completo'),
              onTap: () => Navigator.pop(context, true),
            ),
          ],
        ),
      ),
    );

/// Asks first: quick runs [rapido] with the screen locked; complete has the
/// server sync everything (history and investments) in the background.
Future<void> sincronizarPerguntando(
  BuildContext context, {
  required Future<void> Function() rapido,
}) async {
  final completo = await perguntarSincronizar(context);
  if (completo == null || !context.mounted) return;
  if (!completo) {
    await Ocupado.rodar(context, rapido);
    return;
  }
  ApiTrabalhos.runDinzo(Spaces.active, full: true);
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    const SnackBar(content: Text('O servidor está sincronizando tudo')),
  );
}
