// The connection to the home server: answers matched by id, errors, gzip,
// a dropped connection, a closed session and the "changed" notices. A fake
// channel stands in for the server.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart' show GZipEncoder;
import 'package:async/async.dart' show StreamQueue;
import 'package:aupp/casa/casa-client.dart';
import 'package:aupp/casa/casa-trabalhos.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stream_channel/stream_channel.dart' show StreamChannelMixin;
import 'package:web_socket_channel/web_socket_channel.dart';

class _Sink implements WebSocketSink {
  _Sink(this.sent, this.onClose);
  final StreamController<Object?> sent;
  final void Function() onClose;
  final _done = Completer<void>();

  @override
  void add(Object? data) => sent.add(data);
  @override
  void addError(Object error, [StackTrace? stackTrace]) {}
  @override
  Future<void> addStream(Stream<Object?> stream) => stream.forEach(add);
  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    onClose();
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<void> get done => _done.future;
}

/// One connection: what the app sends comes out of [sent]; [push] is the
/// server talking; [drop] ends it with a close code.
class FakeChannel extends StreamChannelMixin implements WebSocketChannel {
  final incoming = StreamController<Object?>();
  final sent = StreamController<Object?>();
  late final _sink = _Sink(sent, () => incoming.close());
  int? _closeCode;

  void push(Map<String, Object?> message) => incoming.add(jsonEncode(message));
  void pushRaw(Object data) => incoming.add(data);
  Future<void> drop([int? code]) async {
    _closeCode = code;
    await incoming.close();
  }

  @override
  Stream<Object?> get stream => incoming.stream;
  @override
  WebSocketSink get sink => _sink;
  @override
  Future<void> get ready async {}
  @override
  String? get protocol => 'aupp';
  @override
  int? get closeCode => _closeCode;
  @override
  String? get closeReason => null;
}

void main() {
  late List<FakeChannel> channels;
  late CasaClient client;

  setUp(() {
    channels = [];
    client = CasaClient(
      Uri.parse('https://casa.exemplo'),
      () => 'tok',
      device: 'Teste',
      retryDelays: const [Duration(milliseconds: 10)],
      connect: (uri, protocols) {
        expect(uri.toString(), 'wss://casa.exemplo/v1/ws');
        expect(protocols, ['aupp', 'tok']);
        final c = FakeChannel();
        channels.add(c);
        return c;
      },
    );
  });

  tearDown(() => client.close());

  /// The requests the app sent on [c], decoded.
  StreamQueue<Map<String, dynamic>> requests(FakeChannel c) => StreamQueue(
    c.sent.stream.map((m) => jsonDecode(m as String) as Map<String, dynamic>),
  );

  test('each answer reaches the call with its id, in any order', () async {
    final a = client.call('eu', 'getCountRecords', {});
    final b = client.call('eu', 'getAllTags', {});
    final sent = requests(channels.single);
    final first = await sent.next, second = await sent.next;
    expect(first['m'], 'getCountRecords');
    expect(first['a'], {'_aparelho': 'Teste'});
    expect(first['s'], 'eu');
    channels.single.push({
      'id': second['id'],
      'r': ['casa'],
    });
    channels.single.push({'id': first['id'], 'r': 3});
    expect(await a, 3);
    expect(await b, ['casa']);
  });

  test('an error comes as CasaError with its code', () async {
    final call = client.call('p-outro', 'ping', {});
    final sent = requests(channels.single);
    channels.single.push({
      'id': (await sent.next)['id'],
      'e': {'code': 'negado', 'msg': 'Sem acesso a este espaço'},
    });
    await expectLater(
      call,
      throwsA(isA<CasaError>().having((e) => e.code, 'code', 'negado')),
    );
  });

  test('a big answer comes in gzip', () async {
    final call = client.call('eu', 'getAllRecords', {});
    final id = (await requests(channels.single).next)['id'];
    final json = utf8.encode(jsonEncode({'id': id, 'r': 'x' * 20000}));
    channels.single.pushRaw(
      Uint8List.fromList(const GZipEncoder().encode(json)),
    );
    expect((await call as String).length, 20000);
  });

  test(
    'a dropped connection fails what was pending and connects again',
    () async {
      final call = client.call('eu', 'getAllWallets', {});
      await requests(channels.single).next;
      await channels.single.drop();
      // Back online, the screens load again: something may have changed.
      final reload = CasaClient.changes.first;
      await expectLater(call, throwsA(isA<CasaUnavailable>()));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(channels, hasLength(2));
      expect(client.state.value, CasaState.online);
      expect((await reload.timeout(const Duration(seconds: 1))).space, '*');
    },
  );

  test('a big answer as a ByteBuffer (the browser) is read too', () async {
    final call = client.call('eu', 'getAllRecords', {});
    final id = (await requests(channels.single).next)['id'];
    final json = utf8.encode(jsonEncode({'id': id, 'r': 'y' * 20000}));
    channels.single.pushRaw(
      Uint8List.fromList(const GZipEncoder().encode(json)).buffer,
    );
    expect((await call as String).length, 20000);
  });

  test('closing with 4401 signs out and does not connect again', () async {
    await client
        .call('eu', 'ping', {})
        .timeout(const Duration(milliseconds: 1), onTimeout: () => null);
    await channels.single.drop(4401);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(client.state.value, CasaState.signedOut);
    expect(channels, hasLength(1));
  });

  test('a "changed" notice reaches the listeners', () async {
    final change = CasaClient.changes.first;
    await client.connect();
    channels.single.push({
      'ev': 'mudou',
      's': 'eu',
      't': ['records', 'wallets'],
    });
    final c = await change;
    expect(c.space, 'eu');
    expect(c.tables, {'records', 'wallets'});
  });

  test('aviso_de_trabalho_chega_no_stream', () async {
    final job = CasaClient.jobs.first;
    await client.connect();
    channels.single.push({
      'ev': 'trabalho',
      's': 'eu',
      'nome': 'dinzo_rapida',
      'estado': 'feito',
      'texto': '3 novos',
    });
    final j = await job;
    expect(
      (j.space, j.name, j.state, j.text),
      ('eu', 'dinzo_rapida', CasaJobState.done, '3 novos'),
    );
  });

  test('puxar_pede_ao_servidor', () async {
    CasaClient.instance = client;
    addTearDown(() => CasaClient.instance = null);
    await client.connect();
    final sent = StreamQueue(channels.single.sent.stream);
    CasaTrabalhos.runDinzo('eu', full: true);
    final request = jsonDecode(await sent.next as String) as Map;
    expect(
      (request['s'], request['m'], (request['a'] as Map)['modo']),
      ('eu', 'trabalho.dinzo', 'completa'),
    );
    // Until the server says, it is running.
    expect(CasaTrabalhos.status.value?.state, CasaJobState.running);
  });
}
