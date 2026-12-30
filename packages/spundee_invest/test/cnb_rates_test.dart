// ČNB rate tests (TREK-104, ADR-0022). Rates are made up.
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:spundee_invest/spundee_invest.dart';
import 'package:test/test.dart';

import 'cnb_fixture.dart';

void main() {
  final holiday = Day(2030, 5, 1); // a Wednesday without a rate
  final rates = CnbRates.fromApiYears({
    2030: yearResponse(2030, skip: {holiday}),
    // Newest rate on Friday 2031-03-14; 1 January is a holiday.
    2031: yearResponse(2031, until: Day(2031, 3, 14), skip: {Day(2031, 1, 1)}),
  });

  test('a working day uses its own rate; amount is honoured', () {
    expect(rates.daily('USD', Day(2030, 3, 4)), Dec.parse('20.3'));
    expect(rates.daily('HUF', Day(2030, 3, 4)), Dec.parse('0.06'));
    expect(rates.daily('CZK', Day(2030, 3, 4)), Dec.one);
  });

  test('a weekend or holiday uses the last published rate', () {
    // Saturday 2030-03-02 and Sunday 2030-03-03 take Friday 2030-03-01.
    expect(rates.daily('USD', Day(2030, 3, 2)), Dec.parse('20.3'));
    expect(rates.daily('USD', Day(2030, 5, 1)), Dec.parse('20.4'));
    // 1 January takes the previous year's last rate (31 Dec 2030).
    expect(rates.daily('USD', Day(2031, 1, 1)), Dec.parse('21.2'));
  });

  test('a working day after the newest rate is not published yet', () {
    // The weekend after the newest Friday is fine.
    expect(rates.daily('USD', Day(2031, 3, 16)), Dec.parse('20.3'));
    expect(
      () => rates.daily('USD', Day(2031, 3, 17)),
      throwsA(
        isA<InvestException>().having((e) => e.code, 'code', 'rate_missing'),
      ),
    );
  });

  test('GBX is GBP / 100', () {
    expect(rates.daily('GBX', Day(2030, 3, 4)), Dec.parse('0.3'));
  });

  test('uniform rate: average of month-end rates, rounded to 2 places', () {
    // Month-end rates 20.1 ... 21.2: average 20.65.
    final u = rates.uniform('USD', 2030);
    expect(u.rate, Dec.parse('20.65'));
    expect(u.source, 'computed');
    expect(u.months, 12);
    expect(u.provisional, isFalse);
  });

  test('uniform rate of an unfinished year is provisional', () {
    final u = rates.uniform('USD', 2031);
    expect(u.months, 2); // Jan and Feb end; March not yet
    expect(u.provisional, isTrue);
    expect(u.rate, Dec.parse('20.15'));
  });

  test('a published GFŘ uniform rate wins over the computed one', () {
    final r = CnbRates.fromApiYears({2025: yearResponse(2025)});
    final u = r.uniform('USD', 2025);
    expect(u.rate, Dec.parse('21.84'));
    expect(u.source, 'Pokyn GFŘ-D-75');
    expect(u.computed, Dec.parse('20.65'));
    expect(r.uniform('GBX', 2025).rate, Dec.parse('0.288'));
  });

  group('loader', () {
    late Directory dir;
    late int calls;
    late http.Client client;
    var now = DateTime.utc(2031, 3, 14, 15);

    setUp(() {
      dir = Directory.systemTemp.createTempSync('cnb_test');
      calls = 0;
      client = MockClient((request) async {
        calls++;
        expect(request.method, 'GET');
        expect(request.url.host, 'api.cnb.cz');
        expect(request.url.path, '/cnbapi/exrates/daily-year');
        final year = int.parse(request.url.queryParameters['year']!);
        return http.Response(jsonEncode(yearResponse(year)), 200);
      });
    });

    tearDown(() => dir.deleteSync(recursive: true));

    CnbRateLoader loader() => CnbRateLoader(
      httpClient: client,
      directory: dir.path,
      clock: () => now,
    );

    test(
      'a finished year is cached for good; the current one for an hour',
      () async {
        now = DateTime.utc(2031, 3, 14, 15);
        await loader().load({2030, 2031, 2032});
        expect(calls, 2); // 2032 is in the future
        expect(File('${dir.path}/daily-2030.json').existsSync(), isTrue);
        await loader().load({2030, 2031});
        expect(calls, 2);
        now = now.add(const Duration(hours: 2));
        await loader().load({2030, 2031});
        expect(calls, 3); // only 2031 again
      },
    );

    test('a fetch error falls back to the cache', () async {
      now = DateTime.utc(2031, 3, 14, 15);
      await loader().load({2031});
      client = MockClient((_) async => http.Response('down', 503));
      now = now.add(const Duration(hours: 2));
      final r = await loader().load({2031});
      expect(r.years, {2031});
    });
  });
}
