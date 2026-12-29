/// Realised gains of share and ETF sales for a Czech tax year (TREK-104,
/// ADR-0022): FIFO lot matching per ISIN over the whole Trading 212
/// history, CZK conversion by the daily ČNB rate and by the uniform rate,
/// fees, the time test and the yearly totals.
///
/// This is a calculation aid, not tax advice.
library;

import 'cnb_rates.dart';
import 'decimal.dart';
import 'errors.dart';
import 'manual_splits.dart';
import 'tax_calendar.dart';
import 'values.dart';

/// How foreign amounts become CZK (§ 38 odst. 1 písm. b) ZDP); one method
/// for all items of a tax year.
enum ConversionMethod {
  /// ČNB rate valid on the trade day (Europe/Prague) of each leg.
  daily,

  /// Uniform rate of the tax year of each leg (purchase leg: the purchase
  /// year's rate, NSS 2 Afs 4/2019).
  uniform,
}

/// How a charge is treated.
enum FeeTreatment {
  /// Added to the purchase cost of the lot.
  purchaseCost,

  /// Deducted as an expense of the sale.
  saleExpense,

  /// Currency conversion fee: shown separately; included only when
  /// [GainsSettings.includeFxFee] is set.
  currencyConversion,

  /// Not recognised for its side: shown, never included, and reported.
  unclassified,
}

/// Classifies a Trading 212 charge by name and trade side (ADR-0022, owner
/// decision 5): commission, stamp duty (UK SDRT) and the French FTT on a
/// buy are purchase cost; commission and FINRA/SEC fees on a sale are sale
/// expenses; the currency conversion fee is separate.
FeeTreatment classifyFee(String name, {required bool buy}) {
  final n = name.toUpperCase();
  if (n == 'CURRENCY_CONVERSION_FEE') return FeeTreatment.currencyConversion;
  if (n.startsWith('COMMISSION')) {
    return buy ? FeeTreatment.purchaseCost : FeeTreatment.saleExpense;
  }
  if (buy && (n.startsWith('STAMP_DUTY') || n == 'FRENCH_TRANSACTION_TAX')) {
    return FeeTreatment.purchaseCost;
  }
  if (!buy && (n.startsWith('FINRA') || n.startsWith('SEC_'))) {
    return FeeTreatment.saleExpense;
  }
  return FeeTreatment.unclassified;
}

class GainsSettings {
  const GainsSettings({
    this.includeFxFee = false,
    this.lags = const SettlementLags(),
    this.borderlineDays = 3,
  });

  /// Count the currency conversion fee as purchase cost and sale expense.
  final bool includeFxFee;
  final SettlementLags lags;

  /// Sales within this many business days of the first exempt day are
  /// flagged borderline.
  final int borderlineDays;

  bool includes(FeeTreatment t) => switch (t) {
    FeeTreatment.purchaseCost || FeeTreatment.saleExpense => true,
    FeeTreatment.currencyConversion => includeFxFee,
    FeeTreatment.unclassified => false,
  };

  Map<String, Object?> toJson() => {
    'matching': 'FIFO per ISIN',
    'includeCurrencyConversionFee': includeFxFee,
    'settlementLagBusinessDays': lags.toJson(),
    'borderlineBusinessDays': borderlineDays,
  };
}

/// One charge of a fill.
class FillCharge {
  /// The sign of [amount] is dropped: the sources give charges negative.
  FillCharge(this.name, this.currency, Dec amount) : amount = amount.abs();

  final String name;
  final String currency;

  /// Without sign.
  final Dec amount;
}

/// A fill from the store (`InvestStore.list(HistoryKind.trade)`).
class Fill {
  Fill({
    required this.id,
    required this.side,
    required this.fillType,
    required this.isin,
    required this.quantity,
    required this.filledAt,
    this.ticker,
    this.name,
    this.price,
    this.instrumentCurrency,
    this.accountCurrency,
    this.netValue,
    this.realisedPnl,
    this.charges = const [],
  });

