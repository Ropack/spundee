/// The yearly realised gains report (TREK-104, ADR-0022) as JSON, CSV and
/// a text table, written outside the repository.
library;

import 'dart:convert';

import 'cnb_rates.dart';
import 'decimal.dart';
import 'gains.dart';
import 'tax_calendar.dart';
import 'values.dart';

const gainsDisclaimer =
    'Not tax advice. A calculation aid built on the owner\'s own choices '
    '(ADR-0022) and on open legal questions '
    '(docs/research/cz-securities-tax.md section 12.5); check it with your '
    'tax adviser and against the broker\'s own statements.';

class GainsReport {
  GainsReport({
    required this.year,
    required this.matching,
    required this.rates,
    required this.settings,
    required this.generatedAt,
  }) : sales = [
         for (final s in matching.sales)
           if (s.tradeDay.year == year) s,
       ];

  final int year;
  final LotMatching matching;
  final CnbRates rates;
  final GainsSettings settings;
  final DateTime generatedAt;

  /// Sales whose trade day (Europe/Prague) is in [year].
  final List<SaleResult> sales;

  late final totals = {
    for (final m in ConversionMethod.values) m: YearTotals(year, m, sales),
  };

  /// Uniform rates the report uses: the sale year's (sale price and sale
  /// fees) and every purchase year's (cost and purchase fees), per currency.
  late final List<UniformRate> uniformRates = () {
    final keys = <(String, int)>{};
    for (final s in sales) {
      keys.add((s.fill.instrumentCurrency!, s.tradeDay.year));
      for (final l in s.lots) {
        keys.add((l.cost.currency, l.buyTradeDay.year));
        for (final f in l.buyFees) {
          if (f.value.currency != 'CZK') {
            keys.add((f.value.currency, l.buyTradeDay.year));
          }
        }
        for (final f in l.saleFees) {
          if (f.value.currency != 'CZK') {
            keys.add((f.value.currency, s.tradeDay.year));
          }
        }
      }
    }
    final list = keys.toList()
      ..sort((a, b) => a.$2 != b.$2 ? a.$2 - b.$2 : a.$1.compareTo(b.$1));
    return [for (final (c, y) in list) rates.uniform(c, y)];
  }();

  /// Warning codes, no values.
  List<String> get warnings => [
    if (uniformRates.any((r) => r.provisional)) 'uniform_rate_provisional',
    if (uniformRates.any((r) => r.source == 'computed'))
      'uniform_rate_not_published',
    if (uniformRates.any(
      (r) => r.computed != null && r.months == 12 && r.computed != r.rate,
    ))
      'uniform_rate_differs_from_computed',
    if (sales.expand((s) => s.lots).any((l) => l.timeTest.borderline))
      'borderline_time_test',
    if (matching.unclassifiedFees.isNotEmpty) 'unclassified_fees',
    if (sales.any((s) => marketOfTicker(s.fill.ticker) == null))
      'unknown_market_lag_assumed',
    if (totals.values.any((t) => t.largeExemptSales.isNotEmpty))
      'exempt_income_over_5m_report_duty',
    if (matching.possibleMissingSplits.isNotEmpty) 'possible_missing_split',
  ];

  Map<String, int> get counts {
    final lots = sales.expand((s) => s.lots).toList();
    return {
      'sales': sales.length,
      'matchedLots': lots.length,
      'exemptLots': lots.where((l) => l.exempt).length,
      'taxableLots': lots.where((l) => !l.exempt).length,
      'borderlineLots': lots.where((l) => l.timeTest.borderline).length,
      'manualSplits': matching.manualSplits.length,
      'possibleMissingSplits': matching.possibleMissingSplits.length,
    };
  }

