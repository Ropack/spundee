/// Maps Trading 212 API history items to normalised rows (ADR-0020).
///
/// Field names follow the Public API v0 docs (checked 2026-12-11). A field
/// the mapping needs but cannot find fails with `unexpected_item`, so a
/// changed API is noticed instead of silently storing empty rows. The raw
/// item is always kept by the store as well.
library;

import 'errors.dart';
import 'models.dart';
import 'values.dart';

/// Maps one item of `GET /equity/history/orders`. Returns `null` for an
/// order without a fill (nothing was traded); the raw item is still kept.
HistoryRow? tradeFromApi(Map<String, Object?> item) {
  final order = _object(item, 'order');
  final fill = item['fill'];
  if (fill == null) return null;
  if (fill is! Map) _bad('fill', 'an object');
  final f = fill.cast<String, Object?>();
  final instrument = _optionalObject(order, 'instrument');
  final wallet = _optionalObject(f, 'walletImpact');

  final fillId = _id(f, 'id');
  final side = _string(order, 'side');
  if (side != 'BUY' && side != 'SELL') _bad('order.side', 'BUY or SELL');
  final isin = _string(instrument ?? const {}, 'isin');
  final quantity = absDecimalText(_number(f, 'quantity'));
  final filledAt = parseApiTime(_string(f, 'filledAt'));

  final charges = <Charge>[
    for (final tax in _optionalList(wallet, 'taxes'))
      if (tax is Map)
        Charge(
          name: _string(tax.cast(), 'name'),
          amount: decimalText(_number(tax.cast(), 'quantity')),
          currency: _optionalString(tax.cast(), 'currency'),
        ),
  ];

  return HistoryRow(
    kind: HistoryKind.trade,
    source: Source.api,
    apiKey: fillId,
    altCsvId: _optionalId(order, 'id') == null
        ? null
        : 'EOF${_optionalId(order, 'id')}',
    matchKey: tradeMatchKey(
      isin: isin,
      side: side,
      quantity: quantity,
      filledAtSecond: secondText(filledAt),
    ),
    charges: charges,
    fields: {
      'apiOrderId': _optionalId(order, 'id'),
      'side': side,
      'fillType': _optionalString(f, 'type') ?? 'TRADE',
      'orderType': _optionalString(order, 'type'),
      'ticker':
          _optionalString(instrument, 'ticker') ??
          _optionalString(order, 'ticker'),
      'isin': isin,
      'name': _optionalString(instrument, 'name'),
      'quantity': quantity,
      'price': _optionalDecimal(f, 'price'),
      'instrumentCurrency':
          _optionalString(instrument, 'currency') ??
          _optionalString(order, 'currency'),
      'accountCurrency': _optionalString(wallet, 'currency'),
      'fxRate': _optionalDecimal(wallet, 'fxRate'),
      'netValue': _optionalDecimal(wallet, 'netValue'),
      'realisedPnl': _optionalDecimal(wallet, 'realisedProfitLoss'),
      'filledAt': utcText(filledAt),
    },
  );
}

/// Maps one item of `GET /equity/history/dividends`.
HistoryRow dividendFromApi(Map<String, Object?> item) {
  final instrument = _optionalObject(item, 'instrument');
  final reference = _string(item, 'reference');
  final isin = _string(instrument ?? const {}, 'isin');
  final paidOn = parseApiTime(_string(item, 'paidOn'));
  final quantity = absDecimalText(_number(item, 'quantity'));
  return HistoryRow(
    kind: HistoryKind.dividend,
    source: Source.api,
    apiKey: reference,
    matchKey: dividendMatchKey(
      isin: isin,
      paidOnDay: utcText(paidOn).substring(0, 10),
      quantity: quantity,
    ),
    fields: {
      'type': _optionalString(item, 'type'),
      'ticker':
          _optionalString(instrument, 'ticker') ??
          _optionalString(item, 'ticker'),
      'isin': isin,
      'name': _optionalString(instrument, 'name'),
      'quantity': quantity,
      'grossPerShare': _optionalDecimal(item, 'grossAmountPerShare'),
      'instrumentCurrency':
          _optionalString(item, 'tickerCurrency') ??
          _optionalString(instrument, 'currency'),
      'amount': decimalText(_number(item, 'amount')),
      'currency': _optionalString(item, 'currency'),
      'amountInEuro': _optionalDecimal(item, 'amountInEuro'),
      'withholdingTax': null,
      'withholdingTaxCurrency': null,
      'paidAt': utcText(paidOn),
    },
  );
}

/// Maps one item of `GET /equity/history/transactions`.
HistoryRow transactionFromApi(Map<String, Object?> item) {
  final reference = _string(item, 'reference');
  final type = _string(item, 'type');
  final amount = decimalText(_number(item, 'amount'));
  final time = parseApiTime(_string(item, 'dateTime'));
  return HistoryRow(
    kind: HistoryKind.transaction,
    source: Source.api,
    apiKey: reference,
    altCsvId: reference,
    matchKey: transactionMatchKey(
      type: type,
      amount: absDecimalText(amount),
      timeSecond: secondText(time),
    ),
    fields: {
      'type': type,
      'amount': amount,
      'currency': _optionalString(item, 'currency'),
      'time': utcText(time),
    },
  );
}

Never _bad(String field, String expected) => throw InvestException(
  'unexpected_item',
  'A Trading 212 history item has no valid "$field" ($expected expected). '
      'The API may have changed.',
);

Map<String, Object?> _object(Map<String, Object?> m, String key) {
  final v = m[key];
  if (v is! Map) _bad(key, 'an object');
  return v.cast<String, Object?>();
}

Map<String, Object?>? _optionalObject(Map<String, Object?>? m, String key) {
  final v = m?[key];
  return v is Map ? v.cast<String, Object?>() : null;
}

List<Object?> _optionalList(Map<String, Object?>? m, String key) {
  final v = m?[key];
  return v is List ? v : const [];
}

String _string(Map<String, Object?> m, String key) {
  final v = m[key];
  if (v is! String || v.isEmpty) _bad(key, 'text');
  return v;
}

String? _optionalString(Map<String, Object?>? m, String key) {
  final v = m?[key];
  return v is String && v.isNotEmpty ? v : null;
}

num _number(Map<String, Object?> m, String key) {
  final v = m[key];
  if (v is! num) _bad(key, 'a number');
  return v;
}

String? _optionalDecimal(Map<String, Object?>? m, String key) {
  final v = m?[key];
  return v is num ? decimalText(v) : null;
}

/// Ids are integers in the docs; text ids are accepted as they are.
String _id(Map<String, Object?> m, String key) =>
    _optionalId(m, key) ?? _bad(key, 'an id');

String? _optionalId(Map<String, Object?> m, String key) {
  final v = m[key];
  if (v is int) return v.toString();
  if (v is String && v.isNotEmpty) return v;
  return null;
}
