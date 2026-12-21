/// A fake Trading 212 history API over made-up items, for tests. Serves
/// pages newest first with `nextPagePath` and rate limit headers, and
/// records every request.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class FakeT212 {
  FakeT212({
    List<Map<String, Object?>>? orders,
    List<Map<String, Object?>>? dividends,
    List<Map<String, Object?>>? transactions,
  }) : data = {
         '/api/v0/equity/history/orders': orders ?? [],
         '/api/v0/equity/history/dividends': dividends ?? [],
         '/api/v0/equity/history/transactions': transactions ?? [],
       };

  /// Items per path, newest first.
  final Map<String, List<Map<String, Object?>>> data;

  final requests = <http.Request>[];

  /// Responses to send before the normal ones (status, headers, body).
  final queued = <(int, Map<String, String>, String)>[];

  /// When set and it returns a response, that response is sent instead of
  /// the normal one (for example to fail one page). It may also throw, like
  /// a network error.
  http.Response? Function(http.Request request)? intercept;

  /// Rate limit headers added to every normal response.
  Map<String, String> rateHeaders = {
    'x-ratelimit-limit': '20',
    'x-ratelimit-period': '60',
    'x-ratelimit-remaining': '19',
    'x-ratelimit-reset': '0',
    'x-ratelimit-used': '1',
  };

  late final http.Client client = MockClient((request) async {
    requests.add(request);
    if (request.method != 'GET') {
      return http.Response('read-only client sent ${request.method}', 500);
    }
    final intercepted = intercept?.call(request);
    if (intercepted != null) return intercepted;
    if (queued.isNotEmpty) {
      final (status, headers, body) = queued.removeAt(0);
      return http.Response(body, status, headers: headers);
    }
    final items = data[request.url.path];
    if (items == null) return http.Response('not found', 404);
    final limit = int.parse(request.url.queryParameters['limit'] ?? '20');
    final cursor = int.parse(request.url.queryParameters['cursor'] ?? '0');
    final page = items.skip(cursor).take(limit).toList();
    final next = cursor + limit < items.length
        ? '${request.url.path}?limit=$limit&cursor=${cursor + limit}'
        : null;
    return http.Response(
      jsonEncode({'items': page, 'nextPagePath': next}),
      200,
      headers: {'content-type': 'application/json', ...rateHeaders},
    );
  });
}

/// A made-up filled order item in the API's shape.
Map<String, Object?> orderItem({
  required int orderId,
  required int fillId,
  String side = 'BUY',
  num quantity = 2,
  num price = 100.5,
  String isin = 'XS0000000001',
  String ticker = 'FAKE1_US_EQ',
  String filledAt = '2030-03-01T14:30:05.120Z',
  num fxRate = 0.92,
  num netValue = 185.4,
  num realisedPnl = 0,
  List<Map<String, Object?>> taxes = const [
    {
      'name': 'CURRENCY_CONVERSION_FEE',
      'quantity': -0.28,
      'currency': 'EUR',
      'chargedAt': '2030-03-01T14:30:05.120Z',
    },
  ],
}) => {
  'order': {
    'id': orderId,
    'createdAt': filledAt,
    'currency': 'USD',
    'side': side,
    'status': 'FILLED',
    'type': 'MARKET',
    'strategy': 'QUANTITY',
    'quantity': side == 'SELL' ? -quantity : quantity,
    'filledQuantity': quantity,
    'ticker': ticker,
    'initiatedFrom': 'ANDROID',
    'instrument': {
      'ticker': ticker,
      'isin': isin,
      'name': 'Fake Corp',
      'currency': 'USD',
    },
  },
  'fill': {
    'id': fillId,
    'filledAt': filledAt,
    'price': price,
    'quantity': side == 'SELL' ? -quantity : quantity,
    'type': 'TRADE',
    'tradingMethod': 'TOTV',
    'walletImpact': {
      'currency': 'EUR',
      'fxRate': fxRate,
      'netValue': netValue,
      'realisedProfitLoss': realisedPnl,
      'taxes': taxes,
    },
  },
};

Map<String, Object?> dividendItem({
  required String reference,
  String isin = 'XS0000000001',
  num quantity = 2,
  num amount = 1.23,
  String paidOn = '2030-04-02T10:00:00.000Z',
}) => {
  'reference': reference,
  'type': 'ORDINARY',
  'amount': amount,
  'amountInEuro': amount,
  'currency': 'EUR',
  'grossAmountPerShare': 0.7,
  'quantity': quantity,
  'paidOn': paidOn,
  'ticker': 'FAKE1_US_EQ',
  'tickerCurrency': 'USD',
  'instrument': {
    'ticker': 'FAKE1_US_EQ',
    'isin': isin,
    'name': 'Fake Corp',
    'currency': 'USD',
  },
};

Map<String, Object?> transactionItem({
  required String reference,
  String type = 'DEPOSIT',
  num amount = 500,
  String dateTime = '2030-02-01T09:00:00.000Z',
}) => {
  'reference': reference,
  'type': type,
  'amount': amount,
  'currency': 'EUR',
  'dateTime': dateTime,
};
