import 'package:aupp/services/app-platform.dart';
import 'dart:io';
import 'package:aupp/hybrid_sync/sync-pairing.dart';
import 'package:aupp/components/code-scanner-page.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/hybrid_sync/sync-store.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/hybrid_sync/login-page.dart';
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
        'Dá para voltar em "Celular e computador". Lançamentos dos syncs '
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

/// Configurações → Celular e computador.
class HybridSyncPage extends StatefulWidget {
  const HybridSyncPage({super.key});

  @override
  State<HybridSyncPage> createState() => _HybridSyncPageState();
}

class _HybridSyncPageState extends State<HybridSyncPage> {
  final _password = TextEditingController();
  final _server = TextEditingController();
  final _token = TextEditingController();

  /// Through the sync server (else the folder).
  bool _cloud = false;

  /// The server with token and key typed by hand, instead of the login.
  bool _advanced = false;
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
    _server.text = HybridSync.server ?? HybridSync.builtInServer;
    _token.text = Secrets.cached(Secrets.syncToken) ?? '';
    _cloud =
        AppPlatform.isWeb ||
        HybridSync.server != null ||
        (_path == null && HybridSync.builtInServer.isNotEmpty);
    if (HybridSync.enabled) HybridSync.check();
  }

  @override
  void dispose() {
    _password.dispose();
    _server.dispose();
    _token.dispose();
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
    if (_cloud) return _saveServer();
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

  Future<void> _saveServer() async {
    if (_server.text.trim().isEmpty || _token.text.trim().isEmpty) {
      setState(() => _error = 'Preencha o endereço e o token.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = HybridSync.spacesChosen
        ? await HybridSync.configureServer(
            url: _server.text,
            token: _token.text,
            newPassword: _password.text,
          )
        : await _join();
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

  /// First sync of this install: which people it keeps (only once), and
  /// the key of each one.
  Future<String?> _join() async {
    final List<String> spaces;
    try {
      spaces = await HybridSync.serverSpaces(_server.text, _token.text);
    } on SyncDenied {
      return 'Servidor recusou o token.';
    } on IOException {
      return 'Sem conexão com o servidor.';
    } on FormatException {
      return 'Esse endereço não é do servidor do AUPP.';
    }
    if (spaces.isEmpty) return 'Esse token não dá acesso a nenhuma pessoa.';
    if (!mounted) return null;
    final chosen = spaces.length == 1 ? spaces : await _chooseSpaces(spaces);
    if (chosen == null || chosen.isEmpty) return null;
    final keys = <String, String>{};
    for (final space in chosen) {
      final key = space == chosen.first && _password.text.trim().isNotEmpty
          ? _password.text.trim()
          : await _askKey(_nameOf(space));
      if (key == null) return null;
      keys[space] = key;
    }
    return HybridSync.joinSpaces(url: _server.text, token: _token.text, keys: keys);
  }

  Future<void> _spaceKey(String space) async {
    final key = await _askKey(_nameOf(space));
    if (key == null || !mounted) return;
    setState(() => _busy = true);
    final error = await HybridSync.setSpaceKey(space, key);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  static String _nameOf(String space) {
    for (final p in People.all) {
      if (p.id == space) return p.name;
    }
    return space == People.mainId ? 'Eu' : space;
  }

  Future<List<String>?> _chooseSpaces(List<String> spaces) {
    final picked = <String>{...spaces};
    return showDialog<List<String>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: const Text('De quem é esta instalação'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final space in spaces)
                CheckboxListTile(
                  value: picked.contains(space),
                  title: Text(_nameOf(space)),
                  onChanged: (on) => setDialog(
                    () => on == true ? picked.add(space) : picked.remove(space),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: picked.isEmpty
                  ? null
                  : () => Navigator.pop(context, [
                      for (final s in spaces)
                        if (picked.contains(s)) s,
                    ]),
              child: const Text('Continuar'),
            ),
          ],
        ),
      ),
    );
  }

  Future<String?> _askKey(String name) {
    final field = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Chave de $name'),
        content: TextField(
          controller: field,
          autofocus: true,
          obscureText: true,
          decoration: InputDecoration(
            labelText: 'Chave',
            suffixIcon: AppPlatform.isAndroid
                ? IconButton(
                    icon: const Icon(Icons.qr_code_scanner),
                    tooltip: 'Ler QR',
                    onPressed: () async {
                      final text = await CodeScannerPage.scan(
                        context,
                        title: 'Chave de $name',
                      );
                      if (text == null) return;
                      field.text = SyncPairing.parse(text)?.key ?? text.trim();
                    },
                  )
                : null,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, field.text.trim()),
            child: const Text('Abrir'),
          ),
        ],
      ),
    );
  }

  /// Fills server, token and key from the QR the owner's screen shows.
  Future<void> _scanPairing() async {
    final text = await CodeScannerPage.scan(
      context,
      title: 'Ler o QR do servidor',
    );
    if (!mounted || text == null) return;
    final pairing = SyncPairing.parse(text);
    setState(() {
      if (pairing == null) {
        _error = 'Esse QR não é de configuração do servidor.';
        return;
      }
      _server.text = pairing.url;
      _token.text = pairing.token;
      _password.text = pairing.key;
      _error = null;
    });
  }

  void _generateKey() => setState(() {
    _password.text = generateSpaceKey();
    _showPassword = true;
  });

  Future<void> _logout() async {
    setState(() => _busy = true);
    await HybridSync.logout();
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Celular e computador')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // The browser has no folder: only the server.
          if (!AppPlatform.isWeb) SegmentedButton<bool>(
            segments: const [
              ButtonSegment(
                value: true,
                label: Text('Self-hosted'),
                icon: Icon(Icons.cloud_outlined),
              ),
              ButtonSegment(
                value: false,
                label: Text('Local'),
                icon: Icon(Icons.folder_outlined),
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
          const SizedBox(height: 16),
          if (_cloud && !_advanced) ...[
            if (HybridSync.signedIn)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.verified_user_outlined),
                title: Text(
                  HybridSync.user == null
                      ? 'Conectado com token'
                      : 'Conectado como ${HybridSync.user}',
                ),
                subtitle: Text(Uri.tryParse(HybridSync.server ?? '')?.host ?? ''),
                trailing: TextButton(
                  onPressed: _busy ? null : _logout,
                  child: const Text('Sair'),
                ),
              )
            else
              LoginForm(onDone: () => setState(() {})),
            if (!AppPlatform.isWeb)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => setState(() => _advanced = true),
                  child: const Text('Usar token e chave'),
                ),
              ),
          ] else ...[
            if (_cloud) ...[
              if (AppPlatform.isAndroid)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _busy ? null : _scanPairing,
                    icon: const Icon(Icons.qr_code_scanner),
                    label: const Text('Ler QR'),
                  ),
                ),
              TextField(
                controller: _server,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: 'Endereço do servidor',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _token,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'Token deste aparelho',
                  border: OutlineInputBorder(),
                ),
              ),
            ] else
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.folder_outlined),
                title: const Text('Pasta'),
                subtitle: Text(_path ?? 'Nenhuma escolhida'),
                trailing: const Icon(Icons.chevron_right),
                onTap: _busy ? null : _pickFolder,
              ),
            const SizedBox(height: 8),
            TextField(
              controller: _password,
              obscureText: !_showPassword,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: _cloud ? 'Chave' : 'Senha do arquivo',
                helperText:
                    'Sem ela ninguém lê o arquivo, nem você: não há como recuperar.',
                helperMaxLines: 2,
                border: const OutlineInputBorder(),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_cloud)
                      IconButton(
                        tooltip: 'Gerar chave',
                        icon: const Icon(Icons.key_outlined),
                        onPressed: _busy ? null : _generateKey,
                      ),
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
            const SizedBox(height: 16),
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
            // Each other person's database has its own key.
            if (_cloud && HybridSync.server != null)
              for (final space in Spaces.here)
                if (space != Spaces.home)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.key_outlined),
                    title: Text('Chave de ${_nameOf(space)}'),
                    subtitle: Text(
                      HybridSync.keyOf(space) == null ? 'Falta' : 'Guardada',
                    ),
                    trailing: const Icon(Icons.edit_outlined),
                    onTap: _busy ? null : () => _spaceKey(space),
                  ),
          ],
          const SizedBox(height: 16),
          ValueListenableBuilder<String?>(
            valueListenable: HybridSync.lastEvent,
            builder: (context, event, _) => event == null
                ? const SizedBox.shrink()
                : ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.history),
                    title: const Text('Último evento'),
                    subtitle: Text(event),
                  ),
          ),
          if (HybridSync.enabled) ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.restore),
              title: const Text('Backups diários'),
              subtitle: const Text(
                'Um por dia em cada aparelho, na mesma pasta e com a mesma '
                'senha. Ficam 90 dias, e os 10 últimos nunca são apagados.',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showDialog<void>(
                context: context,
                builder: (_) => const _BackupsDialog(),
              ),
            ),
          ],
          if (HybridSync.enabled) const _OldVersions(),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.manage_history),
            title: const Text('Histórico de alterações'),
            subtitle: const Text(
              'O que foi mudado à mão, em cada aparelho. Fica 1 ano, e as 500 '
              'últimas nunca são apagadas.',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ChangeLogPage()),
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
