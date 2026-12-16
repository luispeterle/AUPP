import 'dart:async';

import 'package:aupp/casa/casa-client.dart';
import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/services/app-platform.dart';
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
    bool Function()? everything,
  }) : _inner = inner ?? Zone.root.run(http.Client.new),
       _server = server ?? _defaultServer,
       _token = token ?? _defaultToken,
       _everything = everything ?? (() => AppPlatform.isWeb);

  final http.Client _inner;
  final String? Function() _server;
  final String? Function() _token;

  /// The browser sends the listed hosts but [browserDirect]; a device only
  /// the ones whose key or contact lives on the server, and the rest
  /// straight from its own connection (some block datacenters).
  final bool Function() _everything;

  /// What needs the server's key or contact.
  static const keyed = {'brapi.dev', 'www.sec.gov', 'data.sec.gov'};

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

  /// What the browser calls straight, since these APIs allow it (CORS) and
  /// need no key: through the server they fail, as some block the
  /// Cloudflare (Banco Central: 403) or limit its shared addresses
  /// (CoinGecko: 429).
  static const browserDirect = {
    'api.bcb.gov.br',
    'olinda.bcb.gov.br',
    'api.coingecko.com',
    'api.kraken.com',
    'mempool.space',
  };

  /// The home server when the app uses one (from home, no API blocks it),
  /// else the sync Worker.
  static String? _defaultServer() =>
      CasaClient.instance?.server.toString() ?? HybridSync.server;

  static String? _defaultToken() => CasaClient.instance != null
      ? CasaClient.instance!.token
      : Secrets.cached(Secrets.syncToken);

  /// With a server, the public APIs go through it.
  static bool get relaying =>
      _defaultServer() != null && _defaultToken() != null;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final server = _server();
    final token = _token();
    final url = request.url;
    if (server == null ||
        token == null ||
        url.scheme != 'https' ||
        !(_everything() ? hosts.difference(browserDirect) : keyed).contains(
          url.host,
        )) {
      return _inner.send(request);
    }
    final base = server.replaceAll(RegExp(r'/+$'), '');
    final relayed = http.Request(
      request.method,
      Uri.parse(
        '$base/v1/ext/${url.host}${url.path}${url.hasQuery ? '?${url.query}' : ''}',
      ),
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
