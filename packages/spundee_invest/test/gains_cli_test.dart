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

  final cnb = MockClient((request) async {
    final year = int.parse(request.url.queryParameters['year']!);
    return http.Response(jsonEncode(yearResponse(year)), 200);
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
    rateLoader: () => CnbRateLoader(
      httpClient: cnb,
      directory: null,
      clock: () => DateTime.utc(2031, 6, 1),
    ),
    reportsDirectory: 'R:/reports',
    writeFile: (path, content) => written[path] = content,
    clock: () => DateTime.utc(2031, 6, 1),
  );

  Future<Map<String, Object?>> run(List<String> args) async {
    lines.clear();
    await cli().run(args);
    expect(lines, hasLength(1), reason: 'exactly one JSON line');
    return jsonDecode(lines.single) as Map<String, Object?>;
  }

  setUp(() async {
    api = FakeT212(
      orders: [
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
}
