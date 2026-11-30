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
      for (final v in <Object?>['1.234', 'abc', '', null, true, double.nan]) {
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

  test('multiplyMinor rounds to 8 decimals', () {
    // Observed in the web app: -150 CZK at 0.04463692 USD/CZK = -6.695538.
    expect(multiplyMinor(-15000, '0.04463692'), '-6.695538');
    expect(multiplyMinor(-4200, '0.04463692'), '-1.87475064');
    expect(multiplyMinor(1, '0.123456789'), '0.00123457');
  });
}
