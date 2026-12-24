import 'dart:async';
import 'dart:convert';

import 'package:aupp/api/worker.dart';
import 'package:aupp/api/api-client.dart';
import 'package:aupp/api/login-crypto.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/app-platform.dart';
import 'package:aupp/services/database/change-log.dart';
import 'package:aupp/services/logger.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// The login on the home server: the password goes to it (it derives what
/// it checks), the session stays in the vault ([Secrets.apiToken]) and
/// [ApiClient.instance] is set up. Also, quietly, the login on the
/// Cloudflare Worker, for "Consultar extrato" with the home server off.
class ApiSession {
  ApiSession._();

  static final _logger = Logger.withClass(ApiSession);

  /// Where the home server is (preferences).
  static const serverKey = 'apiServidor';

  /// The home server of the build (`AUPP_API`), when it has one.
  static const builtIn = String.fromEnvironment('AUPP_API');

  static String? get server {
    final saved = ServiceConfig.sharedPreferences?.getString(serverKey);
    return saved != null && saved.isNotEmpty
        ? saved
        : (builtIn.isEmpty ? null : builtIn);
  }

  static bool get signedIn =>
      server != null && Secrets.cached(Secrets.apiToken) != null;

  /// Whether the home server answers, within a few seconds.
  static Future<bool> online(Uri server, {http.Client? client}) async {
    final c = client ?? http.Client();
    try {
      final r = await c
          .get(server.replace(path: '/v1/health'))
          .timeout(const Duration(seconds: 4));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      if (client == null) c.close();
    }
  }

  /// Logs in; the error to show, or null. [worker]: the Worker's address,
  /// for the Dinzo with the home server off (optional; its failure is
  /// quiet).
  static Future<String?> login({
    required String server,
    required String user,
    required String password,
    String? worker,
  }) async {
    final address = server.trim().replaceAll(RegExp(r'/+$'), '');
    final name = user.trim().toLowerCase();
    if (address.isEmpty || name.isEmpty || password.isEmpty) {
      return 'Preencha endereço, usuário e senha.';
    }
    final http.Response res;
    try {
      res = await http
          .post(
            Uri.parse('$address/v1/login'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'user': name,
              'password': password,
              'device': AppPlatform.isWeb ? 'web' : ChangeLog.device,
            }),
          )
          .timeout(const Duration(seconds: 30));
    } catch (e) {
      _logger.warning('Home server login: $e');
      return 'Servidor fora do ar.';
    }
    if (res.statusCode == 401) return 'Usuário ou senha errados.';
    if (res.statusCode == 429) return 'Muitas tentativas: espere um minuto.';
    if (res.statusCode != 200) return 'O servidor respondeu ${res.statusCode}.';
    final String token;
    final List<String> spaces;
    try {
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      token = body['token'] as String;
      spaces = [
        for (final s in (body['scopes'] as List).cast<String>())
          if (s != 'dinzo' && s != Spaces.global) s,
      ];
    } catch (e, st) {
      _logger.handle(e, st, 'Unexpected login answer');
      return 'O servidor respondeu algo inesperado.';
    }
    if (spaces.isEmpty) return 'Este usuário não tem nenhum banco.';
    await Secrets.write(Secrets.apiToken, token);
    final prefs = ServiceConfig.sharedPreferences!;
    await prefs.setString(serverKey, address);
    await Spaces.setHere(spaces);
    await ApiClient.instance?.close();
    ApiClient.instance = ApiClient(
      Uri.parse(address),
      () => Secrets.cached(Secrets.apiToken),
    );
    // Waited for: the app restarts right after the login, and a login still
    // running (the Argon2id takes a second) died with it.
    if (worker != null && worker.isNotEmpty) {
      await _loginWorker(worker, name, password);
    }
    return null;
  }

  /// The Worker's session, for the Dinzo through it ("Consultar extrato").
  static Future<void> _loginWorker(
    String worker,
    String user,
    String password,
  ) async {
    try {
      final address = worker.trim().replaceAll(RegExp(r'/+$'), '');
      final derived = await compute(_derive, (user: user, password: password));
      final res = await http
          .post(
            Uri.parse('$address/v1/login'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'user': user,
              'auth': derived,
              'device': AppPlatform.isWeb ? 'web' : 'app',
            }),
          )
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) {
        _logger.warning('Worker login: ${res.statusCode}');
        return;
      }
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      await Secrets.write(Secrets.workerToken, body['token'] as String);
      final prefs = ServiceConfig.sharedPreferences!;
      await prefs.setString(Worker.serverKey, address);
    } catch (e) {
      _logger.warning('Worker login: $e');
    }
  }

  /// Leaves: the session goes, the server stays known.
  static Future<void> logout() async {
    await ApiClient.instance?.close();
    ApiClient.instance = null;
    await Secrets.write(Secrets.apiToken, null);
    await Secrets.write(Secrets.workerToken, null);
  }
}

String _derive(({String user, String password}) r) =>
    LoginKeys.auth(r.user, r.password);
