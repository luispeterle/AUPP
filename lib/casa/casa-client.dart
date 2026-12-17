import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart' show GZipDecoder;
import 'package:aupp/services/database/change-log.dart';
import 'package:aupp/services/logger.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// The server answered with an error ([code] as the server names it:
/// `negado`, `nao_existe`, `argumento`, `ja_existe`, `banco`).
class CasaError implements Exception {
  final String code;
  final String message;

  const CasaError(this.code, this.message);

  @override
  String toString() => message;
}

/// No connection with the home server (down, or the network): what was
/// asked did not happen.
class CasaUnavailable implements Exception {
  const CasaUnavailable();

  @override
  String toString() => 'Sem conexão com o servidor de casa';
}

/// What the server says changed: [tables] of [space].
class CasaChange {
  final String space;
  final Set<String> tables;

  const CasaChange(this.space, this.tables);
}

enum CasaState { connecting, online, offline, signedOut }

enum CasaJobState { running, done, failed }

/// A piece of work of the server ([name]: `dinzo_rapida`, `dinzo_completa`,
/// `carteira`…) in [space], as it goes.
class CasaJob {
  final String space;
  final String name;
  final CasaJobState state;
  final String text;

  const CasaJob(this.space, this.name, this.state, this.text);
}

typedef CasaConnect = WebSocketChannel Function(
  Uri uri,
  List<String> protocols,
);

/// The one open connection with the home server, which owns the database:
/// every read and write is a request on it, answered by id, and the server
/// says when something changed ([changes]). It connects again by itself;
/// a closed session (4401) stops it until the next login.
class CasaClient {
  CasaClient(
    this.server,
    this._token, {
    String? device,
    CasaConnect? connect,
    List<Duration>? retryDelays,
  }) : _uri = server.replace(
         scheme: server.scheme == 'http' ? 'ws' : 'wss',
         path: '/v1/ws',
       ),
       _device = device ?? ChangeLog.device,
       _connect =
           connect ??
           ((uri, protocols) =>
               WebSocketChannel.connect(uri, protocols: protocols)),
       _retryDelays = retryDelays ?? _defaultRetry;

  static final _logger = Logger.withClass(CasaClient);

  /// The server's address (`http(s)://…`), also the relay of the public APIs.
  final Uri server;

  /// The session, when there is one.
  String? get token => _token();

  /// The client of this install, when it uses the home server.
  static CasaClient? instance;

  /// Every "changed" notice, whatever the connection (the screens listen
  /// before there is one).
  static final _changes = StreamController<CasaChange>.broadcast();
  static Stream<CasaChange> get changes => _changes.stream;

  /// The server's work as it goes (a Dinzo sync, the portfolio).
  static final _jobs = StreamController<CasaJob>.broadcast();
  static Stream<CasaJob> get jobs => _jobs.stream;

  /// Sets up [instance] from the build (`AUPP_CASA`) or the preferences
  /// (`casaServidor`, `casaToken`). Without both, the app keeps its local
  /// database.
  static void configure() {
    const built = String.fromEnvironment('AUPP_CASA');
    final prefs = ServiceConfig.sharedPreferences;
    final server = built.isNotEmpty ? built : prefs?.getString('casaServidor');
    if (server == null || server.isEmpty) return;
    instance = CasaClient(
      Uri.parse(server),
      () => Secrets.cached(Secrets.casaToken),
    );
  }

