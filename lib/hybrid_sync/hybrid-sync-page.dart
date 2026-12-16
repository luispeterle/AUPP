import 'package:aupp/services/app-platform.dart';
import 'package:aupp/hybrid_sync/login-page.dart';
import 'package:aupp/services/relay-client.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/dinzo/dinzo-settings-page.dart';
import 'package:aupp/investments/brapi-api.dart';
import 'package:flutter/material.dart';
import 'package:aupp/hybrid_sync/change-log-page.dart';
import 'package:aupp/hybrid_sync/hybrid-sync-core.dart';
import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/services/backup-directory-service.dart';

/// Another device has data to replace this one's: one of them wins, and the
/// other stays as `.old`.
Future<void> showHybridConflictDialog(
  BuildContext context,
  SnapshotHeader remote, {
  bool bothChanged = true,
}) async {
  final useRemote = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(
        bothChanged ? 'Mudanças nos dois aparelhos' : 'Dados mais novos',
      ),
      content: Text(
        '${bothChanged ? 'Este aparelho e ${HybridSync.describe(remote)} '
                  'mudaram os dados e não dá para juntar os dois.' : '${HybridSync.describe(remote)} enviou dados mais novos que os deste '
                  'aparelho.'} Escolha qual fica.\n\n'
        'Usar de ${remote.device}: os dados daqui ficam guardados como .old '
        'neste aparelho.\n'
        'Manter os daqui: os de ${remote.device} ficam guardados como .old na '
        'pasta, e os daqui vão para lá.\n\n'
        'Dá para voltar em "Servidor e integrações". Lançamentos dos syncs '
        'automáticos voltam na próxima sincronização.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Decidir depois'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Manter os daqui'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text('Usar de ${remote.device}'),
        ),
      ],
    ),
  );
  if (useRemote == true) {
    await HybridSync.useRemote();
  } else if (useRemote == false) {
    await HybridSync.keepLocal();
  }
}

/// Ajustes → Servidor e integrações.
class HybridSyncPage extends StatefulWidget {
  const HybridSyncPage({super.key});

  @override
  State<HybridSyncPage> createState() => _HybridSyncPageState();
}

class _HybridSyncPageState extends State<HybridSyncPage> {
  final _password = TextEditingController();

  /// Through the sync server (else the folder).
  bool _cloud = false;
  String? _path;
  String? _uri;
  String? _error;
  bool _busy = false;
  bool _showPassword = false;

