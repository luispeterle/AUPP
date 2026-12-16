import 'dart:async';

import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/services/secrets.dart';
import 'package:http/http.dart' as http;

/// Every HTTP call of the app (`package:http`, through `http.runWithClient`
/// in main): with the sync server set up, the calls to the public APIs go
/// through it (`/v1/ext/<host>/...`), which keeps their keys and answers in
/// the browser, where those APIs have no CORS. Without a server, straight to
/// the API. The server itself and the hosts it does not relay go as they are.
class RelayClient extends http.BaseClient {
  RelayClient({
    http.Client? inner,
    String? Function()? server,
    String? Function()? token,
  }) : _inner = inner ?? Zone.root.run(http.Client.new),
       _server = server ?? (() => HybridSync.server),
       _token = token ?? (() => Secrets.cached(Secrets.syncToken));

  final http.Client _inner;
  final String? Function() _server;
  final String? Function() _token;

  /// What the server relays (server/sync: RELAY_HOSTS).
  static const hosts = {
    'brapi.dev',
    'query1.finance.yahoo.com',
    'query2.finance.yahoo.com',
    'api.coingecko.com',
    'api.kraken.com',
    'mempool.space',
    'api.bcb.gov.br',
    'olinda.bcb.gov.br',
    'dados.cvm.gov.br',
    'www.rad.cvm.gov.br',
    'www.sec.gov',
    'data.sec.gov',
    'api.openfigi.com',
  };

  /// With a server, the public APIs go through it.
  static bool get relaying =>
      HybridSync.server != null && Secrets.cached(Secrets.syncToken) != null;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final server = _server();
    final token = _token();
    final url = request.url;
    if (server == null ||
        token == null ||
        url.scheme != 'https' ||
        !hosts.contains(url.host)) {
      return _inner.send(request);
    }
    final base = server.replaceAll(RegExp(r'/+$'), '');
    final relayed = http.Request(
      request.method,
      Uri.parse('$base/v1/ext/${url.host}${url.path}${url.hasQuery ? '?${url.query}' : ''}'),
    );
    request.headers.forEach((name, value) {
      // The API's own key stays out: the server puts its own.
      if (name.toLowerCase() != 'authorization') relayed.headers[name] = value;
    });
    relayed.headers['Authorization'] = 'Bearer $token';
    relayed.bodyBytes = await request.finalize().toBytes();
    relayed.followRedirects = request.followRedirects;
    return _inner.send(relayed);
  }

  @override
  void close() => _inner.close();
}
