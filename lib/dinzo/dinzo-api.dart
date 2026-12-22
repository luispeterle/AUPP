import 'package:aupp/api/worker.dart';

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/logger.dart';

import 'dinzo-models.dart';
import 'dinzo-rate-limit.dart';
import 'dinzo-taxes.dart';

class DinzoApiException implements Exception {
  final int? status;
  final String code;
  final String message;

  DinzoApiException(this.status, this.code, this.message);

  @override
  String toString() => 'DinzoApiException($status, $code): $message';
}

/// Money an everyday bank took from the account into something it holds as
/// everyday money (Tesouro, stocks, a CDB), which the Dinzo shows a day or
/// two later: on its way in the meantime
/// ([DailyMoney.inTransit]).
class MoneyOnTheWay {
  /// Catalogue name of the bank ("Nubank") and the product, as [productOf]
  /// names the positions ("Tesouro", "Ações", "CDB").
  final String bank;
  final String product;

  /// The day it left the account (the first one, for a group).
  final DateTime since;
  final double amount;

  /// Whose it is ([People]); null = the main person of this install.
  final String? person;

  const MoneyOnTheWay(
    this.bank,
    this.product,
    this.since,
    this.amount, {
    this.person,
  });

  Map<String, dynamic> toJson() => {
    'bank': bank,
    'product': product,
    'since': since.toIso8601String().substring(0, 10),
    'amount': amount,
    'person': ?person,
  };

  static MoneyOnTheWay? fromJson(dynamic json) {
    if (json is! Map) return null;
    final since = DateTime.tryParse('${json['since']}');
    final amount = (json['amount'] as num?)?.toDouble();
    if (since == null || amount == null) return null;
    return MoneyOnTheWay(
      '${json['bank']}',
      '${json['product']}',
      since,
      amount,
      person: json['person'] as String?,
    );
  }
}

/// Totals that make up the user's real money, read on every sync.
class DinzoBalances {
  /// Sum of the accounts in the everyday banks (cards excluded).
  final double bank;

  /// Sum of the accounts in the other banks (a broker's): money sent there
  /// and not invested yet. Still the wallets' money.
  final double atBrokers;

  /// Card used limit: open bills plus future installments.
  final double cardDebt;

  /// What the everyday banks hold beyond the accounts and is chosen as
  /// everyday money ([DailyBanks]): CDB, cofrinho, whatever the user chose.
  final double parked;

  /// Accounts that count in the totals but came without a balance (a bank
  /// still refreshing). The totals then miss them: a card left out would show
  /// its whole bill as money.
  final List<String> unknown;

  /// What left the accounts into everyday money the Dinzo does not show yet:
  /// still money, and shown beside the totals.
  final List<MoneyOnTheWay> onTheWay;

  DinzoBalances({
    required this.bank,
    this.atBrokers = 0,
    required this.cardDebt,
    required this.parked,
    this.unknown = const [],
    this.onTheWay = const [],
  });

  bool get complete => unknown.isEmpty;

  double get inTransit => onTheWay.fold(0.0, (sum, m) => sum + m.amount);

  /// What the wallets divide, see [DailyMoney].
  double get money => bank + atBrokers + parked + inTransit - cardDebt;
}

/// Client for https://api.dinzo.com.br/v1. Reads, asks the banks to refresh,
/// renames or recategorises a transaction when the user changes its record,
/// and files under Investimentos the aportes Dinzo filed elsewhere. Nothing
/// else is ever written to Dinzo.
/// The Dinzo could not be reached (no network, a dropped connection).
class DinzoOffline implements IOException {
  final String message;
  DinzoOffline(this.message);
  @override
  String toString() => 'Sem conexão com a Dinzo: $message';
}

/// The Dinzo through the sync Worker ("Consultar extrato" with the home
/// server off): the Worker adds the Dinzo key, this device sends only its
/// own token.
class DinzoApi {
  static final _logger = Logger.withClass(DinzoApi);

  final http.Client _client;

  /// Over `package:http`: the same calls on a device and in the browser.
  DinzoApi({http.Client? client}) : _client = client ?? http.Client();

  void close() => _client.close();