  @override
  void initState() {
    super.initState();
    _path = HybridSync.folderPath;
    _uri = HybridSync.folderUri;
    _password.text = HybridSync.password ?? '';
    _cloud =
        AppPlatform.isWeb ||
        HybridSync.server != null ||
        (_path == null && HybridSync.builtInServer.isNotEmpty);
    if (HybridSync.enabled) HybridSync.check();
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _pickFolder() async {
    final pick = await BackupDirectoryService.pickDirectory(
      initialFolder: 'Syncthing/AUPP',
    );
    if (!mounted) return;
    setState(() {
      switch (pick.outcome) {
        case BackupDirectoryPickOutcome.success:
          _path = pick.path;
          _uri = pick.uri;
          _error = null;
        case BackupDirectoryPickOutcome.notWritable:
          _error = 'O app não consegue gravar nessa pasta.';
        case BackupDirectoryPickOutcome.cancelled:
          break;
      }
    });
  }

  Future<void> _save() async {
    if (_path == null) {
      setState(() => _error = 'Escolha a pasta.');
      return;
    }
    if (_password.text.length < 8) {
      setState(() => _error = 'Use uma senha com pelo menos 8 caracteres.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await HybridSync.configure(
      path: _path!,
      uri: _uri,
      newPassword: _password.text,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
    final remote = HybridSync.conflict.value;
    if (error == null && remote != null) {
      await showHybridConflictDialog(context, remote);
    }
  }

  Future<void> _logout() async {
    setState(() => _busy = true);
    final question = await HybridSync.logout();
    if (question != null && mounted) {
      final go = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Sair'),
          content: Text(question),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Ficar'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Sair mesmo assim'),
            ),
          ],
        ),
      );
      if (go == true) await HybridSync.logout(force: true);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _password.clear();
      _error = null;
    });
  }

  Future<void> _disable() async {
    await HybridSync.disable();
    if (!mounted) return;
    setState(() {
      _path = null;
      _uri = null;
      _password.clear();
      _error = null;
    });
  }

  /// A section's title, in the theme's accent.
  Widget _section(BuildContext context, String title) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
    child: Text(
      title,
      style: Theme.of(context).textTheme.titleSmall?.copyWith(
        color: Theme.of(context).colorScheme.primary,
        fontWeight: FontWeight.w600,
      ),
    ),
  );

  /// Who is connected, and to where.
  Widget _account(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: theme.colorScheme.primaryContainer,
          child: Icon(
            Icons.cloud_done_outlined,
            color: theme.colorScheme.onPrimaryContainer,
          ),
        ),
        title: Text(HybridSync.user ?? 'Conectado com token'),
        subtitle: Text(Uri.tryParse(HybridSync.server ?? '')?.host ?? ''),
        trailing: TextButton(
          onPressed: _busy ? null : _logout,
          child: const Text('Sair'),
        ),
      ),
    );
  }

  /// This device's data not on the server yet: sent only when asked, then
  /// the old folder copy can go.
  Widget _upload(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(top: 12),
      color: theme.colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.cloud_upload_outlined, color: theme.colorScheme.onSecondaryContainer),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Os dados deste aparelho ainda não estão no servidor',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _busy ? null : _sendLocal,
              icon: const Icon(Icons.upload),
              label: const Text('Enviar para o servidor'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _sendLocal() async {
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Enviar para o servidor'),
        content: const Text(
          'Os dados deste aparelho passam a ser os do servidor, '
          'para os outros aparelhos e o navegador.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Enviar'),
          ),
        ],
      ),
    );
    if (go != true || !mounted) return;
    setState(() => _busy = true);
    final error = await HybridSync.uploadLocal();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
    if (error != null || HybridSync.folderPath == null && HybridSync.folderUri == null) {
      return;
    }
    final retire = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Enviado'),
        content: const Text(
          'Apagar a cópia antiga da pasta (Syncthing)? Assim ela não volta a '
          'ser usada sem querer. Os dados deste aparelho continuam.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Manter'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Apagar'),
          ),
        ],
      ),
    );
    if (retire == true) await HybridSync.retireFolder();
    if (mounted) setState(() => _path = HybridSync.folderPath);
  }

  /// The folder (local mode): optional, synced by Syncthing.
  List<Widget> _manualForm(BuildContext context) {
    final theme = Theme.of(context);
    return [
      ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.folder_outlined),
          title: const Text('Pasta'),
          subtitle: Text(_path ?? 'Nenhuma: os dados ficam só aqui'),
          trailing: const Icon(Icons.chevron_right),
          onTap: _busy ? null : _pickFolder,
        ),
      if (_path != null) ...[
        const SizedBox(height: 8),
        TextField(
          controller: _password,
          obscureText: !_showPassword,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: 'Senha do arquivo',
            helperText: 'Sem ela ninguém abre o arquivo, nem você.',
            border: const OutlineInputBorder(),
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: Icon(
                    _showPassword ? Icons.visibility_off : Icons.visibility,
                  ),
                  onPressed: () =>
                      setState(() => _showPassword = !_showPassword),
                ),
              ],
            ),
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
        ],
        const SizedBox(height: 12),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: _busy
              ? const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(HybridSync.enabled ? 'Salvar e sincronizar' : 'Ativar'),
        ),
        if (HybridSync.enabled)
          TextButton(
            onPressed: _busy ? null : _disable,
            child: const Text('Desativar neste aparelho'),
          ),
      ],
    ];
  }

  /// The Dinzo and the quotes: their keys on the server or on this device.
  Widget _integrations(BuildContext context) {
    final theme = Theme.of(context);
    final missing = !RelayClient.relaying &&
        (DinzoSyncService.apiKey == null || BrapiApi.key == null);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        missing ? Icons.key_off_outlined : Icons.hub_outlined,
        color: missing ? theme.colorScheme.error : null,
      ),
      title: const Text('Dinzo e cotações'),
      subtitle: Text(
        RelayClient.relaying
            ? 'Chaves no servidor'
            : DinzoSyncService.apiKey == null
            ? 'Falta a chave da Dinzo'
            : BrapiApi.key == null
            ? 'Falta a chave da brapi.dev'
            : 'Chaves neste aparelho',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () async {
        await Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const DinzoSettingsPage()),
        );
        if (mounted) setState(() {});
      },
    );
  }

  bool _checking = false;

  /// The monthly check, now: every piece again from the server, compared
  /// with this device's data.
  Future<void> _checkAll() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _checking = true);
    try {
      final found = await HybridSync.monthlyCheck(force: true);
      messenger.showSnackBar(SnackBar(
        content: Text(
          found.isEmpty
              ? 'Igual ao servidor'
              : '${found.length} ${found.length == 1 ? 'diferença' : 'diferenças'}: veja o Histórico',
        ),
      ));
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final login = _cloud;
    return Scaffold(
      appBar: AppBar(title: const Text('Servidor e integrações')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          // The browser has no folder: only the server.
          if (!AppPlatform.isWeb)
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(
                  value: true,
                  label: Text('Self-hosted'),
                  icon: Icon(Icons.cloud_outlined),
                ),
                ButtonSegment(
                  value: false,
                  label: Text('Local'),
                  icon: Icon(Icons.phone_android_outlined),
                ),
              ],
              selected: {_cloud},
              onSelectionChanged: _busy
                  ? null
                  : (v) => setState(() {
                      _cloud = v.single;
                      _error = null;
                    }),
            ),
          _section(context, _cloud ? 'Conta' : 'Pasta sincronizada'),
          if (login) ...[
            if (HybridSync.signedIn) ...[
              _account(context),
              if (HybridSync.awaitingUpload.isNotEmpty) _upload(context),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ],
            ] else
              LoginForm(onDone: () => setState(() {})),
          ] else
            ..._manualForm(context),
          if (HybridSync.enabled || HybridSync.lastEvent.value != null) ...[
            _section(context, 'Sincronização'),
            if (HybridSync.enabled)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: _checking
                    ? const SizedBox.square(
                        dimension: 24,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.fact_check_outlined),
                title: const Text('Conferir tudo agora'),
                subtitle: Text(
                  HybridSync.lastCheck() == null
                      ? 'Baixa tudo do servidor e compara com este aparelho'
                      : 'Última conferência: ${HybridSync.lastCheck()}',
                ),
                onTap: _checking ? null : _checkAll,
              ),
            ValueListenableBuilder<String?>(
              valueListenable: HybridSync.lastEvent,
              builder: (context, event, _) => event == null
                  ? const SizedBox.shrink()
                  : ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.sync),
                      title: const Text('Último evento'),
                      subtitle: Text(event),
                    ),
            ),
            ValueListenableBuilder<SnapshotHeader?>(
              valueListenable: HybridSync.incoming,
              builder: (context, remote, _) => remote == null
                  ? const SizedBox.shrink()
                  : ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.sync_problem),
                      title: const Text('Dados mais novos'),
                      subtitle: Text(HybridSync.describe(remote)),
                      onTap: () => showHybridConflictDialog(
                        context,
                        remote,
                        bothChanged: false,
                      ),
                    ),
            ),
            ValueListenableBuilder<SnapshotHeader?>(
              valueListenable: HybridSync.conflict,
              builder: (context, remote, _) => remote == null
                  ? const SizedBox.shrink()
                  : ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        Icons.warning_amber,
                        color: theme.colorScheme.error,
                      ),
                      title: const Text('Mudanças nos dois aparelhos'),
                      subtitle: Text(HybridSync.describe(remote)),
                      onTap: () => showHybridConflictDialog(context, remote),
                    ),
            ),
            if (HybridSync.enabled)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.restore),
                title: const Text('Backups diários'),
                subtitle: const Text('90 dias; os 10 últimos ficam sempre'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => showDialog<void>(
                  context: context,
                  builder: (_) => const _BackupsDialog(),
                ),
              ),
            if (HybridSync.enabled) const _OldVersions(),
          ],
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.manage_history),
            title: const Text('Histórico de alterações'),
            subtitle: const Text('O que foi mudado à mão, em cada aparelho'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ChangeLogPage()),
            ),
          ),
          _section(context, 'Integrações'),
          _integrations(context),
        ],
      ),
    );
  }
}

