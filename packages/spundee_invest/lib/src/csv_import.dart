/// Parses the Trading 212 activity statement CSV (exported from the app or
/// the website) into normalised rows (ADR-0020).
///
/// The layout is not documented by Trading 212. This parser was built from
/// synthetic fixtures modelled on public descriptions of the export and is
/// driven by the header row: columns may come in any order and most are
/// optional. Two header styles are read: `Total` with a `Currency (Total)`
/// column, and `Total (EUR)` with the currency in the header. Rows with an
/// action the parser does not know are skipped and counted by action name.
library;

import 'dart:convert';

import 'errors.dart';
import 'models.dart';
import 'values.dart';

/// The result of parsing one CSV file.
class CsvParseResult {
  CsvParseResult({
    required this.rows,
    required this.raw,
    required this.skippedActions,
    required this.columns,
    required this.unusedColumns,
  });

  /// Normalised rows, in file order.
  final List<HistoryRow> rows;

  /// The raw CSV row (header name to cell text) for each of [rows], same
  /// order.
  final List<Map<String, String>> raw;

  /// Rows not imported, counted by their action text.
  final Map<String, int> skippedActions;

  /// The header row as found.
  final List<String> columns;

  /// Header columns the parser does not read (to confirm the layout on a
  /// real export).
  final List<String> unusedColumns;

  int get rowCount =>
      rows.length + skippedActions.values.fold(0, (a, b) => a + b);
}

/// Fee and tax columns, mapped to the API's tax names.
const _chargeColumns = {
  'currency conversion fee': 'CURRENCY_CONVERSION_FEE',
  'stamp duty': 'STAMP_DUTY',
  'stamp duty reserve tax': 'STAMP_DUTY_RESERVE_TAX',
  'french transaction tax': 'FRENCH_TRANSACTION_TAX',
  'finra fee': 'FINRA_FEE',
  'transaction fee': 'TRANSACTION_FEE',
  'ptm levy': 'PTM_LEVY',
  'charge amount': 'CHARGE_AMOUNT',
};

/// Cash transaction actions, mapped to the API's transaction types where
/// the API has one. Card actions exist only in the CSV.
const _transactionActions = {
  'deposit': 'DEPOSIT',
  'withdrawal': 'WITHDRAW',
  'interest on cash': 'INTEREST_ON_FREE_CASH',
  'lending interest': 'LENDING_INTEREST',
  'card debit': 'CARD_DEBIT',
  'card credit': 'CARD_CREDIT',
  'spending cashback': 'SPENDING_CASHBACK',
  'currency conversion': 'CURRENCY_CONVERSION',
};

final _tradeAction = RegExp(
  r'^(market|limit|stop|stop limit) (buy|sell)$',
  caseSensitive: false,
);
final _dividendAction = RegExp(r'^dividend \((.+)\)$', caseSensitive: false);
final _headerCurrency = RegExp(r'^(.+?) \(([A-Z]{3})\)$');
final _eofId = RegExp(r'^EOF(\d+)$');

CsvParseResult parseActivityCsv(String text) {
  final table = parseCsv(text);
  if (table.isEmpty) {
    throw InvestException('csv_invalid', 'The CSV file is empty.');
  }
  final header = [for (final h in table.first) h.trim()];
  final columns = _Columns(header);
  if (!columns.has('action') || !columns.has('time')) {
    throw InvestException(
      'csv_invalid',
      'The CSV has no "Action" and "Time" columns; it does not look like a '
          'Trading 212 activity statement.',
    );
  }
  final rows = <HistoryRow>[];
  final raw = <Map<String, String>>[];
  final skipped = <String, int>{};
  for (var i = 1; i < table.length; i++) {
    final cells = table[i];
    if (cells.every((c) => c.trim().isEmpty)) continue;
    if (cells.length != header.length) {
      throw InvestException(
        'csv_invalid',
        'CSV line ${i + 1} has ${cells.length} cells, the header has '
            '${header.length}.',
      );
    }
    final row = _Row(columns, cells, i + 1);
    final action = row.text('action') ?? '';
    final HistoryRow? mapped;
    try {
      mapped = _mapRow(row, action);
    } on InvestException catch (e) {
      throw InvestException(e.code, 'CSV line ${i + 1}: ${e.message}');
    }
    if (mapped == null) {
      skipped[action] = (skipped[action] ?? 0) + 1;
      continue;
    }
    rows.add(mapped);
    raw.add({for (var c = 0; c < header.length; c++) header[c]: cells[c]});
  }
  return CsvParseResult(
    rows: rows,
    raw: raw,
    skippedActions: skipped,
    columns: header,
    unusedColumns: [
      for (final h in header)
        if (!columns.used.contains(h)) h,
    ],
  );
}

