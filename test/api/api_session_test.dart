// Logging in on the home server: the password goes to it (it derives the
// auth), the session stays in the vault and the client is set up; the
// server off is told apart from a wrong password.
import 'dart:io';

import 'package:aupp/api/api-client.dart';
import 'package:aupp/api/api-session.dart';
import 'package:aupp/api/worker.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_server.dart';

void main() {
  late StartedApi servidor;
  late Directory dir;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('api-sessao');
    await createAppDatabase('${dir.path}/eu.db');
    servidor = await startApiServer(
      {'eu': '${dir.path}/eu.db'},
      password: 'senha-de-teste',
      moreScopes: ['global'],
    );
  });

  tearDownAll(() async {
    await servidor.stop();
    await dir.delete(recursive: true);
  });

  setUp(() async {
    await ApiClient.instance?.close();
    ApiClient.instance = null;
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Secrets.load();
  });

  test('login_guarda_o_token_e_liga_o_cliente', () async {
    final erro = await ApiSession.login(
      server: servidor.base.toString(),
      user: ' Teste ',
      password: 'senha-de-teste',
    );
    expect(erro, isNull);
    expect(Secrets.cached(Secrets.apiToken), isNotNull);
    expect(
      ServiceConfig.sharedPreferences!.getString(ApiSession.serverKey),
      servidor.base.toString(),
    );
    expect(Spaces.here, ['eu']);
    expect(ApiClient.instance!.server, servidor.base);
    // The session works: a call to the server answers.
    expect(
      await ApiClient.instance!.call('eu', 'sql.consultar', {
        'sql': 'SELECT 1 AS um',
      }),
      [
        {'um': 1},
      ],
    );
    expect(ApiSession.signedIn, isTrue);
  });

  // The app restarts right after the login: the Worker's session must be
  // saved before it returns, not after.
  test('login_ja_volta_com_a_sessao_do_worker', () async {
    final worker = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    worker.listen((r) async {
      await r.drain<void>();
      r.response
        ..statusCode = r.uri.path == '/v1/login' ? 200 : 404
        ..headers.contentType = ContentType.json
        ..write('{"token": "tok-worker"}');
      await r.response.close();
    });
    final endereco = 'http://127.0.0.1:${worker.port}';
    final erro = await ApiSession.login(
      server: servidor.base.toString(),
      user: 'teste',
      password: 'senha-de-teste',
      worker: endereco,
    );
    await worker.close(force: true);
    expect(erro, isNull);
    expect(Secrets.cached(Secrets.workerToken), 'tok-worker');
    expect(
      ServiceConfig.sharedPreferences!.getString(Worker.serverKey),
      endereco,
    );
  });

  test('senha_errada_diz_e_nao_guarda', () async {
    final erro = await ApiSession.login(
      server: servidor.base.toString(),
      user: 'teste',
      password: 'outra',
    );
    expect(erro, 'Usuário ou senha errados.');
    expect(Secrets.cached(Secrets.apiToken), isNull);
    expect(ApiClient.instance, isNull);
    expect(ApiSession.signedIn, isFalse);
  });

  test('online_falso_com_servidor_fora', () async {
    final livre = await ServerSocket.bind('127.0.0.1', 0);
    final porta = livre.port;
    await livre.close();
    expect(
      await ApiSession.online(Uri.parse('http://127.0.0.1:$porta')),
      isFalse,
    );
    expect(await ApiSession.online(servidor.base), isTrue);
    final erro = await ApiSession.login(
      server: 'http://127.0.0.1:$porta',
      user: 'teste',
      password: 'x',
    );
    expect(erro, 'Servidor fora do ar.');
  });
}