  factory Fill.fromRow(Map<String, Object?> row) {
    Dec? dec(String key) {
      final v = row[key];
      return v == null ? null : Dec.parse('$v');
    }

    final accountCurrency = row['accountCurrency'] as String?;
    return Fill(
      id: '${row['id']}',
      side: '${row['side']}',
      fillType: '${row['fillType']}',
      isin: '${row['isin']}',
      ticker: row['ticker'] as String?,
      name: row['name'] as String?,
      quantity: Dec.parse('${row['quantity']}'),
      price: dec('price'),
      instrumentCurrency: row['instrumentCurrency'] as String?,
      accountCurrency: accountCurrency,
      netValue: dec('netValue'),
      realisedPnl: dec('realisedPnl'),
      filledAt: parseApiTime('${row['filledAt']}'),
      charges: [
        for (final c in (row['charges'] as List? ?? const []))
          if (c is Map)
            FillCharge('${c['name']}', switch (c['currency']) {
              final String currency => currency,
              _ => throw InvestException(
                'missing_charge_currency',
                'Fill ${row['id']} has a charge "${c['name']}" without a '
                    'currency; it is not guessed.',
              ),
            }, Dec.parse('${c['amount']}')),
      ],
    );
  }

  final String id;
  final String side;
  final String fillType;
  final String isin;
  final String? ticker;
  final String? name;
  final Dec quantity;
  final Dec? price;
  final String? instrumentCurrency;
  final String? accountCurrency;
  final Dec? netValue;
  final Dec? realisedPnl;
  final DateTime filledAt;
  final List<FillCharge> charges;

  bool get isBuy => side == 'BUY';
  Day get tradeDay => pragueDay(filledAt);
}

/// An amount in one currency with its CZK value per method.
class Converted {
  Converted(this.currency, this.amount, this.czk);

  final String currency;
  final Dec amount;
  final Map<ConversionMethod, Dec> czk;

  Dec of(ConversionMethod m) => czk[m]!;
}

/// A charge share of one matched lot or sale.
class FeeShare {
  FeeShare(this.name, this.treatment, this.included, this.value);

  final String name;
  final FeeTreatment treatment;
  final bool included;
  final Converted value;

  Map<String, Object?> toJson() => {
    'name': name,
    'treatment': treatment.name,
    'included': included,
    'currency': value.currency,
    'amount': value.amount.toString(),
    for (final m in ConversionMethod.values)
      'czk_${m.name}': value.of(m).toString(),
  };
}

/// The part of one buy lot that one sale closes.
class MatchedLot {
  MatchedLot({
    required this.buyFillId,
    required this.buyTradeDay,
    required this.settlementLag,
    required this.timeTest,
    required this.quantity,
    required this.buyPrice,
    required this.cost,
    required this.buyFees,
    required this.proceeds,
    required this.saleFees,
    required this.rates,
  });

  final String buyFillId;
  final Day buyTradeDay;
  final int settlementLag;
  final TimeTest timeTest;
  final Dec quantity;
  final Dec buyPrice;

  /// Buy price × quantity in the instrument currency, and in CZK.
  final Converted cost;
  final List<FeeShare> buyFees;

  /// Sale price × quantity, and in CZK.
  final Converted proceeds;
  final List<FeeShare> saleFees;

  /// Rate per method used for the purchase leg (CZK per unit).
  final Map<ConversionMethod, Dec> rates;

  bool get exempt => timeTest.exempt;

  Dec purchaseCostCzk(ConversionMethod m) =>
      cost.of(m) +
      sumDec(buyFees.where((f) => f.included).map((f) => f.value.of(m)));

  Dec saleExpensesCzk(ConversionMethod m) =>
      sumDec(saleFees.where((f) => f.included).map((f) => f.value.of(m)));

  Dec gainCzk(ConversionMethod m) =>
      proceeds.of(m) - purchaseCostCzk(m) - saleExpensesCzk(m);