  Future<dynamic> _request(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, dynamic>? payload,
    int attempt = 0,
  }) async {
    final blocked = DinzoRateLimiter.blockedUntil;
    if (blocked != null && blocked.isAfter(DateTime.now())) {
      // Daily quota spent: don't waste requests until Dinzo frees it.
      throw DinzoApiException(
        429,
        'rate_limited',
        'Limite diário da Dinzo atingido; libera às '
            '${blocked.hour.toString().padLeft(2, '0')}:'
            '${blocked.minute.toString().padLeft(2, '0')}',
      );
    }
    await DinzoRateLimiter.acquire();
    final uri = Uri.parse('${Worker.server}/v1/dinzo$path')
        .replace(queryParameters: query);
    final request = http.Request(method, uri)
      ..headers['Authorization'] =
          'Bearer ${Secrets.cached(Secrets.workerToken)}'
      ..headers['Accept'] = 'application/json';
    if (payload != null) {
      request.headers['Content-Type'] = 'application/json; charset=utf-8';
      request.bodyBytes = utf8.encode(jsonEncode(payload));
    }
    final http.Response response;
    try {
      final streamed = await _client
          .send(request)
          .timeout(const Duration(seconds: 20));
      response = await http.Response.fromStream(streamed)
          .timeout(const Duration(seconds: 60));
    } on http.ClientException catch (e) {
      // No network: an IOException, as before (the automatic sync stays
      // quiet on those).
      throw DinzoOffline(e.message);
    }
    final body = utf8.decode(response.bodyBytes);
    await DinzoRateLimiter.recordServer(response.headers['ratelimit']);
    final retryAfter = int.tryParse(response.headers['retry-after'] ?? '');
    final quota429 = response.statusCode == 429;
    if (quota429 && (retryAfter ?? 0) > 60) {
      // Daily quota, not the per-minute one: stop until it frees.
      await DinzoRateLimiter.block(Duration(seconds: retryAfter!));
    } else if (quota429 && attempt < 3) {
      final wait = retryAfter ?? 5;
      _logger.warning('Dinzo rate limit on $path, retrying in ${wait}s');
      await Future.delayed(Duration(seconds: wait));
      return _request(
        method,
        path,
        query: query,
        payload: payload,
        attempt: attempt + 1,
      );
    }
    if (response.statusCode >= 400) {
      String code = 'http_${response.statusCode}';
      String message = body;
      try {
        final problem = jsonDecode(body) as Map<String, dynamic>;
        code = problem['code'] as String? ?? code;
        message =
            problem['detail'] as String? ??
            problem['title'] as String? ??
            message;
      } catch (_) {}
      throw DinzoApiException(response.statusCode, code, message);
    }
    return body.isEmpty ? null : jsonDecode(body);
  }

  Future<dynamic> _get(String path, [Map<String, String>? query]) =>
      _request('GET', path, query: query);

  Future<List<DinzoAccount>> accounts() async {
    final json = await _get('/v1/accounts') as Map<String, dynamic>;
    return (json['data'] as List)
        .map((a) => DinzoAccount.fromJson(a as Map<String, dynamic>))
        .toList();
  }

  Future<List<DinzoCategory>> categories() async {
    final json = await _get('/v1/categories') as Map<String, dynamic>;
    return (json['data'] as List)
        .map((c) => DinzoCategory.fromJson(c as Map<String, dynamic>))
        .toList();
  }

  /// All transactions between [from] and [to] (inclusive), one row per card
  /// purchase (`view=ledger`). Windows longer than the API's 366-day limit
  /// are split.
  Future<List<DinzoTransaction>> transactions(
    DateTime from,
    DateTime to,
  ) async {
    final result = <DinzoTransaction>[];
    var windowStart = DateTime(from.year, from.month, from.day);
    final end = DateTime(to.year, to.month, to.day);
    while (!windowStart.isAfter(end)) {
      var windowEnd = windowStart.add(const Duration(days: 365));
      if (windowEnd.isAfter(end)) windowEnd = end;
      String? cursor;
      do {
        final json = await _get('/v1/transactions', {
          'from': _day(windowStart),
          'to': _day(windowEnd),
          'view': 'ledger',
          'limit': '100',
          if (cursor != null) 'cursor': cursor,
        }) as Map<String, dynamic>;
        result.addAll(
          (json['data'] as List).map(
            (t) => DinzoTransaction.fromJson(t as Map<String, dynamic>),
          ),
        );
        cursor = json['has_more'] == true
            ? json['next_cursor'] as String?
            : null;
      } while (cursor != null);
      windowStart = windowEnd.add(const Duration(days: 1));
    }
    return result;
  }

  /// Renames a transaction in Dinzo (its display description).
  Future<void> renameTransaction(String id, String description) => _request(
    'PATCH',
    '/v1/transactions/$id',
    payload: {'description': description},
  );

  /// Moves a transaction to another category in Dinzo (null = none).
  Future<void> setTransactionCategory(String id, String? categoryId) =>
      _request(
        'PATCH',
        '/v1/transactions/$id',
        payload: {'category_id': categoryId},
      );

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
