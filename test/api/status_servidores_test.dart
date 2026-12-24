// O status dos serviços, só quando pedido: o aparelho, a Cloudflare (só o que
// não está funcionando), o Worker e, pelo Worker, cada serviço do PC; sem o
// login do Worker, o AUPP direto do aparelho.
import 'dart:convert';

import 'package:aupp/api/status-servidores.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _cloudflare = 'www.cloudflarestatus.com';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Map<String, Object> _resumoCloudflare([
  List<Map<String, String>> inc = const [],
]) => {
  'status': {'indicator': inc.isEmpty ? 'none' : 'minor'},
  'incidents': inc,
};

Future<void> _comWorker({bool login = true}) async {
  FlutterSecureStorage.setMockInitialValues(
    login ? {Secrets.workerToken: 'tok'} : {},
  );
  SharedPreferences.setMockInitialValues({
    'workerServidor': 'https://worker.exemplo',
    'apiServidor': 'https://api.exemplo',
  });
  ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
  await Secrets.load();
}

Map<String, (Nivel, String)> _linhas(StatusServidores s) => {
  for (final l in s.linhas) l.nome: (l.nivel, l.texto),
};

void main() {
  test('pelo_worker_cada_servico_e_a_cloudflare_tudo_ok', () async {
    await _comWorker();
    String? token;
    final s = await StatusServidores.conferir(
      client: MockClient((r) async {
        if (r.url.host == _cloudflare) return _json(_resumoCloudflare());
        if (r.url.path == '/v1/health') return _json({'ok': true});
        expect(r.url.toString(), 'https://worker.exemplo/v1/status');
        token = r.headers['Authorization'];
        return _json({
          'resumo': 'Fora: loja',
          'alvos': [
            {'nome': 'AUPP', 'ok': true, 'texto': 'No ar'},
            {'nome': 'loja', 'ok': false, 'texto': 'Serviço parado no PC'},
          ],
        });
      }),
    );
    expect(token, 'Bearer tok');
    expect(s.resumo, 'Fora: loja');
    expect(_linhas(s), {
      'Aparelho': (Nivel.ok, 'Com internet'),
      'Cloudflare': (Nivel.ok, 'Tudo ok'),
      'Worker': (Nivel.ok, 'No ar'),
      'AUPP': (Nivel.ok, 'No ar'),
      'loja': (Nivel.erro, 'Serviço parado no PC'),
    });
  });

  test('a_cloudflare_mostra_so_o_que_nao_funciona', () async {
    await _comWorker();
    final s = await StatusServidores.conferir(
      client: MockClient((r) async {
        if (r.url.host == _cloudflare) {
          return _json(
            _resumoCloudflare([
              {'name': 'WARP com problema', 'impact': 'minor'},
            ]),
          );
        }
        if (r.url.path == '/v1/health') return _json({'ok': true});
        return _json({'resumo': 'Tudo no ar', 'alvos': []});
      }),
    );
    expect(_linhas(s)['Cloudflare'], (Nivel.aviso, 'WARP com problema'));
  });

  test('sem_login_do_worker_o_aupp_direto_do_aparelho', () async {
    await _comWorker(login: false);
    final s = await StatusServidores.conferir(
      client: MockClient((r) async {
        if (r.url.host == _cloudflare) return _json(_resumoCloudflare());
        expect(r.url.path, '/v1/health');
        if (r.url.host == 'api.exemplo') return http.Response('', 502);
        return _json({'ok': true});
      }),
    );
    expect(s.resumo, 'Sem login no Worker');
    expect(_linhas(s), {
      'Aparelho': (Nivel.ok, 'Com internet'),
      'Cloudflare': (Nivel.ok, 'Tudo ok'),
      'Worker': (Nivel.aviso, 'No ar, sem login'),
      'AUPP': (Nivel.erro, 'Não respondeu'),
    });
  });

  test('sem_endereco_do_worker_nao_diz_que_ele_caiu', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'apiServidor': 'https://api.exemplo',
    });
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Secrets.load();
    final s = await StatusServidores.conferir(
      client: MockClient(
        (r) async => r.url.host == _cloudflare
            ? _json(_resumoCloudflare())
            : _json({'ok': true}),
      ),
    );
    expect(s.resumo, 'Sem login no Worker');
    expect(_linhas(s)['Worker'], (Nivel.aviso, 'Sem login'));
    expect(_linhas(s)['AUPP'], (Nivel.ok, 'No ar'));
  });

  test('worker_calado_com_internet', () async {
    await _comWorker();
    final s = await StatusServidores.conferir(
      client: MockClient((r) async {
        if (r.url.host == _cloudflare) return _json(_resumoCloudflare());
        throw http.ClientException('sem resposta');
      }),
    );
    expect(s.resumo, 'O Worker não respondeu');
    expect(_linhas(s)['Worker'], (Nivel.erro, 'Não respondeu'));
    expect(_linhas(s)['Aparelho'], (Nivel.ok, 'Com internet'));
  });

  test('nada_responde_e_o_aparelho', () async {
    await _comWorker();
    final s = await StatusServidores.conferir(
      client: MockClient((_) async => throw http.ClientException('offline')),
    );
    expect(s.resumo, 'Aparelho sem internet');
    expect(_linhas(s)['Aparelho'], (Nivel.erro, 'Sem internet'));
  });

  testWidgets('a_folha_confere_ao_abrir_e_de_novo_no_botao', (tester) async {
    var vezes = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatusServidoresSheet(
            conferir: () async {
              vezes++;
              return const StatusServidores(
                resumo: 'Tudo no ar',
                linhas: [StatusLinha('livros', Nivel.ok, 'No ar')],
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(vezes, 1);
    expect(find.text('Tudo no ar'), findsOneWidget);
    expect(find.text('livros'), findsOneWidget);
    await tester.tap(find.byTooltip('Conferir de novo'));
    await tester.pumpAndSettle();
    expect(vezes, 2);
  });
}
