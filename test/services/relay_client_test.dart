// With the server, the calls to the public APIs go through it (the keys are
// there); without, straight to the API. Made-up server and token.
import 'dart:convert';

import 'package:aupp/casa/casa-client.dart';
import 'package:aupp/services/relay-client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late List<http.Request> sent;
  late MockClient inner;

  setUp(() {
    sent = [];
    inner = MockClient((request) async {
      sent.add(request);
      return http.Response('{"ok":true}', 200);
    });
  });

  RelayClient client({String? server, String? token, bool browser = true}) =>
      RelayClient(
        inner: inner,
        server: () => server,
        token: () => token,
        everything: () => browser,
      );

  test(
    'with the server, brapi goes through it with the token, not the key',
    () async {
      final c = client(server: 'https://srv.exemplo', token: 'tok');
      await c.get(
        Uri.parse('https://brapi.dev/api/quote/PETR4?range=1d'),
        headers: {'Authorization': 'Bearer chave-local'},
      );
      expect(
        sent.single.url.toString(),
        'https://srv.exemplo/v1/ext/brapi.dev/api/quote/PETR4?range=1d',
      );
      expect(sent.single.headers['Authorization'], 'Bearer tok');
    },
  );

  test('a POST keeps its body', () async {
    final c = client(server: 'https://srv.exemplo', token: 'tok');
    await c.post(
      Uri.parse('https://api.openfigi.com/v3/search'),
      body: jsonEncode({'query': 'x'}),
    );
    expect(sent.single.url.path, '/v1/ext/api.openfigi.com/v3/search');
    expect(sent.single.method, 'POST');
    expect(jsonDecode(sent.single.body), {'query': 'x'});
  });

  test('without the server, straight to the API', () async {
    final c = client();
    await c.get(
      Uri.parse('https://brapi.dev/api/quote/PETR4'),
      headers: {'Authorization': 'Bearer chave-local'},
    );
    expect(sent.single.url.host, 'brapi.dev');
    expect(sent.single.headers['Authorization'], 'Bearer chave-local');
  });

  test('the server itself and other hosts are not touched', () async {
    final c = client(server: 'https://srv.exemplo', token: 'tok');
    await c.get(Uri.parse('https://srv.exemplo/v1/spaces'));
    await c.get(Uri.parse('https://api.dinzo.com.br/v1/me'));
    expect(sent.map((r) => r.url.host), ['srv.exemplo', 'api.dinzo.com.br']);
  });

  test('a device sends only the keyed APIs through the server', () async {
    final c = client(
      server: 'https://srv.exemplo',
      token: 'tok',
      browser: false,
    );
    await c.get(Uri.parse('https://api.coingecko.com/api/v3/simple/price'));
    await c.get(Uri.parse('https://brapi.dev/api/quote/PETR4'));
    expect(sent.map((r) => r.url.host), ['api.coingecko.com', 'srv.exemplo']);
  });

  test('the browser calls straight the APIs that allow it', () async {
    final c = client(server: 'https://srv.exemplo', token: 'tok');
    await c.get(
      Uri.parse('https://api.bcb.gov.br/dados/serie/bcdata.sgs.11/dados'),
    );
    await c.get(Uri.parse('https://api.coingecko.com/api/v3/simple/price'));
    await c.get(
      Uri.parse('https://query1.finance.yahoo.com/v8/finance/chart/X'),
    );
    expect(sent.map((r) => r.url.host), [
      'api.bcb.gov.br',
      'api.coingecko.com',
      'srv.exemplo',
    ]);
  });

  test('with the home server on, it is the relay, with its session', () async {
    CasaClient.instance = CasaClient(
      Uri.parse('http://127.0.0.1:7450'),
      () => 'sessao',
    );
    addTearDown(() => CasaClient.instance = null);
    final c = RelayClient(inner: inner, everything: () => false);
    await c.get(Uri.parse('https://brapi.dev/api/quote/PETR4'));
    expect(
      sent.single.url.toString(),
      'http://127.0.0.1:7450/v1/ext/brapi.dev/api/quote/PETR4',
    );
    expect(sent.single.headers['Authorization'], 'Bearer sessao');
  });
}