  Map<String, Object?> toJson() => {
    'buyFillId': buyFillId,
    'buyTradeDay': '$buyTradeDay',
    'settlementLag': settlementLag,
    'acquisitionDay': '${timeTest.acquisitionDay}',
    'firstExemptDay': '${timeTest.firstExemptDay}',
    'holdingDays': timeTest.holdingDays,
    'timeTest': timeTest.exempt ? 'exempt' : 'taxable',
    'borderline': timeTest.borderline,
    'quantity': quantity.toString(),
    'buyPrice': buyPrice.toString(),
    'currency': cost.currency,
    'cost': cost.amount.toString(),
    'proceeds': proceeds.amount.toString(),
    'buyFees': [for (final f in buyFees) f.toJson()],
    'saleFees': [for (final f in saleFees) f.toJson()],
    for (final m in ConversionMethod.values) ...{
      'rate_${m.name}': rates[m].toString(),
      'costCzk_${m.name}': purchaseCostCzk(m).toString(),
      'proceedsCzk_${m.name}': proceeds.of(m).toString(),
      'saleExpensesCzk_${m.name}': saleExpensesCzk(m).toString(),
      'gainCzk_${m.name}': gainCzk(m).toString(),
    },
  };
}

/// One sale fill and the lots it closes.
class SaleResult {
  SaleResult({
    required this.fill,
    required this.lots,
    required this.saleRates,
    required this.averageCostGain,
  });

  final Fill fill;
  final List<MatchedLot> lots;
  final Map<ConversionMethod, Dec> saleRates;

  /// Gain if the cost were the weighted average cost of the position
  /// (comparison only, ADR-0022 decision 1).
  final Map<ConversionMethod, Dec> averageCostGain;

  Day get tradeDay => fill.tradeDay;

  Dec proceedsCzk(ConversionMethod m, {bool? exempt}) => sumDec(
    lots
        .where((l) => exempt == null || l.exempt == exempt)
        .map((l) => l.proceeds.of(m)),
  );

  Dec gainCzk(ConversionMethod m, {bool? exempt}) => sumDec(
    lots
        .where((l) => exempt == null || l.exempt == exempt)
        .map((l) => l.gainCzk(m)),
  );

  Map<String, Object?> toJson() => {
    'saleFillId': fill.id,
    'isin': fill.isin,
    'ticker': fill.ticker,
    'name': fill.name,
    'tradeDay': '$tradeDay',
    'filledAt': utcText(fill.filledAt),
    'quantity': fill.quantity.toString(),
    'price': fill.price.toString(),
    'currency': fill.instrumentCurrency,
    'broker': {
      'accountCurrency': fill.accountCurrency,
      'netValue': fill.netValue?.toString(),
      'realisedPnl': fill.realisedPnl?.toString(),
    },
    for (final m in ConversionMethod.values) ...{
      'rate_${m.name}': saleRates[m].toString(),
      'proceedsCzk_${m.name}': proceedsCzk(m).toString(),
      'gainCzk_${m.name}': gainCzk(m).toString(),
      'averageCostGainCzk_${m.name}': averageCostGain[m].toString(),
    },
    'lots': [for (final l in lots) l.toJson()],
  };
}

/// An open lot after matching.
class OpenLot {
  OpenLot(this.isin, this.ticker, this.buyFillId, this.tradeDay, this.quantity);

  final String isin;
  final String? ticker;
  final String buyFillId;
  final Day tradeDay;
  final Dec quantity;
}

/// Everything matched over the whole history.
class LotMatching {
  LotMatching(
    this.sales,
    this.openLots,
    this.unclassifiedFees, {
    this.manualSplits = const [],
    this.possibleMissingSplits = const [],
  });

  /// The owner's splits and the open quantity each one changed.
  final List<AppliedManualSplit> manualSplits;

  /// Neighbouring trades of one ISIN whose prices differ by about a common
  /// split ratio with no split between them: a hint that a split is
  /// missing, also for positions sold in full (`positions-check` cannot see
  /// those).
  final List<PossibleMissingSplit> possibleMissingSplits;

  final List<SaleResult> sales;
  final List<OpenLot> openLots;

  /// Charge names (with side) that [classifyFee] does not know, with
  /// counts; they are excluded from every figure.
  final Map<String, int> unclassifiedFees;

  /// Open quantity per ISIN.
  Map<String, Dec> get openQuantities {
    final result = <String, Dec>{};
    for (final l in openLots) {
      result[l.isin] = (result[l.isin] ?? Dec.zero) + l.quantity;
    }
    return result;
  }
}

