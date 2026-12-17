import 'package:aupp/components/ocupado.dart';
import 'package:aupp/api/app-restart.dart';
import 'package:aupp/api/api-session.dart';
import 'package:flutter/material.dart';

import 'settings-item.dart';

/// "Servidor" in the settings: where the data is, and the way out
/// (the session goes; the next start asks for the login).
class IntegrationsItem extends StatelessWidget {
  const IntegrationsItem({super.key});

  Future<void> _leave(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sair do servidor?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Sair'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    if (!context.mounted) return;
    await Ocupado.rodar(context, ApiSession.logout);
    await restartApp();
  }

  @override
  Widget build(BuildContext context) {
    final server = ApiSession.server;
    return SettingsItem(
      icon: const Icon(Icons.dns_outlined, color: Colors.white),
      iconBackgroundColor: Colors.indigo.shade400,
      title: 'Servidor',
      subtitle: server == null ? 'Sem servidor' : Uri.parse(server).host,
      onPressed: () => _leave(context),
    );
  }
}
