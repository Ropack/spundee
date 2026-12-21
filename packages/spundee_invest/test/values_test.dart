import 'package:spundee_invest/spundee_invest.dart';
import 'package:test/test.dart';

void main() {
  group('decimalText', () {
    test('canonical text from doubles, ints and strings', () {
      expect(decimalText(0.5), '0.5');
      expect(decimalText('0.5000000000'), '0.5');
      expect(decimalText('00012.3400'), '12.34');
      expect(decimalText(-0.0), '0');
      expect(decimalText('-0.00'), '0');
      expect(decimalText(3), '3');
      expect(decimalText(1e-7), '0.0000001');
      expect(decimalText(1.5e-8), '0.000000015');
      expect(decimalText(1e21), '1000000000000000000000');
      expect(decimalText('+7.'), '7');
      expect(decimalText('.25'), '0.25');
      expect(decimalText(-185.4), '-185.4');
    });

    test('rejects decimal commas and junk', () {
      for (final bad in ['1,5', '1 000', 'abc', '', '1e5', '--1']) {
        expect(
          () => decimalText(bad),
          throwsA(
            isA<InvestException>().having(
              (e) => e.code,
              'code',
              'invalid_number',
            ),
          ),
          reason: bad,
        );
      }
      expect(() => decimalText(double.nan), throwsA(isA<InvestException>()));
    });

    test('absDecimalText drops the sign', () {
      expect(absDecimalText(-2.5), '2.5');
      expect(absDecimalText('3'), '3');
    });
  });

  group('times', () {
    test('API times with a zone become fixed-width UTC', () {
      expect(
        utcText(parseApiTime('2030-03-01T14:30:05.12Z')),
        '2030-03-01T14:30:05.120Z',
      );
      expect(
        utcText(parseApiTime('2030-03-01T16:30:05+02:00')),
        '2030-03-01T14:30:05.000Z',
      );
      expect(
        () => parseApiTime('2030-03-01T14:30:05'),
        throwsA(isA<InvestException>()),
      );
    });

    test('CSV times are read as UTC', () {
      expect(
        utcText(parseCsvTime('2030-03-01 14:30:05.120')),
        '2030-03-01T14:30:05.120Z',
      );
      expect(
        utcText(parseCsvTime('2030-03-01 14:30')),
        '2030-03-01T14:30:00.000Z',
      );
      expect(
        () => parseCsvTime('01/03/2030 14:30'),
        throwsA(isA<InvestException>()),
      );
    });

    test('secondText truncates to the second', () {
      expect(
        secondText(DateTime.utc(2030, 1, 2, 3, 4, 5, 999)),
        '2030-01-02T03:04:05',
      );
    });
  });
}