/// A [ManualSplit] as the matching applied it.
class AppliedManualSplit {
  AppliedManualSplit(this.split, this.openBefore, this.openAfter);

  final ManualSplit split;

  /// Open quantity of the ISIN just before and after the split; both zero
  /// when nothing was held.
  final Dec openBefore;
  final Dec openAfter;

  Map<String, Object?> toJson() => {
    ...split.toJson(),
    'openBefore': openBefore.toString(),
    'openAfter': openAfter.toString(),
  };
}

/// Two neighbouring trades of one ISIN whose split-adjusted prices differ
/// by about [ratio] (for example 10 for a 10:1 split that is missing).
class PossibleMissingSplit {
  PossibleMissingSplit(this.isin, this.fromDay, this.toDay, this.ratio);

  final String isin;
  final Day fromDay;
  final Day toDay;

  /// The common split ratio the price change is close to; below 1 for a
  /// price that rose (a reverse split).
  final String ratio;

  Map<String, Object?> toJson() => {
    'isin': isin,
    'fromDay': '$fromDay',
    'toDay': '$toDay',
    'ratio': ratio,
  };
}

/// Split ratios checked by the missing split hint. 2 and 3 are left out:
/// prices often double or triple between two trades months apart, and on
/// real data those were all false hints.
const _commonSplitRatios = [4, 5, 6, 8, 10, 15, 20, 25, 30, 50, 100];

/// The common split ratio [before] / [after] is within 10 % of, if any; a
/// negative result means the price rose (a reverse split).
int? _nearSplitRatio(Dec before, Dec after) {
  final b = double.tryParse('$before') ?? 0;
  final a = double.tryParse('$after') ?? 0;
  if (a <= 0 || b <= 0) return null;
  final r = b / a;
  final n = r >= 1 ? r : 1 / r;
  for (final k in _commonSplitRatios) {
    if ((n - k).abs() <= k * 0.1) return r >= 1 ? k : -k;
  }
  return null;
}

/// An amount of a lot that is consumed in proportion to quantity; the last
/// part takes the remainder, so the parts add up exactly.
class _Pool {
  _Pool(this.amount);

  Dec amount;

  Dec take(Dec quantity, Dec remainingQuantity) {
    if (quantity == remainingQuantity) {
      final all = amount;
      amount = Dec.zero;
      return all;
    }
    final part = amount * quantity / remainingQuantity;
    amount -= part;
    return part;
  }
}

class _LotFee {
  _LotFee(this.name, this.currency, this.treatment, Dec amount)
    : pool = _Pool(amount);

  final String name;
  final String currency;
  final FeeTreatment treatment;
  final _Pool pool;
}

class _Lot {
  _Lot(this.fill, this.lag, this.acquisitionDay, this.price, this.fees)
    : remaining = fill.quantity,
      cost = _Pool(fill.price! * fill.quantity);

  final Fill fill;
  final int lag;
  final Day acquisitionDay;
  final Dec price;
  final List<_LotFee> fees;
  final _Pool cost;
  Dec remaining;
}

/// The weighted average cost pool of one ISIN, per method. Buys are
/// converted to CZK only when a sale needs the pool, so an open buy never
/// needs an exchange rate.
class _AveragePool {
  Dec quantity = Dec.zero;
  final cost = {for (final m in ConversionMethod.values) m: Dec.zero};
  final pending = <({String currency, Dec amount, Day day})>[];
}

/// Matches every sale to buy lots, FIFO per ISIN, over [fills] (the whole
/// history up to the end of the report year, any order). Exchange rates are
/// needed only for sales and the lots they close: a buy that is still open
/// is never converted. Throws `unmatched_sale` when a sale has no open
/// lot left (incomplete history: zero cost is never assumed),
/// `split_mismatch` when a split does not fit the open position,
/// `unsupported_fill_type` for fill types other than `TRADE` and
/// `STOCK_SPLIT`, `missing_price` for a trade without a price.
///
/// [manualSplits] are the owner's splits the history lacks; each applies
/// before the fills of its day. One that duplicates an imported split (same
/// ISIN within 7 days) or another manual split throws `split_duplicate`.
LotMatching matchLots(
  Iterable<Fill> fills,
  CnbRates rates, {
  GainsSettings settings = const GainsSettings(),
  List<ManualSplit> manualSplits = const [],
}) => _matchLots(fills, rates, settings, manualSplits);

