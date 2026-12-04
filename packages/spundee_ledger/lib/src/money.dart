/// Decimal helpers. Money is handled as integers (minor units) or decimal
/// strings, never as `double` arithmetic.
library;

import 'ledger.dart';

RegExp _amountPattern(int digits) => RegExp(
  digits == 0
      ? r'^(-?)(\d+)()$'
      : r'^(-?)(\d+)(?:[.,](\d{1,'
            '$digits'
            r'}))?$',
);

/// Parses a JSON amount (number or string, in major units, up to [digits]
/// decimals, by default two) into minor units. Accepts `150`, `150.5`,
/// `"150,50"`. [digits] is the currency's minor unit (ISO 4217).
int parseAmountMinor(Object? value, {int digits = 2}) {
  final String text;
  if (value is int) {
    text = '$value';
  } else if (value is double) {
    if (!value.isFinite) {
      throw LedgerException('invalid_amount', 'Amount is not a number.');
    }
    text = value.toString();
  } else if (value is String) {
    text = value.trim().replaceAll(' ', '');
  } else {
    throw LedgerException(
      'invalid_amount',
      'Amount must be a number or a decimal string.',
      details: value,
    );
  }
  final m = _amountPattern(digits).firstMatch(text);
  if (m != null && m[2]!.length > 13) {
    throw LedgerException('invalid_amount', 'Amount "$text" is too large.');
  }
  if (m == null) {
    throw LedgerException(
      'invalid_amount',
      digits == 2
          ? 'Amount "$text" is not a decimal number with at most two decimals.'
          : 'Amount "$text" is not a decimal number with at most $digits '
                'decimals.',
    );
  }
  final whole = int.parse(m[2]!);
  final fractionText = (m[3] ?? '').padRight(digits, '0');
  final fraction = fractionText.isEmpty ? 0 : int.parse(fractionText);
  final minor = whole * _pow10(digits) + fraction;
  return m[1] == '-' ? -minor : minor;
}

int _pow10(int digits) {
  var p = 1;
  for (var i = 0; i < digits; i++) {
    p *= 10;
  }
  return p;
}

/// Formats minor units as a decimal string without trailing zeros, the way
/// Spendee stores amounts: `-15000` is `-150`, `-15050` is `-150.5`.
/// [digits] is the currency's minor unit (ISO 4217), by default two.
String formatMinor(int minor, {int digits = 2}) =>
    _trim(_formatScaled(BigInt.from(minor), digits));

/// Normalises a decimal string from the backend (removes trailing zeros).
String normalizeDecimal(String value) {
  final d = _Decimal.parse(value);
  return _trim(_formatScaled(d.mantissa, d.scale));
}

/// Converts a decimal string amount to minor units, rounding half away from
/// zero. Used to compare stored amounts that may carry more decimals.
int decimalToMinor(String value) {
  final d = _Decimal.parse(value);
  return _rescale(d.mantissa, d.scale, 2).toInt();
}

/// `minor / 100 / divisor`, rounded half away from zero to [scale] decimals
/// and formatted without trailing zeros. Used for Spendee's
/// `usdValue.amount` (amount divided by the currency's `usdExchangeRate`).
String divideMinor(int minor, String divisor, {int scale = 8}) =>
    _divide(BigInt.from(minor), 2, divisor, scale);

/// `1 / value`, rounded to [scale] decimals. Used for Spendee's
/// `usdValue.exchangeRate`.
String reciprocal(String value, {int scale = 8}) =>
    _divide(BigInt.one, 0, value, scale);

String _divide(BigInt mantissa, int mantissaScale, String divisor, int scale) {
  final d = _Decimal.parse(divisor);
  if (d.mantissa == BigInt.zero) {
    throw LedgerException('invalid_decimal', 'Division by zero.');
  }
  // (m / 10^ms) / (dm / 10^ds) * 10^scale = m * 10^(ds + scale) / (dm * 10^ms)
  final numerator = mantissa * BigInt.from(10).pow(d.scale + scale);
  final denominator = d.mantissa * BigInt.from(10).pow(mantissaScale);
  final negative = numerator.isNegative != denominator.isNegative;
  final n = numerator.abs();
  final dn = denominator.abs();
  var q = n ~/ dn;
  if ((n % dn) * BigInt.two >= dn) q += BigInt.one;
  return _trim(_formatScaled(negative ? -q : q, scale));
}

BigInt _rescale(BigInt mantissa, int fromScale, int toScale) {
  if (toScale >= fromScale) {
    return mantissa * BigInt.from(10).pow(toScale - fromScale);
  }
  final divisor = BigInt.from(10).pow(fromScale - toScale);
  final half = divisor ~/ BigInt.two;
  final abs = mantissa.abs();
  final rounded = (abs + half) ~/ divisor;
  return mantissa.isNegative ? -rounded : rounded;
}

String _formatScaled(BigInt mantissa, int scale) {
  final negative = mantissa.isNegative;
  final digits = mantissa.abs().toString().padLeft(scale + 1, '0');
  final whole = digits.substring(0, digits.length - scale);
  final fraction = digits.substring(digits.length - scale);
  final text = scale == 0 ? whole : '$whole.$fraction';
  return negative && mantissa != BigInt.zero ? '-$text' : text;
}

String _trim(String value) {
  if (!value.contains('.')) return value;
  var v = value.replaceFirst(RegExp(r'0+$'), '');
  if (v.endsWith('.')) v = v.substring(0, v.length - 1);
  return v == '-0' ? '0' : v;
}

class _Decimal {
  _Decimal(this.mantissa, this.scale);

  factory _Decimal.parse(String value) {
    final m = RegExp(r'^(-?)(\d*)(?:\.(\d*))?$').firstMatch(value.trim());
    if (m == null || ((m[2] ?? '').isEmpty && (m[3] ?? '').isEmpty)) {
      throw LedgerException(
        'invalid_decimal',
        'Value "$value" is not a plain decimal number.',
      );
    }
    final fraction = m[3] ?? '';
    final digits = '${m[2]}$fraction';
    final mantissa = BigInt.parse(digits.isEmpty ? '0' : digits);
    return _Decimal(m[1] == '-' ? -mantissa : mantissa, fraction.length);
  }

  final BigInt mantissa;
  final int scale;
}