  Map<String, Object?> toJson() => {
    'report': 'Realised gains of share and ETF sales, Trading 212',
    'disclaimer': gainsDisclaimer,
    'taxYear': year,
    'generatedAt': utcText(generatedAt),
    'settings': settings.toJson(),
    'notes': [
      'Trade day = Europe/Prague date of the fill; exchange rates of the '
          'trade day of each leg.',
      'Acquisition day for the time test = trade day + settlement lag in '
          'business days (an assumption; exchange holidays are not known). '
          'Sale day = trade day. Exempt only if the sale day is after the '
          'third anniversary of the acquisition day.',
      'Daily method: ČNB rate valid on the trade day. Uniform method: the '
          'uniform rate of each leg\'s year. One method for the whole tax '
          'year (§ 38 odst. 7); pick one.',
      'Average cost is shown for comparison only; the report uses FIFO.',
    ],
    'counts': counts,
    'warnings': warnings,
    'unclassifiedFees': matching.unclassifiedFees,
    'manualSplits': [for (final m in matching.manualSplits) m.toJson()],
    'possibleMissingSplits': [
      for (final p in matching.possibleMissingSplits) p.toJson(),
    ],
    'uniformRates': [for (final r in uniformRates) r.toJson()],
    'totals': {for (final e in totals.entries) e.key.name: e.value.toJson()},
    'sales': [for (final s in sales) s.toJson()],
  };

  String toJsonText() => const JsonEncoder.withIndent('  ').convert(toJson());

  /// One row per matched lot, both methods.
  String toCsv() {
    final header = [
      'saleFillId',
      'isin',
      'ticker',
      'saleTradeDay',
      'buyFillId',
      'buyTradeDay',
      'settlementLag',
      'acquisitionDay',
      'firstExemptDay',
      'holdingDays',
      'timeTest',
      'borderline',
      'quantity',
      'currency',
      'buyPrice',
      'salePrice',
      'cost',
      'proceeds',
      'buyFeesIncluded',
      'buyFeesExcluded',
      'saleFeesIncluded',
      'saleFeesExcluded',
      for (final m in ConversionMethod.values) ...[
        'buyRate_${m.name}',
        'saleRate_${m.name}',
        'costCzk_${m.name}',
        'proceedsCzk_${m.name}',
        'saleExpensesCzk_${m.name}',
        'gainCzk_${m.name}',
      ],
    ];
    final b = StringBuffer()..writeln(header.map(_csv).join(','));
    String fees(List<FeeShare> list, bool included) => list
        .where((f) => f.included == included)
        .map((f) => '${f.name} ${f.value.amount} ${f.value.currency}')
        .join('; ');
    for (final s in sales) {
      for (final l in s.lots) {
        final row = [
          s.fill.id,
          s.fill.isin,
          s.fill.ticker ?? '',
          '${s.tradeDay}',
          l.buyFillId,
          '${l.buyTradeDay}',
          '${l.settlementLag}',
          '${l.timeTest.acquisitionDay}',
          '${l.timeTest.firstExemptDay}',
          '${l.timeTest.holdingDays}',
          l.exempt ? 'exempt' : 'taxable',
          l.timeTest.borderline ? 'yes' : '',
          '${l.quantity}',
          l.cost.currency,
          '${l.buyPrice}',
          '${s.fill.price}',
          '${l.cost.amount}',
          '${l.proceeds.amount}',
          fees(l.buyFees, true),
          fees(l.buyFees, false),
          fees(l.saleFees, true),
          fees(l.saleFees, false),
          for (final m in ConversionMethod.values) ...[
            '${l.rates[m]}',
            '${s.saleRates[m]}',
            l.purchaseCostCzk(m).toFixed(2),
            l.proceeds.of(m).toFixed(2),
            l.saleExpensesCzk(m).toFixed(2),
            l.gainCzk(m).toFixed(2),
          ],
        ];
        b.writeln(row.map(_csv).join(','));
      }
    }
    return b.toString();
  }

  static String _csv(String v) =>
      RegExp(r'[",\n]').hasMatch(v) ? '"${v.replaceAll('"', '""')}"' : v;

