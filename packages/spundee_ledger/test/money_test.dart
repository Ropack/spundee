import 'package:spundee_ledger/spundee_ledger.dart';
import 'package:test/test.dart';

void main() {
  group('parseAmountMinor', () {
    test('accepts numbers and decimal strings', () {
      expect(parseAmountMinor(150), 15000);
      expect(parseAmountMinor(150.5), 15050);
      expect(parseAmountMinor('150,50'), 15050);
      expect(parseAmountMinor('1 299.9'), 129990);
      expect(parseAmountMinor('-12.05'), -1205);
      expect(parseAmountMinor(0.1), 10);
    });

    test('rejects more than two decimals and non-numbers', () {
      for (final v in <Object?>[
        '1.234',
        'abc',
        '',
        null,
        true,
        double.nan,
        '99999999999999999999999',
        1e30,
      ]) {
        expect(
          () => parseAmountMinor(v),
          throwsA(isA<LedgerException>()),
          reason: '$v',
        );
      }
    });
  });

  test('formatMinor trims trailing zeros like Spendee', () {
    expect(formatMinor(-15000), '-150');
    expect(formatMinor(-15050), '-150.5');
    expect(formatMinor(-15005), '-150.05');
    expect(formatMinor(5), '0.05');
    expect(formatMinor(0), '0');
  });

  test('normalizeDecimal and decimalToMinor', () {
    expect(normalizeDecimal('-150.00000000'), '-150');
    expect(normalizeDecimal('42'), '42');
    expect(decimalToMinor('-6.695538'), -670);
    expect(decimalToMinor('-0.005'), -1);
  });

  test('divideMinor and reciprocal round to 8 decimals', () {
    // Spendee's currencies/CZK has usdExchangeRate = CZK per USD.
    expect(reciprocal('22.4'), '0.04464286');
    expect(divideMinor(-15000, '22.4'), '-6.69642857');
    expect(divideMinor(100000, '25'), '40');
    expect(divideMinor(1, '3'), '0.00333333');
    expect(divideMinor(2, '3'), '0.00666667');
    expect(() => reciprocal('0'), throwsA(isA<LedgerException>()));
  });
}