HistoryRow? _mapRow(_Row row, String action) {
  final trade = _tradeAction.firstMatch(action.trim());
  if (trade != null) return _trade(row, trade);
  final dividend = _dividendAction.firstMatch(action.trim());
  if (dividend != null) return _dividend(row, dividend.group(1)!);
  final type = _transactionActions[action.trim().toLowerCase()];
  if (type != null) return _transaction(row, type);
  return null;
}

HistoryRow _trade(_Row row, RegExpMatch action) {
  final side = action.group(2)!.toUpperCase();
  final orderType = action.group(1)!.toUpperCase().replaceAll(' ', '_');
  final isin = row.required('isin');
  final quantity = absDecimalText(row.required('no. of shares'));
  final time = parseCsvTime(row.required('time'));
  final id = row.text('id');
  final total = row.money('total');
  final charges = <Charge>[
    for (final entry in _chargeColumns.entries)
      if (row.money(entry.key) case final m? when m.amount != '0')
        Charge(name: entry.value, amount: m.amount, currency: m.currency),
  ];
  final eof = id == null ? null : _eofId.firstMatch(id);
  return HistoryRow(
    kind: HistoryKind.trade,
    source: Source.csv,
    csvKey: row.csvKey(id),
    csvId: id,
    matchKey: tradeMatchKey(
      isin: isin,
      side: side,
      quantity: quantity,
      filledAtSecond: secondText(time),
    ),
    altApiMatch: eof == null ? null : ('apiOrderId', eof.group(1)!),
    charges: charges,
    fields: {
      'apiOrderId': null,
      'side': side,
      'fillType': 'TRADE',
      'orderType': orderType,
      'ticker': row.text('ticker'),
      'isin': isin,
      'name': row.text('name'),
      'quantity': quantity,
      'price': row.decimal('price / share'),
      'instrumentCurrency': row.text('currency (price / share)'),
      'accountCurrency': total?.currency,
      'fxRate': row.decimal('exchange rate'),
      'netValue': total?.amount,
      'realisedPnl': row.money('result')?.amount,
      'filledAt': utcText(time),
    },
  );
}

HistoryRow _dividend(_Row row, String kind) {
  final isin = row.required('isin');
  final quantity = absDecimalText(row.required('no. of shares'));
  final time = parseCsvTime(row.required('time'));
  final total = row.money('total');
  if (total == null) {
    throw InvestException('csv_invalid', 'A dividend row has no total.');
  }
  final tax = row.money('withholding tax');
  return HistoryRow(
    kind: HistoryKind.dividend,
    source: Source.csv,
    csvKey: row.csvKey(row.text('id')),
    csvId: row.text('id'),
    matchKey: dividendMatchKey(
      isin: isin,
      paidOnDay: utcText(time).substring(0, 10),
      quantity: quantity,
    ),
    fields: {
      'type': kind.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]+'), '_'),
      'ticker': row.text('ticker'),
      'isin': isin,
      'name': row.text('name'),
      'quantity': quantity,
      'grossPerShare': row.decimal('price / share'),
      'instrumentCurrency': row.text('currency (price / share)'),
      'amount': total.amount,
      'currency': total.currency,
      'amountInEuro': null,
      'withholdingTax': tax?.amount,
      'withholdingTaxCurrency': tax?.currency,
      'paidAt': utcText(time),
    },
  );
}

HistoryRow _transaction(_Row row, String type) {
  final time = parseCsvTime(row.required('time'));
  final total = row.money('total');
  if (total == null) {
    throw InvestException('csv_invalid', 'A cash row has no total.');
  }
  final id = row.text('id');
  return HistoryRow(
    kind: HistoryKind.transaction,
    source: Source.csv,
    csvKey: row.csvKey(id),
    csvId: id,
    matchKey: transactionMatchKey(
      type: type,
      amount: absDecimalText(total.amount),
      timeSecond: secondText(time),
    ),
    altApiMatch: id == null ? null : ('apiKey', id),
    fields: {
      'type': type,
      'amount': total.amount,
      'currency': total.currency,
      'time': utcText(time),
    },
  );
}