  /// A plain text table for reading.
  String toText() {
    final b = StringBuffer()
      ..writeln('REALISED GAINS, TAX YEAR $year (Trading 212)')
      ..writeln(gainsDisclaimer)
      ..writeln(
        'Generated ${utcText(generatedAt)}. FIFO per ISIN. '
        'Currency conversion fee '
        '${settings.includeFxFee ? 'included' : 'excluded'}.',
      )
      ..writeln();
    String m2(Dec d) => d.toFixed(2).padLeft(14);
    for (final s in sales) {
      b.writeln(
        '${s.tradeDay}  SELL ${s.fill.quantity} ${s.fill.ticker ?? s.fill.isin}'
        ' @ ${s.fill.price} ${s.fill.instrumentCurrency}  (${s.fill.isin})',
      );
      b.writeln(
        '    buy day     acq. day    qty                 '
        'cost(daily)  proceeds(daily) gain(daily)    gain(uniform)  test',
      );
      for (final l in s.lots) {
        const d = ConversionMethod.daily;
        const u = ConversionMethod.uniform;
        b.writeln(
          '    ${l.buyTradeDay}  ${l.timeTest.acquisitionDay}  '
          '${'${l.quantity}'.padRight(18)}'
          '${m2(l.purchaseCostCzk(d))} ${m2(l.proceeds.of(d))} '
          '${m2(l.gainCzk(d))} ${m2(l.gainCzk(u))}  '
          '${l.exempt ? 'exempt' : 'taxable'}'
          '${l.timeTest.borderline ? ' BORDERLINE' : ''}',
        );
      }
      b.writeln();
    }
    for (final t in totals.values) {
      final j = t.toJson();
      final vt = j['valueTest']! as Map;
      final a2 = j['appendix2Reference']! as Map;
      final avg = j['averageCostComparison']! as Map;
      b
        ..writeln('TOTALS, ${t.method.name.toUpperCase()} METHOD (CZK)')
        ..writeln(
          '  Gross proceeds, all sales:              ${j['grossProceedsAll']}'
          '  (within 100 000: ${vt['allSalesWithinLimit']})',
        )
        ..writeln(
          '  Gross proceeds, not time-test exempt:   '
          '${j['grossProceedsNotTimeExempt']}'
          '  (within 100 000: ${vt['notTimeExemptWithinLimit']})',
        )
        ..writeln(
          '  Time-test exempt proceeds:              ${j['timeExemptProceeds']}',
        );
      if (j['cap2025'] case final Map<String, Object?> cap) {
        b.writeln(
          '  2025 cap 40 000 000 exceeded:           ${cap['exceeded']}',
        );
      }
      b
        ..writeln(
          '  Taxable gains / losses:                 '
          '${j['taxableGains']} / ${j['taxableLosses']}',
        )
        ..writeln(
          '  Net taxable (floored at 0):             '
          '${j['netTaxableFloored']}  (ignored loss ${j['ignoredLoss']})',
        )
        ..writeln(
          '  Příloha 2 type D reference: income ${a2['income']}, '
          'expenses ${a2['expenses']}',
        )
        ..writeln(
          '  Average cost comparison, gain of all sales: '
          '${avg['gainAllSales']} (FIFO ${avg['gainFifoAllSales']})',
        )
        ..writeln(
          '  Exempt income over 5 000 000 in one sale (§ 38v): '
          '${(j['largeExemptSales']! as List).length}',
        )
        ..writeln();
    }
    if (matching.manualSplits.isNotEmpty) {
      b.writeln("SPLITS FROM THE OWNER'S FILE (not in the broker history)");
      for (final m in matching.manualSplits) {
        b.writeln(
          '  ${m.split.isin} ${m.split.day} ${m.split.ratio}: open '
          '${m.openBefore} -> ${m.openAfter}',
        );
      }
      b.writeln();
    }
    if (matching.possibleMissingSplits.isNotEmpty) {
      b.writeln(
        'POSSIBLE MISSING SPLITS (price change near a split ratio, no split '
        'recorded; check and add to the splits file if real)',
      );
      for (final p in matching.possibleMissingSplits) {
        b.writeln('  ${p.isin} ${p.fromDay} -> ${p.toDay} about ${p.ratio}');
      }
      b.writeln();
    }
    b.writeln('UNIFORM RATES USED');
    for (final r in uniformRates) {
      b.writeln(
        '  ${r.year} ${r.currency}: ${r.rate} (${r.source}'
        '${r.computed != null ? ', computed ${r.computed} from ${r.months} months' : ''}'
        '${r.provisional ? ', PROVISIONAL' : ''})',
      );
    }
    if (warnings.isNotEmpty) {
      b
        ..writeln()
        ..writeln('WARNINGS: ${warnings.join(', ')}');
    }
    return b.toString();
  }
}