  static const _defaultRetry = [
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 30),
  ];

  /// Above this a request is given up: the server answers in milliseconds.
  static const _timeout = Duration(seconds: 30);

  final Uri _uri;
  final String? Function() _token;
  final String _device;
  final CasaConnect _connect;
  final List<Duration> _retryDelays;

  final state = ValueNotifier<CasaState>(CasaState.offline);

  WebSocketChannel? _channel;
  Future<void>? _connecting;
  Timer? _retry;
  int _failures = 0;
  int _nextId = 0;
  bool _closed = false;
  bool _wasOnline = false;
  final _pending = <int, Completer<Object?>>{};

  /// Opens the connection, if not open or opening.
  Future<void> connect() {
    if (_channel != null) return Future.value();
    return _connecting ??= _open().whenComplete(() => _connecting = null);
  }

  Future<void> _open() async {
    final token = _token();
    if (token == null || _closed) {
      state.value = CasaState.signedOut;
      return;
    }
    state.value = CasaState.connecting;
    try {
      final channel = _connect(_uri, ['aupp', token]);
      await channel.ready;
      _channel = channel;
      _failures = 0;
      state.value = CasaState.online;
      // Back after a fall: what changed meanwhile was never said; every
      // screen loads again (`*`).
      if (_wasOnline) _changes.add(const CasaChange('*', {}));
      _wasOnline = true;
      channel.stream.listen(
        _receive,
        onDone: () => _lost(channel),
        onError: (_) => _lost(channel),
        cancelOnError: true,
      );
    } catch (e) {
      _logger.warning('Servidor de casa fora: $e');
      state.value = CasaState.offline;
      _scheduleRetry();
    }
  }

  void _receive(Object? data) {
    final Map<String, dynamic> message;
    try {
      // Binary: gzip, as Uint8List (a device) or ByteBuffer (the browser).
      final bytes = switch (data) {
        String() => null,
        Uint8List() => data,
        ByteBuffer() => data.asUint8List(),
        _ => Uint8List.fromList(data as List<int>),
      };
      final text = bytes == null
          ? data as String
          : utf8.decode(const GZipDecoder().decodeBytes(bytes));
      message = jsonDecode(text) as Map<String, dynamic>;
    } catch (e, st) {
      _logger.handle(e, st, 'Resposta ilegível do servidor de casa');
      return;
    }
    if (message['ev'] == 'mudou') {
      _changes.add(
        CasaChange(message['s'] as String, {
          for (final t in message['t'] as List) t as String,
        }),
      );
      return;
    }
    if (message['ev'] == 'trabalho') {
      _jobs.add(
        CasaJob(
          message['s'] as String,
          message['nome'] as String,
          switch (message['estado']) {
            'rodando' => CasaJobState.running,
            'feito' => CasaJobState.done,
            _ => CasaJobState.failed,
          },
          message['texto'] as String? ?? '',
        ),
      );
      return;
    }
    final waiting = _pending.remove(message['id']);
    if (waiting == null) return;
    final error = message['e'];
    if (error is Map) {
      waiting.completeError(
        CasaError(error['code'] as String, error['msg'] as String),
      );
    } else {
      waiting.complete(message['r']);
    }
  }

  void _lost(WebSocketChannel channel) {
    if (_channel != channel) return;
    _channel = null;
    for (final waiting in _pending.values) {
      waiting.completeError(const CasaUnavailable());
    }
    _pending.clear();
    if (channel.closeCode == 4401) {
      _logger.info('Sessão do servidor de casa encerrada');
      state.value = CasaState.signedOut;
      return;
    }
    state.value = CasaState.offline;
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_closed) return;
    final delay = _retryDelays[_failures.clamp(0, _retryDelays.length - 1)];
    _failures++;
    _retry?.cancel();
    _retry = Timer(delay, connect);
  }

  /// Asks the server [method] in [space]: what it answers, or [CasaError] /
  /// [CasaUnavailable].
  Future<Object?> call(
    String space,
    String method,
    Map<String, Object?> args,
  ) async {
    await connect();
    final channel = _channel;
    if (channel == null) {
      throw state.value == CasaState.signedOut
          ? const CasaError('negado', 'Entre de novo no servidor de casa')
          : const CasaUnavailable();
    }
    final id = ++_nextId;
    final waiting = _pending[id] = Completer<Object?>();
    channel.sink.add(
      jsonEncode({
        'id': id,
        's': space,
        'm': method,
        'a': {...args, '_aparelho': _device},
      }),
    );
    return waiting.future.timeout(
      _timeout,
      onTimeout: () {
        _pending.remove(id);
        throw const CasaUnavailable();
      },
    );
  }

  Future<void> close() async {
    _closed = true;
    _retry?.cancel();
    final channel = _channel;
    _channel = null;
    await channel?.sink.close();
  }
}
