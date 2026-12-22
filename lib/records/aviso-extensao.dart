import 'package:aupp/services/sync-extensions.dart';
import 'package:flutter/material.dart';

/// Tapping an extension's pill on the Extrato: what happened there. The warning goes with "OK" or after the review.
Future<void> abrirAvisoExtensao(BuildContext context, SyncExtension e) async {
  final s = e.status.value;
  if (s == null) return;
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(e.name),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(s.message),
            for (final d in s.details)
              Text(d, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('OK'),
        ),
      ],
    ),
  );
  if (ok == true) e.clearStatus();
}