/// Matches like [matchLots] but converts nothing to CZK, so it needs no
/// exchange rate: every CZK value in the result is zero. Use it for the open
/// quantities only (the positions check).
LotMatching matchQuantities(
  Iterable<Fill> fills, {
  List<ManualSplit> manualSplits = const [],
}) => _matchLots(fills, null, const GainsSettings(), manualSplits);

LotMatching _matchLots(
  Iterable<Fill> fills,
  CnbRates? rates,
  GainsSettings settings,
  List<ManualSplit> manualSplits,
) {
  final ordered = fills.toList()
    ..sort((a, b) {
      final t = a.filledAt.compareTo(b.filledAt);
      return t != 0 ? t : a.id.compareTo(b.id);
    });

  Map<ConversionMethod, Dec> ratesFor(String currency, Day day) => rates == null
      ? {for (final m in ConversionMethod.values) m: Dec.zero}
      : {
          ConversionMethod.daily: rates.daily(currency, day),
          ConversionMethod.uniform: rates.uniform(currency, day.year).rate,
        };

  Converted convert(String currency, Dec amount, Day day) {
    final r = ratesFor(currency, day);
    return Converted(currency, amount, {
      for (final e in r.entries) e.key: amount * e.value,
    });
  }

  final lots = <String, List<_Lot>>{};
  final averages = <String, _AveragePool>{};
  final sales = <SaleResult>[];
  final unclassified = <String, int>{};

  // Splits come as a SELL and a BUY fill of type STOCK_SPLIT on the same
  // day; they are applied together at the first of them.
  final splitGroups = <String, List<Fill>>{};
  for (final f in ordered.where((f) => f.fillType == 'STOCK_SPLIT')) {
    splitGroups.putIfAbsent('${f.isin}|${f.tradeDay}', () => []).add(f);
  }
  final appliedSplits = <String>{};

  // The owner's splits, checked against the imported ones and each other.
  final manual = [...manualSplits]..sort((a, b) => a.day.compareTo(b.day));
  for (var i = 0; i < manual.length; i++) {
    final m = manual[i];
    bool near(Day d) => d.daysUntil(m.day).abs() <= 7;
    final imported = splitGroups.values.any(
      (g) => g.first.isin == m.isin && near(g.first.tradeDay),
    );
    final twice = manual.take(i).any((o) => o.isin == m.isin && near(o.day));
    if (imported || twice) {
      throw InvestException(
        'split_duplicate',
        'The splits file has a split of ${m.isin} on ${m.day} that '
            '${imported ? 'the imported history already has' : 'it lists twice'}'
            ' (within 7 days). Remove it from the splits file.',
      );
    }
  }
  final appliedManual = <AppliedManualSplit>[];
  var nextManual = 0;

  // Missing split hint: the last trade price per ISIN and the split factor
  // since that trade.
  final lastTrade = <String, ({Dec price, String? currency, Day day})>{};
  final factorSince = <String, Dec>{};
  final possible = <PossibleMissingSplit>[];

  void refreshPool(String isin) {
    final pool = averages[isin];
    if (pool != null) {
      pool.quantity = sumDec((lots[isin] ?? []).map((l) => l.remaining));
    }
  }

  void applyManual(ManualSplit m) {
    final open = lots[m.isin] ?? [];
    final before = sumDec(open.map((l) => l.remaining));
    final after = before * m.newShares / m.oldShares;
    if (before.isPositive) _scaleLots(open, before, after);
    refreshPool(m.isin);
    factorSince[m.isin] =
        (factorSince[m.isin] ?? Dec.one) * m.newShares / m.oldShares;
    appliedManual.add(AppliedManualSplit(m, before, after));
  }

  for (final fill in ordered) {
    while (nextManual < manual.length &&
        !(fill.tradeDay < manual[nextManual].day)) {
      applyManual(manual[nextManual++]);
    }
    switch (fill.fillType) {
      case 'STOCK_SPLIT':
        final key = '${fill.isin}|${fill.tradeDay}';
        if (appliedSplits.add(key)) {
          final group = splitGroups[key]!;
          _applySplit(fill.isin, group, lots[fill.isin] ?? []);
          refreshPool(fill.isin);
          final out = sumDec(
            group.where((f) => !f.isBuy).map((f) => f.quantity),
          );
          final into = sumDec(
            group.where((f) => f.isBuy).map((f) => f.quantity),
          );
          factorSince[fill.isin] =
              (factorSince[fill.isin] ?? Dec.one) * into / out;
        }
        continue;
      case 'TRADE':
        break;
      default:
        throw InvestException(
          'unsupported_fill_type',
          'Fill ${fill.id} has the fill type "${fill.fillType}", which the '
              'gains report does not handle yet.',
        );
    }
    final price = fill.price;
    final currency = fill.instrumentCurrency;
    if (price == null || currency == null) {
      throw InvestException(
        'missing_price',
        'Fill ${fill.id} has no price or instrument currency.',
      );
    }
    final day = fill.tradeDay;
    final last = lastTrade[fill.isin];
    if (last != null && last.currency == currency) {
      final k = _nearSplitRatio(
        last.price / (factorSince[fill.isin] ?? Dec.one),
        price,
      );
      if (k != null) {
        possible.add(
          PossibleMissingSplit(
            fill.isin,
            last.day,
            day,
            k > 0 ? '$k:1' : '1:${-k}',
          ),
        );
      }
    }
    lastTrade[fill.isin] = (price: price, currency: currency, day: day);
    factorSince[fill.isin] = Dec.one;
    for (final c in fill.charges) {
      if (classifyFee(c.name, buy: fill.isBuy) == FeeTreatment.unclassified) {
        final k = '${fill.side} ${c.name}';
        unclassified[k] = (unclassified[k] ?? 0) + 1;
      }
    }

    if (fill.isBuy) {
      final market = marketOfTicker(fill.ticker);
      final lag = settings.lags.lagFor(market, day);
      final lot = _Lot(fill, lag, day.addBusinessDays(lag), price, [
        for (final c in fill.charges)
          _LotFee(c.name, c.currency, classifyFee(c.name, buy: true), c.amount),
      ]);
      lots.putIfAbsent(fill.isin, () => []).add(lot);
      final pool = averages.putIfAbsent(fill.isin, _AveragePool.new);
      pool.quantity += fill.quantity;
      pool.pending.add((
        currency: currency,
        amount: price * fill.quantity,
        day: day,
      ));
      for (final f in lot.fees.where((f) => settings.includes(f.treatment))) {
        pool.pending.add((
          currency: f.currency,
          amount: f.pool.amount,
          day: day,
        ));
      }
      continue;
    }

    // A sale: close lots oldest first.
    final open = lots[fill.isin] ?? [];
    var left = fill.quantity;
    final saleFeePools = [
      for (final c in fill.charges)
        _LotFee(c.name, c.currency, classifyFee(c.name, buy: false), c.amount),
    ];
    var saleLeft = fill.quantity;
    final matched = <MatchedLot>[];
    while (left.isPositive) {
      if (open.isEmpty) {
        throw InvestException(
          'unmatched_sale',
          'Sale ${fill.id} (${fill.isin}, $day) sells $left more than the '
              'open buy lots hold. The history is incomplete or a corporate '
              'action is missing; zero cost is never assumed.',
        );
      }
      final lot = open.first;
      final q = Dec.min(left, lot.remaining);
      final buyDay = lot.fill.tradeDay;
      final buyCurrency = lot.fill.instrumentCurrency!;
      final costPart = lot.cost.take(q, lot.remaining);
      final buyFees = [
        for (final f in lot.fees)
          FeeShare(
            f.name,
            f.treatment,
            settings.includes(f.treatment),
            convert(f.currency, f.pool.take(q, lot.remaining), buyDay),
          ),
      ];
      final saleFees = [
        for (final f in saleFeePools)
          FeeShare(
            f.name,
            f.treatment,
            settings.includes(f.treatment),
            convert(f.currency, f.pool.take(q, saleLeft), day),
          ),
      ];
      matched.add(
        MatchedLot(
          buyFillId: lot.fill.id,
          buyTradeDay: buyDay,
          settlementLag: lot.lag,
          timeTest: TimeTest.of(
            acquisitionDay: lot.acquisitionDay,
            saleDay: day,
            borderlineDays: settings.borderlineDays,
          ),
          quantity: q,
          buyPrice: lot.price,
          cost: convert(buyCurrency, costPart, buyDay),
          buyFees: buyFees,
          proceeds: convert(currency, price * q, day),
          saleFees: saleFees,
          rates: ratesFor(buyCurrency, buyDay),
        ),
      );
      lot.remaining -= q;
      saleLeft -= q;
      left -= q;
      if (lot.remaining.isZero) open.removeAt(0);
    }

    // Average cost comparison.
    final pool = averages[fill.isin]!;
    for (final p in pool.pending) {
      final c = convert(p.currency, p.amount, p.day);
      for (final m in ConversionMethod.values) {
        pool.cost[m] = pool.cost[m]! + c.of(m);
      }
    }
    pool.pending.clear();
    final averageGain = <ConversionMethod, Dec>{};
    final closesPool = fill.quantity == pool.quantity;
    for (final m in ConversionMethod.values) {
      final costShare = closesPool
          ? pool.cost[m]!
          : pool.cost[m]! * fill.quantity / pool.quantity;
      pool.cost[m] = pool.cost[m]! - costShare;
      final proceeds = sumDec(matched.map((l) => l.proceeds.of(m)));
      final expenses = sumDec(matched.map((l) => l.saleExpensesCzk(m)));
      averageGain[m] = proceeds - expenses - costShare;
    }
    pool.quantity -= fill.quantity;

    sales.add(
      SaleResult(
        fill: fill,
        lots: matched,
        saleRates: ratesFor(currency, day),
        averageCostGain: averageGain,
      ),
    );
  }

  while (nextManual < manual.length) {
    applyManual(manual[nextManual++]);
  }

  return LotMatching(
    sales,
    [
      for (final e in lots.entries)
        for (final l in e.value)
          if (l.remaining.isPositive)
            OpenLot(
              e.key,
              l.fill.ticker,
              l.fill.id,
              l.fill.tradeDay,
              l.remaining,
            ),
    ],
    unclassified,
    manualSplits: appliedManual,
    possibleMissingSplits: possible,
  );
}

