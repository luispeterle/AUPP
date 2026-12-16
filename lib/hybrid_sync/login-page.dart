import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/services/app-platform.dart';
import 'package:flutter/material.dart';

/// Logging in on the sync server with user and password ([HybridSync.login]).
/// In the browser the address is the page's own and not asked; on a device
/// (self-hosted) it is. Used whole in the browser's first screen and inside
/// the sync settings.
class LoginForm extends StatefulWidget {
  const LoginForm({super.key, this.onDone});

  /// After a login that needs no restart.
  final VoidCallback? onDone;

  @override
  State<LoginForm> createState() => _LoginFormState();
}

class _LoginFormState extends State<LoginForm> {
  late final _server = TextEditingController(
    text: HybridSync.server ??
        (HybridSync.builtInServer.isEmpty ? '' : HybridSync.builtInServer),
  );
  late final _user = TextEditingController(text: HybridSync.user ?? '');
  final _password = TextEditingController();
  bool _busy = false;
  bool _show = false;
  String? _error;

  /// The browser talks to the server that served it.
  bool get _askAddress => !AppPlatform.isWeb;

  Future<void> _login() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final url = _askAddress
        ? _server.text
        : (HybridSync.builtInServer.isNotEmpty
              ? HybridSync.builtInServer
              : Uri.base.origin);
    // The screen waits with it: nothing to tap until it ends.
    final waiting = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _LoginProgress(),
    );
    final error = await HybridSync.login(
      url: url,
      user: _user.text,
      password: _password.text,
    );
    if (mounted) Navigator.of(context, rootNavigator: true).pop();
    await waiting;
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
    if (error == null) {
      _password.clear();
      widget.onDone?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AutofillGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_askAddress) ...[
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
          ],
          TextField(
            controller: _user,
            autocorrect: false,
            enableSuggestions: false,
            autofillHints: const [AutofillHints.username],
            decoration: const InputDecoration(
              labelText: 'Usuário',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _password,
            obscureText: !_show,
            autocorrect: false,
            enableSuggestions: false,
            autofillHints: const [AutofillHints.password],
            onSubmitted: (_) => _busy ? null : _login(),
            decoration: InputDecoration(
              labelText: 'Senha',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: Icon(_show ? Icons.visibility_off : Icons.visibility),
                onPressed: () => setState(() => _show = !_show),
              ),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          ],
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _busy ? null : _login,
            child: _busy
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Entrar'),
          ),
        ],
      ),
    );
  }
}

/// The browser's first screen while no one is logged in.
class LoginPage extends StatelessWidget {
  const LoginPage({super.key});

  static Route<void> route() => MaterialPageRoute(
    builder: (_) => const LoginPage(),
    settings: const RouteSettings(name: '/entrar'),
  );

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'AUPP',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                  const SizedBox(height: 24),
                  LoginForm(onDone: () => Navigator.of(context).pop()),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// While logging in: the step it is in, and no way out until it ends.
class _LoginProgress extends StatelessWidget {
  const _LoginProgress();

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(
          children: [
            const SizedBox.square(
              dimension: 28,
              child: CircularProgressIndicator(strokeWidth: 3),
            ),
            const SizedBox(width: 20),
            Expanded(
              child: ValueListenableBuilder<String?>(
                valueListenable: HybridSync.loginStep,
                builder: (context, step, _) => Text(
                  '${step ?? 'Entrando…'}\nNão feche o app.',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
