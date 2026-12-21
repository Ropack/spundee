/// Value normalisation shared by the API mapping, the CSV parser and the
/// store: exact decimal text for numbers and fixed-width UTC text for times.
library;

import 'errors.dart';

final _decimalPattern = RegExp(r'^[+-]?(\d+\.?\d*|\.\d+)$');

/// Canonical decimal text of [value]: no exponent, no `+`, no leading zeros
/// in the integer part, no trailing zeros after the point, `-0` becomes `0`.
///
/// Numbers come from the API as JSON numbers (doubles) and from the CSV as
/// text; both end up as the same text, so `0.5`, `0.50` and `5e-1` compare
/// equal. Money, quantities, prices and FX rates are stored like this
/// (ADR-0020): fractional shares and instrument prices do not fit minor
/// units.
String decimalText(Object value) {
  final String raw;
  if (value is int) {
    raw = value.toString();
  } else if (value is double) {
    if (!value.isFinite) {
      throw InvestException('invalid_number', 'Not a finite number: $value.');
    }
    // Shortest round-trip text; the exponent form is shifted as text, so
    // no binary noise appears (1e-7 is "0.0000001").
    raw = _expandExponent(value.toString());
  } else if (value is String) {
    // A comma is rejected, not dropped: "1,5" must not become 15.
    raw = value.trim();
  } else {
    throw InvestException('invalid_number', 'Not a number: $value.');
  }
  if (!_decimalPattern.hasMatch(raw)) {
    throw InvestException('invalid_number', 'Not a decimal number: "$raw".');
  }
  var negative = raw.startsWith('-');
  final digits = raw.replaceFirst(RegExp(r'^[+-]'), '');
  var (whole, fraction) = digits.contains('.')
      ? (digits.split('.')[0], digits.split('.')[1])
      : (digits, '');
  whole = whole.replaceFirst(RegExp(r'^0+'), '');
  fraction = fraction.replaceFirst(RegExp(r'0+$'), '');
  if (whole.isEmpty) whole = '0';
  if (whole == '0' && fraction.isEmpty) negative = false;
  final text = fraction.isEmpty ? whole : '$whole.$fraction';
  return negative ? '-$text' : text;
}

String _expandExponent(String s) {
  final m = RegExp(r'^(-?)(\d+)(?:\.(\d+))?e([+-]?\d+)$').firstMatch(s);
  if (m == null) return s;
  final sign = m.group(1)!;
  final whole = m.group(2)!;
  final fraction = m.group(3) ?? '';
  final exponent = int.parse(m.group(4)!);
  final digits = whole + fraction;
  final point = whole.length + exponent; // position of the point in digits
  if (point <= 0) return '${sign}0.${'0' * -point}$digits';
  if (point >= digits.length) {
    return '$sign$digits${'0' * (point - digits.length)}';
  }
  return '$sign${digits.substring(0, point)}.${digits.substring(point)}';
}

/// [decimalText] without the sign.
String absDecimalText(Object value) {
  final text = decimalText(value);
  return text.startsWith('-') ? text.substring(1) : text;
}

/// Whether canonical decimal text is negative.
bool isNegativeDecimal(String text) => text.startsWith('-');

/// Parses an API time (ISO 8601 with `Z` or an offset). Throws
/// `invalid_time` for anything else, so a changed format is noticed.
DateTime parseApiTime(String text) {
  final t = DateTime.tryParse(text.trim());
  if (t == null || !RegExp(r'(Z|[+-]\d\d:?\d\d)$').hasMatch(text.trim())) {
    throw InvestException(
      'invalid_time',
      'Not an ISO 8601 time with a zone: "$text".',
    );
  }
  return t.toUtc();
}

/// Parses a CSV time `YYYY-MM-DD HH:mm:ss[.fff]`, read as UTC (ADR-0020:
/// to be confirmed on a real export; a wrong zone shows up as CSV rows that
/// do not match API rows).
DateTime parseCsvTime(String text) {
  final m = RegExp(
    r'^(\d{4})-(\d\d)-(\d\d)[ T](\d\d):(\d\d)(?::(\d\d)(?:\.(\d{1,6}))?)?$',
  ).firstMatch(text.trim());
  if (m == null) {
    throw InvestException(
      'invalid_time',
      'Not a time like 2030-01-31 14:05:00: "$text".',
    );
  }
  int g(int i) => int.parse(m.group(i) ?? '0');
  final frac = (m.group(7) ?? '').padRight(6, '0');
  return DateTime.utc(
    g(1),
    g(2),
    g(3),
    g(4),
    g(5),
    g(6),
    0,
    int.parse(frac.isEmpty ? '0' : frac),
  );
}

/// Fixed-width UTC text with milliseconds (`2030-01-31T14:05:00.000Z`), so
/// text order is time order.
String utcText(DateTime time) {
  final t = time.toUtc();
  String p(int v, [int w = 2]) => v.toString().padLeft(w, '0');
  return '${p(t.year, 4)}-${p(t.month)}-${p(t.day)}T${p(t.hour)}:'
      '${p(t.minute)}:${p(t.second)}.${p(t.millisecond, 3)}Z';
}

/// UTC time truncated to the second, the time part of match keys.
String secondText(DateTime time) => utcText(time).substring(0, 19);