/// Applies a split: the open quantity must equal the split's SELL quantity;
/// every open lot is scaled by BUY / SELL and keeps its cost, fees and
/// acquisition day (§ 4 odst. 1 písm. u): an exchange of a share by the
/// issuer does not interrupt the time test). The last lot takes the
/// remainder, so the new total is exactly the BUY quantity.
void _applySplit(String isin, List<Fill> group, List<_Lot> open) {
  final out = sumDec(group.where((f) => !f.isBuy).map((f) => f.quantity));
  final into = sumDec(group.where((f) => f.isBuy).map((f) => f.quantity));
  final held = sumDec(open.map((l) => l.remaining));
  if (!out.isPositive || !into.isPositive || out != held) {
    throw InvestException(
      'split_mismatch',
      'The split of $isin on ${group.first.tradeDay} removes $out and adds '
          '$into shares, but $held are open.',
    );
  }
  _scaleLots(open, out, into);
}

/// Scales the open lots from [out] to [into] shares in total, keeping cost,
/// fees and acquisition day; the last lot takes the remainder.
void _scaleLots(List<_Lot> open, Dec out, Dec into) {
  var assigned = Dec.zero;
  for (var i = 0; i < open.length; i++) {
    final lot = open[i];
    lot.remaining = i == open.length - 1
        ? into - assigned
        : lot.remaining * into / out;
    assigned += lot.remaining;
  }
}

