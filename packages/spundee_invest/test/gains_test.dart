// Gains engine tests (TREK-104, ADR-0022). All data is made up: ISINs,
// tickers, prices and ČNB rates are synthetic.
import 'package:spundee_invest/spundee_invest.dart';
import 'package:test/test.dart';

Dec d(String s) => Dec.parse(s);

/// Synthetic ČNB rates: every weekday of [years] gets the rate from [rate]
/// (by currency and day); [skip] days have none (public holidays).
CnbRates rates({
  required Set<int> years,
  required String Function(String currency, Day day) rate,
  List<String> currencies = const ['USD', 'EUR', 'GBP'],
  Set<Day> skip = const {},
  Day? until,
}) {
  final map = <String, Map<Day, Dec>>{};
  for (final c in currencies) {
    final days = map[c] = {};
    for (final y in years) {
      for (var day = Day(y, 1, 1); day.year == y; day = day.addDays(1)) {
        if (day.isWeekend || skip.contains(day)) continue;
        if (until != null && day > until) continue;
        days[day] = d(rate(c, day));
      }
    }
  }
  return CnbRates(map, years: years);
}

/// USD 20 in 2030 until June, 22 from July (uniform 2030 = 21), 25 in
/// 2031, 30 in other years. EUR and GBP 25.
final standardRates = rates(
  years: {2023, 2024, 2025, 2026, 2027, 2028, 2029, 2030, 2031, 2032},
  rate: (c, day) {
    if (c != 'USD') return '25';
    if (day.year == 2030) return day.month <= 6 ? '20' : '22';
    if (day.year == 2031) return '25';
    return '30';
  },
);

var _id = 0;

Fill fill(
  String side,
  String quantity,
  String price,
  String filledAt, {
  String isin = 'XS0000000001',
  String ticker = 'FAKE1_US_EQ',
  String currency = 'USD',
  String fillType = 'TRADE',
  List<FillCharge> charges = const [],
}) => Fill(
  id: 'f${++_id}',
  side: side,
  fillType: fillType,
  isin: isin,
  ticker: ticker,
  quantity: d(quantity),
  price: d(price),
  instrumentCurrency: currency,
  accountCurrency: 'CZK',
  filledAt: DateTime.parse(filledAt),
  charges: charges,
);

FillCharge czk(String name, String amount) =>
    FillCharge(name, 'CZK', d(amount));

const daily = ConversionMethod.daily;
const uniform = ConversionMethod.uniform;