/// What lost the last choice between devices, to go back to it.
class _OldVersions extends StatelessWidget {
  const _OldVersions();

  Future<void> _confirm(
    BuildContext context,
    String title,
    Future<void> Function() restore,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: const Text(
          'Os dados deste aparelho viram .old e o app reinicia. Depois essa '
          'versão vai também para os outros aparelhos.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Voltar'),
          ),
        ],
      ),
    );
    if (confirmed == true) await restore();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<(DateTime?, bool)>(
      future: (() async => (
        await HybridSync.oldDataDate(),
        await HybridSync.hasRemoteOld(),
      ))(),
      builder: (context, snapshot) {
        final (local, remote) = snapshot.data ?? (null, false);
        return Column(
          children: [
            if (local != null)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.undo),
                title: const Text('Voltar para a versão anterior deste aparelho'),
                subtitle: Text('.old de ${HybridSync.clockText(local)}'),
                onTap: () => _confirm(
                  context,
                  'Voltar para a versão anterior?',
                  HybridSync.restoreOld,
                ),
              ),
            if (remote)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.undo),
                title: const Text('Voltar para a versão substituída na pasta'),
                subtitle: const Text(HybridSync.remoteOldName),
                onTap: () => _confirm(
                  context,
                  'Voltar para a versão da pasta?',
                  HybridSync.restoreRemoteOld,
                ),
              ),
          ],
        );
      },
    );
  }
}

