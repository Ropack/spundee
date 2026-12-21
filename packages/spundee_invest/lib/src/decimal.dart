/// Exact decimal arithmetic for the gains report (TREK-104): quantities,
/// prices and rates are decimal text in the store (ADR-0020), and the tax
/// figures must not pick up binary floating point noise.
library;

import 'errors.dart';
import 'values.dart';

/// An exact decimal number: [_value] / 10^[_scale].
///
/// Addition, subtraction and multiplication are exact. Division rounds to
/// [Dec.divisionScale] decimal places (half away from zero); callers that
/// split an amount into parts give the last part the remainder, so the parts
/// always add up exactly.
class Dec implements Comparable<Dec> {
  factory Dec._(BigInt value, int scale) {
    final (v, s) = _trim(value, scale);
    return Dec._raw(v, s);
  }

  Dec._raw(this._value, this._scale);

  /// Decimal text like `-12.5` (see [decimalText]).
  factory Dec.parse(String text) {
    final canonical = decimalText(text);
    final negative = canonical.startsWith('-');
    final digits = negative ? canonical.substring(1) : canonical;
    final parts = digits.split('.');
    final fraction = parts.length > 1 ? parts[1] : '';
    var value = BigInt.parse(parts[0] + fraction);
    if (negative) value = -value;
    return Dec._(value, fraction.length);
  }

  factory Dec.fromInt(int value) => Dec._(BigInt.from(value), 0);

  /// Parses a JSON number or decimal text.
  factory Dec.from(Object value) => Dec.parse(decimalText(value));

  static final zero = Dec.fromInt(0);
  static final one = Dec.fromInt(1);

  /// Decimal places kept by [/].
  static const divisionScale = 24;

  final BigInt _value;
  final int _scale;

  static (BigInt, int) _trim(BigInt value, int scale) {
    if (value == BigInt.zero) return (BigInt.zero, 0);
    var v = value;
    var s = scale;
    final ten = BigInt.from(10);
    while (s > 0 && v % ten == BigInt.zero) {
      v = v ~/ ten;
      s--;
    }
    return (v, s);
  }

  static BigInt _pow10(int n) => BigInt.from(10).pow(n);

  (BigInt, BigInt, int) _aligned(Dec other) {
    final scale = _scale > other._scale ? _scale : other._scale;
    return (
      _value * _pow10(scale - _scale),
      other._value * _pow10(scale - other._scale),
      scale,
    );
  }

  Dec operator +(Dec other) {
    final (a, b, s) = _aligned(other);
    return Dec._(a + b, s);
  }

  Dec operator -(Dec other) {
    final (a, b, s) = _aligned(other);
    return Dec._(a - b, s);
  }

  Dec operator -() => Dec._(-_value, _scale);

  Dec operator *(Dec other) =>
      Dec._(_value * other._value, _scale + other._scale);

  /// Division rounded to [divisionScale] places, half away from zero.
  Dec operator /(Dec other) {
    if (other.isZero) {
      throw InvestException('internal', 'Division by zero.');
    }
    // (a / 10^sa) / (b / 10^sb) = a * 10^(sb - sa) / b
    final shift = divisionScale + other._scale - _scale;
    var numerator = _value;
    var denominator = other._value;
    if (shift >= 0) {
      numerator *= _pow10(shift);
    } else {
      denominator *= _pow10(-shift);
    }
    return Dec._(_roundedQuotient(numerator, denominator), divisionScale);
  }

  static BigInt _roundedQuotient(BigInt n, BigInt d) {
    final negative = n.isNegative != d.isNegative;
    final an = n.abs();
    final ad = d.abs();
    var q = an ~/ ad;
    if ((an % ad) * BigInt.two >= ad) q += BigInt.one;
    return negative ? -q : q;
  }

  /// Rounded to [places] decimal places, half away from zero.
  Dec round(int places) {
    if (_scale <= places) return this;
    return Dec._(_roundedQuotient(_value, _pow10(_scale - places)), places);
  }

  bool get isZero => _value == BigInt.zero;
  bool get isNegative => _value.isNegative;
  bool get isPositive => _value > BigInt.zero;

  Dec abs() => isNegative ? -this : this;

  @override
  int compareTo(Dec other) {
    final (a, b, _) = _aligned(other);
    return a.compareTo(b);
  }

  bool operator <(Dec other) => compareTo(other) < 0;
  bool operator <=(Dec other) => compareTo(other) <= 0;
  bool operator >(Dec other) => compareTo(other) > 0;
  bool operator >=(Dec other) => compareTo(other) >= 0;

  static Dec max(Dec a, Dec b) => a >= b ? a : b;
  static Dec min(Dec a, Dec b) => a <= b ? a : b;

  @override
  bool operator ==(Object other) => other is Dec && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(_value, _scale);

  /// Canonical text: no trailing zeros, no exponent.
  @override
  String toString() {
    final negative = _value.isNegative;
    var digits = _value.abs().toString();
    if (_scale == 0) return negative ? '-$digits' : digits;
    if (digits.length <= _scale) digits = digits.padLeft(_scale + 1, '0');
    final point = digits.length - _scale;
    final text = '${digits.substring(0, point)}.${digits.substring(point)}';
    return negative ? '-$text' : text;
  }

  /// Text with exactly [places] decimal places, rounded half away from zero
  /// (for money in reports, e.g. `12.50`).
  String toFixed(int places) {
    final r = round(places);
    final text = r.toString();
    if (places == 0) return text;
    final point = text.indexOf('.');
    if (point < 0) return '$text.${'0' * places}';
    return text.padRight(point + 1 + places, '0');
  }
}

/// Sum of [values].
Dec sumDec(Iterable<Dec> values) => values.fold(Dec.zero, (a, b) => a + b);
