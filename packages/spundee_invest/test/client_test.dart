import 'dart:convert';

import 'package:http/http.dart' as http;

import 'package:spundee_invest/spundee_invest.dart';
import 'package:test/test.dart';

import 'fake_t212.dart';

void main() {
  final credentials = T212Credentials('fake-key', 'fake-secret');
  late FakeT212 api;
  late List<Duration> sleeps;
  final now = DateTime.utc(2030, 6, 1, 12);

  T212Client client({int maxRetries = 6}) => T212Client(
    api.client,
    credentials,
    sleep: (d) async => sleeps.add(d),
    clock: () => now,
    maxRetries: maxRetries,
  );

  setUp(() {
    sleeps = [];
    api = FakeT212(
      transactions: [
        for (var i = 0; i < 120; i++) transactionItem(reference: 'T$i'),
      ],
    );
  });

  test('follows nextPagePath until it is null', () async {
    final c = client();
    final pages = await c.pages(HistoryEndpoint.transactions).toList();
    expect(pages.map((p) => p.items.length), [50, 50, 20]);
    expect(pages.last.nextPagePath, isNull);
    expect(
      pages.expand((p) => p.items).map((i) => i['reference']).toSet().length,
      120,
    );
    expect(api.requests.map((r) => r.url.query), [
      'limit=50',
      'limit=50&cursor=50',
      'limit=50&cursor=100',
    ]);
    expect(c.stats.requests, 3);
  });

  test('sends Basic auth with key and secret, GET only, live host', () async {
    await client().probe(HistoryEndpoint.orders);
    final r = api.requests.single;
    expect(r.method, 'GET');
    expect(r.url.host, 'live.trading212.com');
    expect(r.url.path, '/api/v0/equity/history/orders');
    expect(
      r.headers['Authorization'],
      'Basic ${base64.encode(utf8.encode('fake-key:fake-secret'))}',
    );
  });

  test('refuses a nextPagePath to another host or endpoint', () async {
    for (final next in [
      'https://evil.example/api/v0/equity/history/transactions?cursor=1',
      '//evil.example/api/v0/equity/history/transactions',
      '/api/v0/equity/orders?cursor=1',
    ]) {
      api.queued.add((
        200,
        {},
        jsonEncode({'items': <Object>[], 'nextPagePath': next}),
      ));
      final requestsBefore = api.requests.length;
      await expectLater(
        client().pages(HistoryEndpoint.transactions).toList(),
        throwsA(
          isA<InvestException>().having(
            (e) => e.code,
            'code',
            'unexpected_response',
          ),
        ),
      );
      expect(api.requests.length, requestsBefore + 1, reason: next);
    }
  });

  test('waits for x-ratelimit-reset when the window is used up', () async {
    final reset =
        now.add(const Duration(seconds: 30)).millisecondsSinceEpoch ~/ 1000;
    api.rateHeaders = {
      'x-ratelimit-remaining': '0',
      'x-ratelimit-reset': '$reset',
    };
    await client().pages(HistoryEndpoint.transactions).toList();
    // Three requests: waits before the second and the third.
    expect(sleeps, hasLength(2));
    expect(sleeps.first, const Duration(seconds: 30, milliseconds: 500));
  });

  test('stops when nextPagePath repeats', () async {
    api.intercept = (r) => http.Response(
      jsonEncode({
        'items': [transactionItem(reference: 'L')],
        'nextPagePath': '/api/v0/equity/history/transactions?cursor=7',
      }),
      200,
    );
    await expectLater(
      client().pages(HistoryEndpoint.transactions).toList(),
      throwsA(
        isA<InvestException>().having(
          (e) => e.code,
          'code',
          'unexpected_response',
        ),
      ),
    );
    expect(api.requests, hasLength(2));
  });

  test('retries a network error and counts the retry', () async {
    var failures = 2;
    api.intercept = (r) {
      if (failures-- > 0) throw http.ClientException('connection reset');
      return null;
    };
    final c = client();
    await c.probe(HistoryEndpoint.transactions);
    expect(api.requests, hasLength(3));
    expect(c.stats.retries, 2);
  });

  test('retries after 429 using the reset header, then succeeds', () async {
    final reset =
        now.add(const Duration(seconds: 10)).millisecondsSinceEpoch ~/ 1000;
    api.queued.add((
      429,
      {'x-ratelimit-remaining': '0', 'x-ratelimit-reset': '$reset'},
      'Limited: 20 / 1m0s',
    ));
    final c = client();
    await c.probe(HistoryEndpoint.transactions);
    expect(api.requests, hasLength(2));
    expect(sleeps, [const Duration(seconds: 10, milliseconds: 500)]);
    expect(c.stats.retries, 1);
  });

  test(
    'backs off on 429 without headers and gives up after maxRetries',
    () async {
      for (var i = 0; i < 4; i++) {
        api.queued.add((429, {}, 'Limited: 20 / 1m0s'));
      }
      await expectLater(
        client(maxRetries: 2).probe(HistoryEndpoint.transactions),
        throwsA(
          isA<InvestException>().having((e) => e.code, 'code', 'rate_limited'),
        ),
      );
      expect(api.requests, hasLength(3));
      expect(sleeps, [const Duration(seconds: 2), const Duration(seconds: 4)]);
    },
  );

  test('maps 401 and 403 without retrying, never quoting the key', () async {
    api.queued.add((401, {}, 'Bad API key'));
    await expectLater(
      client().probe(HistoryEndpoint.orders),
      throwsA(
        isA<InvestException>()
            .having((e) => e.code, 'code', 'unauthorized')
            .having((e) => e.message, 'message', isNot(contains('fake-'))),
      ),
    );
    api.queued.add((403, {}, 'Scope( history:orders ) missing for API key'));
    await expectLater(
      client().probe(HistoryEndpoint.orders),
      throwsA(
        isA<InvestException>()
            .having((e) => e.code, 'code', 'scope_missing')
            .having((e) => e.message, 'message', contains('history:orders')),
      ),
    );
    expect(api.requests, hasLength(2));
  });

  test('credentials never show in toString', () {
    expect('$credentials', isNot(contains('fake')));
  });
}