/// Header lookup, case-insensitive. A column `Total (EUR)` answers for
/// `total` with the currency `EUR`.
class _Columns {
  _Columns(List<String> header) {
    for (var i = 0; i < header.length; i++) {
      final name = header[i];
      _index.putIfAbsent(name.toLowerCase(), () => i);
      final m = _headerCurrency.firstMatch(name);
      if (m != null && !name.toLowerCase().startsWith('currency (')) {
        final base = m.group(1)!.toLowerCase();
        _index.putIfAbsent(base, () => i);
        _headerCurrencies[base] = m.group(2)!;
      }
    }
    _header = header;
  }

  late final List<String> _header;
  final _index = <String, int>{};
  final _headerCurrencies = <String, String>{};
  final used = <String>{};

  bool has(String name) => _index.containsKey(name);

  int? indexOf(String name) {
    final i = _index[name];
    if (i != null) used.add(_header[i]);
    return i;
  }

  String? headerCurrency(String name) => _headerCurrencies[name];
}

class _Row {
  _Row(this.columns, this.cells, this.line);

  final _Columns columns;
  final List<String> cells;
  final int line;

  String? text(String name) {
    final i = columns.indexOf(name);
    if (i == null) return null;
    final v = cells[i].trim();
    return v.isEmpty ? null : v;
  }

  String required(String name) =>
      text(name) ??
      (throw InvestException('csv_invalid', 'The "$name" cell is empty.'));

  String? decimal(String name) {
    final v = text(name);
    return v == null ? null : decimalText(v);
  }

  /// An amount with its currency: from the `Currency (<name>)` column, or
  /// from the header (`Total (EUR)`).
  ({String amount, String? currency})? money(String name) {
    final amount = decimal(name);
    if (amount == null) return null;
    final currency =
        text('currency (${name.toLowerCase()})') ??
        columns.headerCurrency(name);
    return (amount: amount, currency: currency);
  }

  /// The dedup key of this row: the action and the `ID` cell when there is
  /// one, otherwise the action, time, ISIN, shares and total.
  String csvKey(String? id) {
    final action = (text('action') ?? '').toLowerCase();
    if (id != null) return 'id|$action|$id';
    return [
      'row',
      action,
      text('time') ?? '',
      text('isin') ?? '',
      decimal('no. of shares') ?? '',
      decimal('total') ?? '',
    ].join('|');
  }
}

/// RFC 4180 CSV: comma separated, `"` quoting with `""` as an escaped
/// quote, CRLF or LF line ends, an optional UTF-8 byte order mark.
List<List<String>> parseCsv(String text) {
  var s = text;
  if (s.startsWith('﻿')) s = s.substring(1);
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var quoted = false;
  var i = 0;
  void endCell() {
    row.add(cell.toString());
    cell.clear();
  }

  void endRow() {
    endCell();
    rows.add(row);
    row = <String>[];
  }

  while (i < s.length) {
    final c = s[i];
    if (quoted) {
      if (c == '"') {
        if (i + 1 < s.length && s[i + 1] == '"') {
          cell.write('"');
          i += 2;
          continue;
        }
        quoted = false;
      } else {
        cell.write(c);
      }
      i++;
      continue;
    }
    switch (c) {
      case '"':
        quoted = true;
      case ',':
        endCell();
      case '\r':
        if (i + 1 < s.length && s[i + 1] == '\n') i++;
        endRow();
      case '\n':
        endRow();
      default:
        cell.write(c);
    }
    i++;
  }
  if (quoted) {
    throw InvestException('csv_invalid', 'The CSV ends inside a quoted cell.');
  }
  if (cell.isNotEmpty || row.isNotEmpty) endRow();
  return rows;
}

/// Decodes CSV file bytes as UTF-8.
String decodeCsvBytes(List<int> bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    throw InvestException('csv_invalid', 'The CSV file is not UTF-8 text.');
  }
}
