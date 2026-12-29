// CLI tests of `gains` and `positions-check` (TREK-104, ADR-0022). All data
// is made up.
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:spundee_invest/spundee_invest.dart';
import 'package:test/test.dart';

import 'cnb_fixture.dart';
import 'fake_t212.dart';

void main() {
  late FakeT212 api;
  late MemoryCredentialStore credentials;
  late InvestStore store;
  late List<String> lines;
  late Map<String, String> written;
  // The newest ČNB fixing the fake API knows, and the clock.
  late Day? cnbUntil;
  late DateTime now;
  late List<Map<String, Object?>> baseOrders;
  String? splitsText;

  final cnb = MockClient((request) async {
    final year = int.parse(request.url.queryParameters['year']!);
    return http.Response(jsonEncode(yearResponse(year, until: cnbUntil)), 200);
  });

  InvestCli cli() => InvestCli(
    credentials: credentials,
    openStore: () => store,
    httpClient: api.client,
    io: InvestIo(
      readFile: (_) async => throw UnimplementedError(),
      promptSecret: (_) => null,
    ),
    out: lines.add,
    buildClient: (http, c) => T212Client(http, c, sleep: (_) async {}),
    rateLoader: () =>
        CnbRateLoader(httpClient: cnb, directory: null, clock: () => now),
    reportsDirectory: 'R:/reports',
    writeFile: (path, content) => written[path] = content,
    readSplits: () async => splitsText,
    clock: () => now,
  );

  Future<Map<String, Object?>> run(List<String> args) async {
    lines.clear();
    await cli().run(args);
    expect(lines, hasLength(1), reason: 'exactly one JSON line');
    return jsonDecode(lines.single) as Map<String, Object?>;
  }

  /// Replaces the history with [extra] orders (newest first) followed by
  /// the standard three.
  Future<void> load(List<Map<String, Object?>> extra) async {
    api = FakeT212(orders: [...extra, ...baseOrders]);
    store.close();
    store = InvestStore.memory();
    await syncHistory(
      T212Client(api.client, (await credentials.read())!, sleep: (_) async {}),
      store,
    );
  }

  setUp(() async {
    cnbUntil = null;
    splitsText = null;
    now = DateTime.utc(2031, 6, 1);
    api = FakeT212(
      orders: baseOrders = [
        orderItem(
          orderId: 3,
          fillId: 3,
          side: 'SELL',
          quantity: 1.5,
          price: 987.65,
          filledAt: '2030-09-02T14:00:00.000Z',
        ),
        orderItem(
          orderId: 2,
          fillId: 2,
          quantity: 1,
          price: 432.1,
          filledAt: '2030-02-04T14:00:00.000Z',
        ),
        orderItem(
          orderId: 1,
          fillId: 1,
          quantity: 1,
          price: 321.09,
          filledAt: '2030-01-07T14:00:00.000Z',
        ),
      ],
    );
    credentials = MemoryCredentialStore();
    await credentials.write(T212Credentials('fake-key', 'fake-secret'));
    store = InvestStore.memory();
    lines = [];
    written = {};
    await syncHistory(
      T212Client(api.client, (await credentials.read())!, sleep: (_) async {}),
      store,
    );
  });

  tearDown(() => store.close());

  test('gains writes three files and prints counts only', () async {
    final r = await run(['gains', '--year', '2030']);
    expect(r['ok'], isTrue, reason: lines.single);
    expect(r['counts'], {
      'sales': 1,
      'matchedLots': 2,
      'exemptLots': 0,
      'taxableLots': 2,
      'borderlineLots': 0,
      'manualSplits': 0,
      'possibleMissingSplits': 0,
    });
    expect((r['disclaimer']! as String), startsWith('Not tax advice'));
    expect(written.keys, {
      'R:/reports/gains-2030.txt',
      'R:/reports/gains-2030.csv',
      'R:/reports/gains-2030.json',
    });
    // No ISIN, price or amount on stdout.
    for (final secret in ['XS0000000001', '987.65', '432.1', 'FAKE1']) {
      expect(lines.single, isNot(contains(secret)));
    }
    final json = jsonDecode(
      written['R:/reports/gains-2030.json']!,
    ) as Map<String, Object?>;
    final sale = (json['sales']! as List).single as Map;
    expect(sale['quantity'], '1.5');
    expect((sale['lots'] as List).map((l) => (l as Map)['quantity']), [
      '1',
      '0.5',
    ]);
  });

  test('gains needs a year', () async {
    final r = await run(['gains']);
    expect((r['error']! as Map)['code'], 'usage');
  });

  test(
    'positions-check compares open lots with positions, counts only',
    () async {
      api.positions = [positionItem(isin: 'XS0000000001', quantity: 0.5)];
      final r = await run(['positions-check']);
      expect(r['ok'], isTrue, reason: lines.single);
      expect(r['isins'], 1);
      expect(r['match'], 1);
      expect(r['mismatch'], 0);
      expect(lines.single, isNot(contains('XS0000000001')));
    },
  );

  test('positions-check reports a mismatch and missing ISINs', () async {
    api.positions = [
      positionItem(isin: 'XS0000000001', quantity: 0.75),
      positionItem(isin: 'XS0000000009', quantity: 2),
    ];
    final r = await run(['positions-check', '--details']);
    expect(r['mismatch'], 1);
    expect(r['onlyInPositions'], 1);
    expect(r['detailsFile'], 'R:/reports/positions-check.csv');
    expect(written['R:/reports/positions-check.csv'], contains('XS0000000009'));
  });

  test('positions-check without the portfolio scope says so', () async {
    api.positions = null;
    final r = await run(['positions-check']);
    expect((r['error']! as Map)['code'], 'scope_missing');
  });

  test('key check reports the portfolio scope', () async {
    final r = await run(['key', 'check']);
    expect((r['scopes']! as Map)['portfolio'], 'scope_missing');
    api.positions = [];
    final again = await run(['key', 'check']);
    expect((again['scopes']! as Map)['portfolio'], 'ok');
  });

  test(
    'gains for last year runs in January before the month-end fixing',
    () async {
      await load([
        orderItem(
          orderId: 4,
          fillId: 4,
          quantity: 1,
          price: 500,
          filledAt: '2031-01-08T14:00:00.000Z',
        ),
      ]);
      cnbUntil = Day(2031, 1, 10);
      now = DateTime.utc(2031, 1, 12, 9);
      final r = await run(['gains', '--year', '2030']);
      expect(r['ok'], isTrue, reason: lines.single);
      expect((r['counts']! as Map)['sales'], 1);
    },
  );

  test('positions-check runs on a trade day before the ČNB fixing', () async {
    await load([
      orderItem(
        orderId: 4,
        fillId: 4,
        side: 'SELL',
        quantity: 0.5,
        price: 500,
        filledAt: '2031-06-02T08:00:00.000Z',
      ),
    ]);
    cnbUntil = Day(2031, 5, 30);
    now = DateTime.utc(2031, 6, 2, 9);
    api.positions = [];
    final r = await run(['positions-check']);
    expect(r['ok'], isTrue, reason: lines.single);
    expect(r['isins'], 0);
    // The same day's gains report cannot convert that sale yet.
    final g = await run(['gains', '--year', '2031']);
    expect((g['error']! as Map)['code'], 'rate_missing');
  });

  test(
    "the owner's splits file applies in positions-check and gains",
    () async {
      api.positions = [positionItem(isin: 'XS0000000001', quantity: 2.5)];
      expect((await run(['positions-check']))['mismatch'], 1);
      splitsText = 'isin,date,ratio\nXS0000000001,2030-06-03,2:1\n';
      final r = await run(['positions-check']);
      expect(r['match'], 1, reason: lines.single);
      expect(r['manualSplits'], 1);
      final g = await run(['gains', '--year', '2030']);
      expect((g['counts']! as Map)['manualSplits'], 1);
      expect(written['R:/reports/gains-2030.txt'], contains("OWNER'S FILE"));
      expect(lines.single, isNot(contains('XS0000000001')));
    },
  );

  test('a bad splits file stops with its line number', () async {
    api.positions = [];
    splitsText = 'XS0000000001,2030-06-03\n';
    final r = await run(['positions-check']);
    expect((r['error']! as Map)['code'], 'splits_file_invalid');
    expect(lines.single, isNot(contains('XS0000000001')));
  });
}