class _BackupsDialog extends StatelessWidget {
  const _BackupsDialog();

  static String _day(DateTime day) =>
      '${day.day.toString().padLeft(2, '0')}/'
      '${day.month.toString().padLeft(2, '0')}/${day.year}';

  Future<void> _restore(BuildContext context, DailyBackup backup) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Restaurar ${_day(backup.day)}?'),
        content: const Text(
          'Os dados deste aparelho são substituídos pelos desse backup, e o '
          'app reinicia. Os dados atuais ficam guardados como .old neste '
          'aparelho. Depois o backup vai também para os outros aparelhos.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Restaurar'),
          ),
        ],
      ),
    );
    if (confirmed == true) await HybridSync.restoreBackup(backup);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Backups diários'),
      contentPadding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
      content: SizedBox(
        width: 420,
        height: 420,
        child: FutureBuilder<List<DailyBackup>>(
          future: HybridSync.listBackups(),
          builder: (context, snapshot) {
            final backups = snapshot.data;
            if (backups == null) {
              return Center(
                child: snapshot.hasError
                    ? const Text('Não consegui ler a pasta.')
                    : const CircularProgressIndicator(),
              );
            }
            if (backups.isEmpty) {
              return const Center(child: Text('Nenhum backup ainda.'));
            }
            return ListView.builder(
              itemCount: backups.length,
              itemBuilder: (context, index) {
                final backup = backups[index];
                return ListTile(
                  leading: const Icon(Icons.history),
                  title: Text(_day(backup.day)),
                  subtitle: Text(backup.device),
                  onTap: () => _restore(context, backup),
                );
              },
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Fechar'),
        ),
      ],
    );
  }
}
