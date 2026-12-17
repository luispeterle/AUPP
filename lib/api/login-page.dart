import 'package:aupp/api/app-restart.dart';
import 'package:aupp/api/api-session.dart';
import 'package:aupp/services/app-platform.dart';
import 'package:flutter/material.dart';

/// The first screen without a session: user and password on the home
/// server. The address is asked only when the build has none.
class LoginPage extends StatefulWidget {
  const LoginPage({super.key, this.onDone = restartApp});

  /// After the login (by default the app starts again, now with the data).
  final Future<void> Function() onDone;

  static Route<void> route() => MaterialPageRoute(
    builder: (_) => const LoginPage(),
    settings: const RouteSettings(name: '/entrar'),
  );

  /// The Worker of the build, for "Consultar extrato".
  static const worker = String.fromEnvironment('AUPP_SERVER');

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  late final _server = TextEditingController(text: ApiSession.server ?? '');
  final _user = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  bool _show = false;
  String? _error;

  bool get _askAddress => ApiSession.builtIn.isEmpty && !AppPlatform.isWeb;

  Future<void> _login() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await ApiSession.login(
      server: _askAddress ? _server.text : (ApiSession.server ?? ''),
      user: _user.text,
      password: _password.text,
      worker: LoginPage.worker,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
    if (error == null) await widget.onDone();
  }

  @override
  void dispose() {
    _server.dispose();
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: AutofillGroup(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'AUPP',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineMedium,
                    ),
                    const SizedBox(height: 24),
                    if (_askAddress) ...[
                      TextField(
                        controller: _server,
                        enabled: !_busy,
                        keyboardType: TextInputType.url,
                        decoration: const InputDecoration(
                          labelText: 'Servidor',
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    TextField(
                      key: const Key('usuario'),
                      controller: _user,
                      enabled: !_busy,
                      autofillHints: const [AutofillHints.username],
                      decoration: const InputDecoration(labelText: 'Usuário'),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: const Key('senha'),
                      controller: _password,
                      enabled: !_busy,
                      obscureText: !_show,
                      autofillHints: const [AutofillHints.password],
                      onSubmitted: (_) => _busy ? null : _login(),
                      decoration: InputDecoration(
                        labelText: 'Senha',
                        suffixIcon: IconButton(
                          icon: Icon(
                            _show ? Icons.visibility_off : Icons.visibility,
                          ),
                          onPressed: () => setState(() => _show = !_show),
                        ),
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _error!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ],
                    const SizedBox(height: 20),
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
              ),
            ),
          ),
        ),
      ),
    );
  }
}