/// Totals of one tax year under one conversion method.
class YearTotals {
  YearTotals(this.year, this.method, this.sales);

  static final valueTestLimit = Dec.fromInt(100000);
  static final cap2025 = Dec.fromInt(40000000);
  static final reportingLimit = Dec.fromInt(5000000);

  final int year;
  final ConversionMethod method;
  final List<SaleResult> sales;

  Iterable<MatchedLot> get _lots => sales.expand((s) => s.lots);

  Dec get grossProceedsAll => sumDec(_lots.map((l) => l.proceeds.of(method)));

  Dec get grossProceedsNotTimeExempt =>
      sumDec(_lots.where((l) => !l.exempt).map((l) => l.proceeds.of(method)));

  Dec get timeExemptProceeds =>
      sumDec(_lots.where((l) => l.exempt).map((l) => l.proceeds.of(method)));

  /// Taxable result per sale (its lots not exempt by the time test).
  Iterable<Dec> get _taxableSaleGains => sales
      .where((s) => s.lots.any((l) => !l.exempt))
      .map((s) => s.gainCzk(method, exempt: false));

  Dec get taxableGains => sumDec(_taxableSaleGains.where((g) => g.isPositive));

  Dec get taxableLosses => sumDec(_taxableSaleGains.where((g) => g.isNegative));