void main() {
  group('Dec', () {
    test('exact sums and products, canonical text', () {
      expect((d('0.1') + d('0.2')).toString(), '0.3');
      expect((d('1.50') * d('2')).toString(), '3');
      expect((d('-0.000001') - d('1')).toString(), '-1.000001');
      expect(d('100') == d('100.000'), isTrue);
    });

    test('division rounds, toFixed rounds half away from zero', () {
      expect((d('1') / d('3')).toString(), '0.${'3' * 24}');
      expect(d('2.345').toFixed(2), '2.35');
      expect(d('-2.345').toFixed(2), '-2.35');
      expect(d('7').toFixed(2), '7.00');
      expect(d('0.004').toFixed(2), '0.00');
    });
  });

  group('calendar', () {
    test('Prague day: summer and winter time, late US fills', () {
      expect('${pragueDay(DateTime.utc(2030, 7, 1, 21, 59))}', '2030-07-01');
      expect('${pragueDay(DateTime.utc(2030, 7, 1, 22, 30))}', '2030-07-02');
      expect('${pragueDay(DateTime.utc(2030, 1, 15, 22, 30))}', '2030-01-15');
      expect('${pragueDay(DateTime.utc(2030, 1, 15, 23, 30))}', '2030-01-16');
      // DST starts 2030-03-31 01:00 UTC, ends 2030-10-27 01:00 UTC.
      expect('${pragueDay(DateTime.utc(2030, 3, 30, 22, 30))}', '2030-03-30');
      expect('${pragueDay(DateTime.utc(2030, 3, 31, 22, 30))}', '2030-04-01');
      expect('${pragueDay(DateTime.utc(2030, 10, 27, 22, 30))}', '2030-10-27');
    });

    test('market from the ticker', () {
      expect(marketOfTicker('FAKE_US_EQ'), Market.us);
      expect(marketOfTicker('FAKE__US_EQ'), Market.us);
      expect(marketOfTicker('FAKEl_EQ'), Market.uk);
      expect(marketOfTicker('FAKEd_EQ'), Market.eu);
      expect(marketOfTicker('FAKEp_EQ'), Market.eu);
      expect(marketOfTicker('FAKE'), isNull);
    });

    test('settlement lag across weekends and the US T+1 change', () {
      const lags = SettlementLags();
      Day settle(Market m, Day trade) =>
          trade.addBusinessDays(lags.lagFor(m, trade));
      // US buy on a Friday settles on Monday (T+1).
      expect('${settle(Market.us, Day(2024, 5, 31))}', '2024-06-03');
      // US buy before 2024-05-28 uses T+2: Friday 24 May to Tuesday 28 May.
      expect('${settle(Market.us, Day(2024, 5, 24))}', '2024-05-28');
      // 2024-05-28 itself is the first T+1 day.
      expect('${settle(Market.us, Day(2024, 5, 28))}', '2024-05-29');
      // EU and UK buys on a Thursday settle on Monday (T+2).
      expect('${settle(Market.eu, Day(2024, 6, 6))}', '2024-06-10');
      expect('${settle(Market.uk, Day(2024, 6, 6))}', '2024-06-10');
    });

    test('third anniversary of 29 February is 28 February', () {
      expect('${Day(2028, 2, 29).addYears(3)}', '2031-02-28');
      expect('${Day(2028, 2, 29).addYears(4)}', '2032-02-29');
      final t = TimeTest.of(
        acquisitionDay: Day(2028, 2, 29),
        saleDay: Day(2031, 2, 28),
      );
      expect(t.exempt, isFalse);
      expect(
        TimeTest.of(
          acquisitionDay: Day(2028, 2, 29),
          saleDay: Day(2031, 3, 1),
        ).exempt,
        isTrue,
      );
    });
  });

  group('time test through matching', () {
    // US buy on Friday 2025-01-10 settles Monday 2025-01-13.
    List<MatchedLot> sellOn(String saleTime) {
      final m = matchLots([
        fill('BUY', '1', '10', '2025-01-10T15:00:00Z'),
        fill('SELL', '1', '10', saleTime),
      ], standardRates);
      return m.sales.single.lots;
    }

    test('sale on the third anniversary of the settlement day is taxable', () {
      final lot = sellOn('2028-01-13T15:00:00Z').single;
      expect('${lot.timeTest.acquisitionDay}', '2025-01-13');
      expect(lot.exempt, isFalse);
      expect(lot.timeTest.borderline, isTrue);
    });

    test('the day after is exempt (and flagged borderline)', () {
      final lot = sellOn('2028-01-14T15:00:00Z').single;
      expect(lot.exempt, isTrue);
      expect(lot.timeTest.borderline, isTrue);
      expect(lot.timeTest.holdingDays, 1096);
    });

    test(
      'anniversary of the trade day, before that of settlement: taxable',
      () {
        expect(sellOn('2028-01-10T15:00:00Z').single.exempt, isFalse);
      },
    );

    test('well after the boundary: exempt, not borderline', () {
      final lot = sellOn('2028-03-01T15:00:00Z').single;
      expect(lot.exempt, isTrue);
      expect(lot.timeTest.borderline, isFalse);
    });

    test('a US buy before the T+1 change settles T+2', () {
      final m = matchLots([
        fill('BUY', '1', '10', '2024-05-24T15:00:00Z'),
        fill('SELL', '1', '10', '2027-05-28T15:00:00Z'),
      ], standardRates);
      final lot = m.sales.single.lots.single;
      expect('${lot.timeTest.acquisitionDay}', '2024-05-28');
      expect(lot.settlementLag, 2);
      expect(lot.exempt, isFalse); // the anniversary itself
    });

    test('a late US fill counts on the Prague date', () {
      // 22:30 UTC in summer is 00:30 the next day in Prague (Saturday).
      final m = matchLots([
        fill('BUY', '1', '10', '2030-06-07T22:30:00Z'),
        fill('SELL', '1', '10', '2030-06-20T15:00:00Z'),
      ], standardRates);
      final lot = m.sales.single.lots.single;
      expect('${lot.buyTradeDay}', '2030-06-08');
      // Saturday trade day: T+1 is Monday.
      expect('${lot.timeTest.acquisitionDay}', '2030-06-10');
    });
  });

  group('FIFO matching', () {
    late LotMatching m;
    late SaleResult sale;

    setUp(() {
      m = matchLots([
        fill(
          'BUY',
          '10',
          '100',
          '2030-01-07T15:00:00Z',
          charges: [
            czk('STAMP_DUTY_RESERVE_TAX', '-30'),
            czk('CURRENCY_CONVERSION_FEE', '-15'),
          ],
        ),
        fill(
          'BUY',
          '5',
          '120',
          '2030-02-04T15:00:00Z',
          charges: [czk('CURRENCY_CONVERSION_FEE', '-6')],
        ),
        fill(
          'SELL',
          '12',
          '150',
          '2031-03-03T15:00:00Z',
          charges: [czk('CURRENCY_CONVERSION_FEE', '-9')],
        ),
      ], standardRates);
      sale = m.sales.single;
    });

    test('a sale closes the oldest lot first, then part of the next', () {
      expect(sale.lots.map((l) => '${l.quantity}'), ['10', '2']);
      expect(m.openLots.single.quantity, d('3'));
    });

    test('daily rates per leg; FX fee excluded by default', () {
      final [a, b] = sale.lots;
      expect(a.rates[daily], d('20'));
      expect(sale.saleRates[daily], d('25'));
      expect(a.purchaseCostCzk(daily), d('20030')); // 1000 USD × 20 + stamp
      expect(a.proceeds.of(daily), d('37500'));
      expect(a.gainCzk(daily), d('17470'));
      expect(b.purchaseCostCzk(daily), d('4800'));
      expect(b.gainCzk(daily), d('2700'));
      expect(sale.gainCzk(daily), d('20170'));
      final fx = a.buyFees.firstWhere((f) => f.name.startsWith('CURRENCY'));
      expect(fx.included, isFalse);
      expect(fx.treatment, FeeTreatment.currencyConversion);
    });

    test('uniform method: purchase leg at the purchase year rate', () {
      final [a, _] = sale.lots;
      expect(a.rates[uniform], d('21')); // half year 20, half year 22
      expect(sale.saleRates[uniform], d('25'));
      expect(a.purchaseCostCzk(uniform), d('21030'));
      expect(a.gainCzk(uniform), d('16470'));
    });

    test('average cost is shown for comparison', () {
      // Pool 15 shares, 32 030 CZK; 12 sold: 25 624; proceeds 45 000.
      expect(sale.averageCostGain[daily], d('19376'));
    });

    test('the FX fee switch includes it pro rata on both legs', () {
      final withFx = matchLots(
        [
          fill(
            'BUY',
            '10',
            '100',
            '2030-01-07T15:00:00Z',
            charges: [
              czk('STAMP_DUTY_RESERVE_TAX', '-30'),
              czk('CURRENCY_CONVERSION_FEE', '-15'),
            ],
          ),
          fill(
            'BUY',
            '5',
            '120',
            '2030-02-04T15:00:00Z',
            charges: [czk('CURRENCY_CONVERSION_FEE', '-6')],
          ),
          fill(
            'SELL',
            '12',
            '150',
            '2031-03-03T15:00:00Z',
            charges: [czk('CURRENCY_CONVERSION_FEE', '-9')],
          ),
        ],
        standardRates,
        settings: const GainsSettings(includeFxFee: true),
      ).sales.single;
      final [a, b] = withFx.lots;
      expect(a.purchaseCostCzk(daily), d('20045'));
      expect(a.saleExpensesCzk(daily), d('7.5'));
      expect(a.gainCzk(daily), d('17447.5'));
      expect(b.purchaseCostCzk(daily), d('4802.4'));
      expect(b.saleExpensesCzk(daily), d('1.5'));
      expect(b.gainCzk(daily), d('2696.1'));
    });
  });

  test('a USD instrument in a EUR account converts from USD, not EUR', () {
    final f = Fill(
      id: 'x1',
      side: 'BUY',
      fillType: 'TRADE',
      isin: 'XS0000000002',
      ticker: 'FAKE2_US_EQ',
      quantity: d('2'),
      price: d('50'),
      instrumentCurrency: 'USD',
      accountCurrency: 'EUR',
      filledAt: DateTime.utc(2030, 1, 7, 15),
      charges: [FillCharge('CURRENCY_CONVERSION_FEE', 'EUR', d('0.2'))],
    );
    final s = fill(
      'SELL',
      '2',
      '60',
      '2031-01-07T15:00:00Z',
      isin: 'XS0000000002',
      charges: [FillCharge('CURRENCY_CONVERSION_FEE', 'EUR', d('0.24'))],
    );
    final lot = matchLots([f, s], standardRates).sales.single.lots.single;
    expect(lot.cost.of(daily), d('2000')); // 100 USD × 20
    expect(lot.buyFees.single.value.of(daily), d('5')); // 0.2 EUR × 25
    expect(lot.saleFees.single.value.of(daily), d('6'));
    expect(lot.gainCzk(daily), d('1000')); // FX fees excluded
  });

  test(
    'several partial sales of one lot over years share the fees exactly',
    () {
      final m = matchLots([
        fill(
          'BUY',
          '10',
          '10',
          '2024-03-04T15:00:00Z',
          ticker: 'FAKEl_EQ',
          currency: 'GBX',
          charges: [czk('STAMP_DUTY_RESERVE_TAX', '30')],
        ),
        fill(
          'SELL',
          '3',
          '12',
          '2025-03-03T15:00:00Z',
          ticker: 'FAKEl_EQ',
          currency: 'GBX',
        ),
        fill(
          'SELL',
          '3',
          '12',
          '2026-03-03T15:00:00Z',
          ticker: 'FAKEl_EQ',
          currency: 'GBX',
        ),
        fill(
          'SELL',
          '4',
          '12',
          '2027-03-03T15:00:00Z',
          ticker: 'FAKEl_EQ',
          currency: 'GBX',
        ),
      ], standardRates);
      final stamp = [
        for (final s in m.sales) s.lots.single.buyFees.single.value.amount,
      ];
      expect(stamp.map((x) => '$x'), ['9', '9', '12']);
      expect(m.openLots, isEmpty);
      // GBX is pence: 3 × 12 GBX × 25 / 100.
      expect(m.sales.first.lots.single.proceeds.of(daily), d('9'));
      expect(m.sales.first.lots.single.settlementLag, 2);
    },
  );

  test('fractional quantities leave exactly zero', () {
    final m = matchLots([
      fill('BUY', '0.1234567891', '10', '2030-01-07T15:00:00Z'),
      fill('BUY', '0.0000000009', '10', '2030-01-08T15:00:00Z'),
      fill('BUY', '1.3', '10', '2030-01-09T15:00:00Z'),
      fill('SELL', '0.0234567891', '11', '2030-02-07T15:00:00Z'),
      fill('SELL', '1.4000000009', '11', '2030-03-07T15:00:00Z'),
    ], standardRates);
    expect(m.openLots, isEmpty);
    expect(m.sales.last.lots.map((l) => '${l.quantity}'), [
      '0.1',
      '0.0000000009',
      '1.3',
    ]);
  });

  group('splits', () {
    List<Fill> history(String out, String into, String sellQty) => [
      fill('BUY', '10', '100', '2030-01-07T15:00:00Z'),
      fill('BUY', '5', '120', '2030-02-04T15:00:00Z'),
      fill('SELL', out, '100', '2030-06-03T12:00:00Z', fillType: 'STOCK_SPLIT'),
      fill('BUY', into, '25', '2030-06-03T12:00:00Z', fillType: 'STOCK_SPLIT'),
      fill('SELL', sellQty, '40', '2031-03-03T15:00:00Z'),
    ];

    test('a 4:1 split keeps cost and acquisition day', () {
      final m = matchLots(history('15', '60', '50'), standardRates);
      expect(m.sales, hasLength(1)); // the split is not a sale
      final [a, b] = m.sales.single.lots;
      expect(a.quantity, d('40'));
      expect(a.purchaseCostCzk(daily), d('20000'));
      expect('${a.timeTest.acquisitionDay}', '2030-01-08');
      expect(b.quantity, d('10'));
      expect(b.purchaseCostCzk(daily), d('6000')); // half of 12 000
      expect(m.openLots.single.quantity, d('10'));
    });

    test('a 1:3 reverse split leaves an exact total', () {
      final m = matchLots(history('15', '5', '5'), standardRates);
      final lots = m.sales.single.lots;
      expect(sumDec(lots.map((l) => l.quantity)), d('5'));
      expect(m.openLots, isEmpty);
      expect(
        sumDec(lots.map((l) => l.purchaseCostCzk(daily))),
        d('32000'), // all cost kept
      );
    });

    test('a split that does not fit the open position stops', () {
      expect(
        () => matchLots(history('14', '56', '50'), standardRates),
        throwsA(
          isA<InvestException>().having(
            (e) => e.code,
            'code',
            'split_mismatch',
          ),
        ),
      );
    });
  });

  test('a sale without enough buy lots stops; zero cost is never assumed', () {
    expect(
      () => matchLots([
        fill('BUY', '1', '10', '2030-01-07T15:00:00Z'),
        fill('SELL', '2', '10', '2030-02-07T15:00:00Z'),
      ], standardRates),
      throwsA(
        isA<InvestException>().having((e) => e.code, 'code', 'unmatched_sale'),
      ),
    );
  });

  test('an unknown fill type stops', () {
    expect(
      () => matchLots([
        fill('BUY', '1', '10', '2030-01-07T15:00:00Z', fillType: 'SPINOFF'),
      ], standardRates),
      throwsA(
        isA<InvestException>().having(
          (e) => e.code,
          'code',
          'unsupported_fill_type',
        ),
      ),
    );
  });

  test('fee classification', () {
    expect(
      classifyFee('COMMISSION_TURNOVER', buy: true),
      FeeTreatment.purchaseCost,
    );
    expect(
      classifyFee('COMMISSION_TURNOVER', buy: false),
      FeeTreatment.saleExpense,
    );
    expect(classifyFee('STAMP_DUTY', buy: true), FeeTreatment.purchaseCost);
    expect(
      classifyFee('FRENCH_TRANSACTION_TAX', buy: true),
      FeeTreatment.purchaseCost,
    );
    expect(classifyFee('FINRA_FEE', buy: false), FeeTreatment.saleExpense);
    expect(classifyFee('STAMP_DUTY', buy: false), FeeTreatment.unclassified);
    expect(classifyFee('SOMETHING_NEW', buy: true), FeeTreatment.unclassified);
  });

  test('an unclassified fee is reported and excluded', () {
    final m = matchLots([
      fill(
        'BUY',
        '1',
        '10',
        '2030-01-07T15:00:00Z',
        charges: [czk('SOMETHING_NEW', '5')],
      ),
      fill('SELL', '1', '10', '2030-02-07T15:00:00Z'),
    ], standardRates);
    expect(m.unclassifiedFees, {'BUY SOMETHING_NEW': 1});
    expect(m.sales.single.lots.single.purchaseCostCzk(daily), d('200'));
  });

  group('year totals', () {
    // CZK instruments make the amounts easy to read (rate 1).
    Fill buy(String qty, String price, String time) =>
        fill('BUY', qty, price, time, currency: 'CZK', ticker: 'FAKEd_EQ');
    Fill sell(String qty, String price, String time) =>
        fill('SELL', qty, price, time, currency: 'CZK', ticker: 'FAKEd_EQ');

    YearTotals totals(List<Fill> fills, int year) => GainsReport(
      year: year,
      matching: matchLots(fills, standardRates),
      rates: standardRates,
      settings: const GainsSettings(),
      generatedAt: DateTime.utc(2031, 1, 1),
    ).totals[daily]!;

    test('value test: exactly 100 000 is within, 100 000.01 is not', () {
      final at = totals([
        buy('1', '50000', '2030-01-07T10:00:00Z'),
        sell('1', '100000', '2030-02-07T10:00:00Z'),
      ], 2030).toJson();
      expect((at['valueTest']! as Map)['allSalesWithinLimit'], isTrue);
      final over = totals([
        buy('1', '50000', '2030-01-07T10:00:00Z'),
        sell('1', '100000.01', '2030-02-07T10:00:00Z'),
      ], 2030).toJson();
      expect((over['valueTest']! as Map)['allSalesWithinLimit'], isFalse);
    });

    test('both value-test totals when some proceeds are time-test exempt', () {
      final t = totals([
        buy('1', '10000', '2026-01-07T10:00:00Z'), // exempt by 2030
        buy('1', '40000', '2030-01-07T10:00:00Z'),
        sell('1', '60000', '2030-02-07T10:00:00Z'),
        sell('1', '50000', '2030-03-07T10:00:00Z'),
      ], 2030);
      expect(t.grossProceedsAll, d('110000'));
      expect(t.grossProceedsNotTimeExempt, d('50000'));
      expect(t.timeExemptProceeds, d('60000'));
      final vt = t.toJson()['valueTest']! as Map;
      expect(vt['allSalesWithinLimit'], isFalse);
      expect(vt['notTimeExemptWithinLimit'], isTrue);
      expect(t.taxableGains, d('10000'));
    });

    test('a net loss is floored at zero and not carried', () {
      final t = totals([
        buy('1', '1000', '2030-01-07T10:00:00Z'),
        buy('1', '1000', '2030-01-08T10:00:00Z'),
        sell('1', '500', '2030-02-07T10:00:00Z'), // -500
        sell('1', '1200', '2030-03-07T10:00:00Z'), // +200
      ], 2030);
      final j = t.toJson();
      expect(j['netTaxable'], '-300.00');
      expect(j['netTaxableFloored'], '0.00');
      expect(j['ignoredLoss'], '300.00');
      expect((j['appendix2Reference']! as Map)['expenses'], '1700.00');
    });

    test('a loss on an exempt lot does not reduce taxable gains', () {
      final t = totals([
        buy('1', '5000', '2026-01-07T10:00:00Z'),
        buy('1', '1000', '2030-01-07T10:00:00Z'),
        sell('1', '4000', '2030-02-07T10:00:00Z'), // exempt, -1000
        sell('1', '1500', '2030-03-07T10:00:00Z'), // taxable, +500
      ], 2030);
      expect(t.taxableLosses, d('0'));
      expect(t.netTaxable, d('500'));
    });

    test('the 2025 cap and the § 38v reminder', () {
      final fills = [
        buy('1', '1000000', '2021-01-07T10:00:00Z'),
        sell('1', '6000000', '2025-02-07T10:00:00Z'),
      ];
      final y2025 = totals(fills, 2025);
      final j = y2025.toJson();
      expect((j['cap2025']! as Map)['exceeded'], isFalse);
      expect(j['largeExemptSales'], hasLength(1));
      expect(
        totals([
          buy('1', '1', '2027-01-07T10:00:00Z'),
          sell('1', '2', '2030-02-07T10:00:00Z'),
        ], 2030).toJson().containsKey('cap2025'),
        isFalse,
      );
    });

    test('the report text, CSV and JSON carry the disclaimer and rows', () {
      final report = GainsReport(
        year: 2030,
        matching: matchLots([
          buy('2', '100', '2030-01-07T10:00:00Z'),
          sell('2', '150', '2030-02-07T10:00:00Z'),
        ], standardRates),
        rates: standardRates,
        settings: const GainsSettings(),
        generatedAt: DateTime.utc(2031, 1, 1),
      );
      expect(report.toText(), contains('Not tax advice'));
      expect(report.toText(), contains('TOTALS, UNIFORM METHOD'));
      expect(report.toCsv().trim().split('\n'), hasLength(2));
      expect(report.toJsonText(), contains('"disclaimer"'));
      expect(report.counts['sales'], 1);
    });
  });

  group('rates only where needed (review CMT-299)', () {
    // USD fixings of 2030 and 2031 until Friday 2031-01-10 only.
    final early = rates(
      years: {2030, 2031},
      currencies: ['USD', 'EUR'],
      rate: (c, day) => '20',
      until: Day(2031, 1, 10),
    );
    Fill buyAt(String at) => fill('BUY', '1', '100', at);
    Fill sellAt(String at) => fill('SELL', '1', '150', at);

    test('a new-year buy without a month-end fixing stays unconverted', () {
      final m = matchLots([
        buyAt('2030-03-04T15:00:00Z'),
        sellAt('2030-09-04T15:00:00Z'),
        buyAt('2031-01-08T15:00:00Z'),
      ], early);
      expect(m.sales, hasLength(1));
      expect(m.sales.single.gainCzk(uniform).toString(), '1000');
      expect(m.openQuantities.values.single.toString(), '1');
    });

    test('an open buy on a day without a fixing yet needs no rate', () {
      final m = matchLots([
        buyAt('2030-03-04T15:00:00Z'),
        buyAt('2031-01-13T09:00:00Z'),
      ], early);
      expect(m.openLots, hasLength(2));
    });

    test('a sale on a day without a fixing yet stops with rate_missing', () {
      expect(
        () => matchLots([
          buyAt('2030-03-04T15:00:00Z'),
          sellAt('2031-01-13T09:00:00Z'),
        ], early),
        throwsA(
          isA<InvestException>().having((e) => e.code, 'code', 'rate_missing'),
        ),
      );
    });

    test('quantities only: no rates at all, CZK values zero', () {
      final m = matchQuantities([
        buyAt('2040-03-04T15:00:00Z'),
        buyAt('2040-03-05T15:00:00Z'),
        fill('SELL', '1.5', '150', '2040-03-06T15:00:00Z'),
      ]);
      expect(m.openQuantities.values.single.toString(), '0.5');
      expect(m.sales.single.gainCzk(daily).isZero, isTrue);
    });

    test('the uniform-rate list puts a sale fee under the sale year', () {
      final m = matchLots([
        buyAt('2030-03-04T15:00:00Z'),
        fill(
          'SELL',
          '1',
          '150',
          '2031-01-08T15:00:00Z',
          charges: [FillCharge('CURRENCY_CONVERSION_FEE', 'EUR', d('0.2'))],
        ),
      ], standardRates);
      final report = GainsReport(
        year: 2031,
        matching: m,
        rates: standardRates,
        settings: const GainsSettings(),
        generatedAt: DateTime.utc(2032, 1, 1),
      );
      final keys = {
        for (final r in report.uniformRates) '${r.currency} ${r.year}',
      };
      expect(keys, {'USD 2030', 'USD 2031', 'EUR 2031'});
    });

    test('a charge without a currency is not guessed', () {
      expect(
        () => Fill.fromRow({
          'id': 1,
          'side': 'BUY',
          'fillType': 'TRADE',
          'isin': 'XS0000000001',
          'quantity': '1',
          'price': '100',
          'instrumentCurrency': 'USD',
          'accountCurrency': 'CZK',
          'filledAt': '2030-03-04T15:00:00Z',
          'charges': [
            {'name': 'CURRENCY_CONVERSION_FEE', 'amount': '-1'},
          ],
        }),
        throwsA(
          isA<InvestException>().having(
            (e) => e.code,
            'code',
            'missing_charge_currency',
          ),
        ),
      );
    });
  });

  group("owner's splits file", () {
    ManualSplit split(String day, String newShares, String oldShares) =>
        ManualSplit('XS0000000001', Day.parse(day), d(newShares), d(oldShares));
    Matcher code(String c) =>
        throwsA(isA<InvestException>().having((e) => e.code, 'code', c));

    test('a 10:1 split scales the open lots and keeps cost', () {
      final m = matchLots(
        [
          fill('BUY', '1', '1000', '2030-03-04T15:00:00Z'),
          fill('BUY', '5', '110', '2030-07-01T15:00:00Z'),
          fill('SELL', '12', '120', '2030-09-02T15:00:00Z'),
        ],
        standardRates,
        manualSplits: [split('2030-06-10', '10', '1')],
      );
      final [a, b] = m.sales.single.lots;
      expect(a.quantity, d('10'));
      expect(a.purchaseCostCzk(daily), d('20000')); // 1 000 USD at 20
      expect('${a.timeTest.acquisitionDay}', '2030-03-05');
      expect(b.quantity, d('2'));
      expect(m.openLots.single.quantity, d('3'));
      final applied = m.manualSplits.single;
      expect(applied.openBefore, d('1'));
      expect(applied.openAfter, d('10'));
      expect(m.possibleMissingSplits, isEmpty);
    });

    test('it applies before the fills of its day; quantities too', () {
      final fills = [
        fill('BUY', '2', '100', '2030-03-04T15:00:00Z'),
        fill('SELL', '6', '50', '2030-06-10T08:00:00Z'),
      ];
      final splits = [split('2030-06-10', '3', '1')];
      final m = matchQuantities(fills, manualSplits: splits);
      expect(m.sales.single.lots.single.quantity, d('6'));
      expect(m.openLots, isEmpty);
    });

    test('a 1:10 reverse split after the last fill changes the open total', () {
      final m = matchQuantities(
        [fill('BUY', '25', '1', '2030-03-04T15:00:00Z')],
        manualSplits: [split('2030-08-01', '1', '10')],
      );
      expect(m.openQuantities.values.single, d('2.5'));
    });

    test('a split of a position sold in full changes nothing', () {
      final m = matchQuantities(
        [
          fill('BUY', '1', '100', '2030-03-04T15:00:00Z'),
          fill('SELL', '1', '100', '2030-04-04T15:00:00Z'),
        ],
        manualSplits: [split('2030-06-10', '2', '1')],
      );
      expect(m.openLots, isEmpty);
      expect(m.manualSplits.single.openBefore.isZero, isTrue);
    });

    test('a split the history already has stops with split_duplicate', () {
      final fills = [
        fill('BUY', '1', '100', '2030-03-04T15:00:00Z'),
        fill(
          'SELL',
          '1',
          '100',
          '2030-06-03T12:00:00Z',
          fillType: 'STOCK_SPLIT',
        ),
        fill('BUY', '4', '25', '2030-06-03T12:00:00Z', fillType: 'STOCK_SPLIT'),
      ];
      expect(
        () => matchQuantities(
          fills,
          manualSplits: [split('2030-06-05', '4', '1')],
        ),
        code('split_duplicate'),
      );
      expect(
        () => matchQuantities(
          fills.take(1),
          manualSplits: [
            split('2030-06-05', '4', '1'),
            split('2030-06-05', '4', '1'),
          ],
        ),
        code('split_duplicate'),
      );
    });

    test('parse: header, comments, ratios; bad lines name the line', () {
      final splits = parseManualSplits(
        'isin,date,ratio\r\n# a comment\n\nXS0000000001, 2030-06-10, 10:1\n'
        'XS0000000002,2030-07-01,1:20\n',
      );
      expect(splits.map((s) => '${s.isin} ${s.day} ${s.ratio}'), [
        'XS0000000001 2030-06-10 10:1',
        'XS0000000002 2030-07-01 1:20',
      ]);
      for (final bad in [
        'XS0000000001,2030-06-10',
        'nope,2030-06-10,10:1',
        'XS0000000001,2030-13-10,10:1',
        'XS0000000001,2030-06-10,10',
        'XS0000000001,2030-06-10,0:1',
        'XS0000000001,2030-06-10,2:2',
      ]) {
        expect(
          () => parseManualSplits('# x\n$bad\n'),
          throwsA(
            isA<InvestException>()
                .having((e) => e.code, 'code', 'splits_file_invalid')
                .having((e) => e.message, 'message', contains('Line 2')),
          ),
          reason: bad,
        );
      }
    });
  });

  group('missing split hint', () {
    test(
      'a price drop near 10:1 between trades is flagged, also when sold',
      () {
        final m = matchQuantities([
          fill('BUY', '1', '1000', '2030-03-04T15:00:00Z'),
          fill('SELL', '1', '1000', '2030-04-04T15:00:00Z'),
          fill('BUY', '3', '103', '2030-07-01T15:00:00Z'),
          fill('SELL', '3', '110', '2030-08-01T15:00:00Z'),
        ]);
        final hint = m.possibleMissingSplits.single;
        expect(
          '${hint.fromDay} ${hint.toDay} ${hint.ratio}',
          '2030-04-04 2030-07-01 10:1',
        );
      },
    );

    test('a price rise near a 1:5 reverse split is flagged', () {
      final m = matchQuantities([
        fill('BUY', '10', '2', '2030-03-04T15:00:00Z'),
        fill('BUY', '1', '10.5', '2030-07-01T15:00:00Z'),
      ]);
      expect(m.possibleMissingSplits.single.ratio, '1:5');
    });

    test('no hint across an imported split, or for ordinary moves', () {
      final m = matchQuantities([
        fill('BUY', '1', '100', '2030-03-04T15:00:00Z'),
        fill(
          'SELL',
          '1',
          '100',
          '2030-06-03T12:00:00Z',
          fillType: 'STOCK_SPLIT',
        ),
        fill('BUY', '4', '25', '2030-06-03T12:00:00Z', fillType: 'STOCK_SPLIT'),
        fill('BUY', '1', '26', '2030-07-01T15:00:00Z'),
        fill('BUY', '1', '40', '2030-08-01T15:00:00Z'),
        fill('BUY', '1', '80', '2030-09-02T15:00:00Z'), // doubled: no hint
        fill('BUY', '1', '27', '2030-10-01T15:00:00Z'), // a third: no hint
      ]);
      expect(m.possibleMissingSplits, isEmpty);
    });
  });
}
