// Logging in on the home server: the password goes to it (it derives the
// auth), the session stays in the vault and the client is set up; the
// server off is told apart from a wrong password.
import 'dart:io';

import 'package:aupp/casa/casa-client.dart';
import 'package:aupp/casa/casa-session.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'casa_server.dart';

void main() {
  late StartedCasa casa;
  late Directory dir;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('casa-sessao');
    await createAppDatabase('${dir.path}/eu.db');
    casa = await startCasaServer({
      'eu': '${dir.path}/eu.db',
    }, password: 'senha-de-teste');
  });

  tearDownAll(() async {
    await casa.stop();
    await dir.delete(recursive: true);
  });

  setUp(() async {
    await CasaClient.instance?.close();
    CasaClient.instance = null;
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Secrets.load();
  });

  test('login_guarda_o_token_e_liga_o_cliente', () async {
    final erro = await CasaSession.login(
      server: casa.base.toString(),
      user: ' Teste ',
      password: 'senha-de-teste',
    );
    expect(erro, isNull);
    expect(Secrets.cached(Secrets.casaToken), isNotNull);
    expect(
      ServiceConfig.sharedPreferences!.getString(CasaSession.serverKey),
      casa.base.toString(),
    );
    expect(Spaces.here, ['eu']);
    expect(CasaClient.instance!.server, casa.base);
    // The session works: a call to the server answers.
    expect(
      await CasaClient.instance!.call('eu', 'sql.consultar', {
        'sql': 'SELECT 1 AS um',
      }),
      [
        {'um': 1},
      ],
    );
    expect(CasaSession.signedIn, isTrue);
  });

  test('senha_errada_diz_e_nao_guarda', () async {
    final erro = await CasaSession.login(
      server: casa.base.toString(),
      user: 'teste',
      password: 'outra',
    );
    expect(erro, 'Usuário ou senha errados.');
    expect(Secrets.cached(Secrets.casaToken), isNull);
    expect(CasaClient.instance, isNull);
    expect(CasaSession.signedIn, isFalse);
  });

  test('online_falso_com_servidor_fora', () async {
    final livre = await ServerSocket.bind('127.0.0.1', 0);
    final porta = livre.port;
    await livre.close();
    expect(
      await CasaSession.online(Uri.parse('http://127.0.0.1:$porta')),
      isFalse,
    );
    expect(await CasaSession.online(casa.base), isTrue);
    final erro = await CasaSession.login(
      server: 'http://127.0.0.1:$porta',
      user: 'teste',
      password: 'x',
    );
    expect(erro, 'Servidor de casa fora do ar.');
  });
}
