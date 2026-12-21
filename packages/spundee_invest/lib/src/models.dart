/// Normalised Trading 212 history rows (ADR-0020). One model per table; the
/// API mapping and the CSV parser both produce these, and the store matches
/// rows from the two sources by [matchKey].
///
/// Numbers are canonical decimal text (`decimalText`), times fixed-width UTC
/// text (`utcText`).
library;

/// Where a row came from.
enum Source {
  api,
  csv;

  static Source parse(String name) => values.byName(name);
}

/// The three kinds of history the store keeps.
enum HistoryKind {
  trade('trades'),
  dividend('dividends'),
  transaction('cash_transactions');

  const HistoryKind(this.table);

  /// The table of normalised rows.
  final String table;
}

/// A fee or tax charged on a trade, itemised. [name] uses the API's names
/// (`COMMISSION_TURNOVER`, `CURRENCY_CONVERSION_FEE`, `STAMP_DUTY`,
/// `FINRA_FEE`, `FRENCH_TRANSACTION_TAX`, ...); the CSV parser maps its
/// columns to them.
class Charge {
  const Charge({required this.name, required this.amount, this.currency});

  final String name;
  final String amount;
  final String? currency;

  Map<String, Object?> toJson() => {
    'name': name,
    'amount': amount,
    'currency': currency,
  };
}

/// One normalised row of one [HistoryKind], ready for the store.
///
/// [apiKey] is the API's stable id (fill id for trades, `reference` for
/// dividends and cash transactions); [csvKey] the CSV row's dedup key.
/// Exactly one of them is set on a freshly mapped row. [altApiMatch] lets a
/// CSV row match an API row by an id column (column name, value) before the
/// [matchKey] is tried.
class HistoryRow {
  HistoryRow({
    required this.kind,
    required this.source,
    required this.matchKey,
    required this.fields,
    this.apiKey,
    this.csvKey,
    this.charges = const [],
    this.altApiMatch,
    this.csvId,
    this.altCsvId,
  }) : assert((apiKey == null) != (csvKey == null));

  final HistoryKind kind;
  final Source source;
  final String matchKey;
  final String? apiKey;
  final String? csvKey;

  /// Data columns of the kind's table (see `schema.dart`), without the key
  /// and bookkeeping columns.
  final Map<String, Object?> fields;

  /// Trades only.
  final List<Charge> charges;

  final (String column, String value)? altApiMatch;

  /// CSV rows: the `ID` cell, if any.
  final String? csvId;

  /// API rows: the `ID` cell a CSV row for the same item is expected to
  /// have (`EOF<order id>` for trades, the reference for cash
  /// transactions). Lets an API row find its CSV twin by id, the mirror of
  /// [altApiMatch].
  final String? altCsvId;
}

/// Match key of a trade: instrument, side, quantity and fill time to the
/// second. Two sources describing the same fill produce the same key.
String tradeMatchKey({
  required String isin,
  required String side,
  required String quantity,
  required String filledAtSecond,
}) => 'trade|$isin|$side|$quantity|$filledAtSecond';

/// Match key of a dividend: instrument, pay day (UTC) and quantity.
String dividendMatchKey({
  required String isin,
  required String paidOnDay,
  required String quantity,
}) => 'dividend|$isin|$paidOnDay|$quantity';

/// Match key of a cash transaction: type, amount without sign and time to
/// the second (the sign convention of the two sources is not documented).
String transactionMatchKey({
  required String type,
  required String amount,
  required String timeSecond,
}) => 'transaction|$type|$amount|$timeSecond';