  Dec get netTaxable => taxableGains + taxableLosses;

  /// Income for příloha č. 2 (type D): proceeds not exempt by the time
  /// test.
  Dec get taxableIncome => grossProceedsNotTimeExempt;

  /// Expenses of those lots (purchase cost and sale expenses).
  Dec get taxableExpenses => sumDec(
    _lots
        .where((l) => !l.exempt)
        .map((l) => l.purchaseCostCzk(method) + l.saleExpensesCzk(method)),
  );

  /// Sales whose time-test-exempt proceeds alone exceed 5 000 000 Kč
  /// (§ 38v reminder: each income is assessed separately).
  List<SaleResult> get largeExemptSales => [
    for (final s in sales)
      if (s.proceedsCzk(method, exempt: true) > reportingLimit) s,
  ];

  Map<String, Object?> toJson() {
    String money(Dec d) => d.toFixed(2);
    final net = netTaxable;
    return {
      'method': method.name,
      'sales': sales.length,
      'matchedLots': _lots.length,
      'exemptLots': _lots.where((l) => l.exempt).length,
      'borderlineLots': _lots.where((l) => l.timeTest.borderline).length,
      'grossProceedsAll': money(grossProceedsAll),
      'grossProceedsNotTimeExempt': money(grossProceedsNotTimeExempt),
      'valueTest': {
        'limit': money(valueTestLimit),
        'allSalesWithinLimit': grossProceedsAll <= valueTestLimit,
        'notTimeExemptWithinLimit':
            grossProceedsNotTimeExempt <= valueTestLimit,
        'note':
            'Open question: do time-test-exempt proceeds count towards the '
            '100 000 Kč? Both totals are shown; the adviser decides. Within '
            'the limit, all of the year\'s sales are exempt (all or nothing).',
      },
      'timeExemptProceeds': money(timeExemptProceeds),
      if (year == 2025)
        'cap2025': {
          'limit': money(cap2025),
          'timeExemptProceeds': money(timeExemptProceeds),
          'exceeded': timeExemptProceeds > cap2025,
        },
      'taxableGains': money(taxableGains),
      'taxableLosses': money(taxableLosses),
      'netTaxable': money(net),
      'netTaxableFloored': money(Dec.max(net, Dec.zero)),
      'ignoredLoss': money(net.isNegative ? -net : Dec.zero),
      'appendix2Reference': {
        'note':
            'Values for příloha č. 2, oddíl 2, type D, if neither exemption '
            'applies. For reference only, not a filled form.',
        'income': money(taxableIncome),
        'expenses': money(Dec.min(taxableExpenses, taxableIncome)),
        'expensesUncapped': money(taxableExpenses),
      },
      'largeExemptSales': [for (final s in largeExemptSales) s.fill.id],
      'averageCostComparison': {
        'gainAllSales': money(
          sumDec(sales.map((s) => s.averageCostGain[method]!)),
        ),
        'gainFifoAllSales': money(sumDec(sales.map((s) => s.gainCzk(method)))),
      },
    };
  }
}
