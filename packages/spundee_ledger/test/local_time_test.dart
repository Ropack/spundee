import 'package:spundee_ledger/spundee_ledger.dart';
import 'package:test/test.dart';

void main() {
  test('Prague offset follows EU summer time', () {
    expect(pragueOffsetSeconds(DateTime.utc(2026, 1, 15)), 3600);
    expect(pragueOffsetSeconds(DateTime.utc(2026, 7, 1)), 7200);
    // 2026: summer time from 29 March 01:00 UTC to 25 October 01:00 UTC.
    expect(pragueOffsetSeconds(DateTime.utc(2026, 3, 29, 0, 59)), 3600);
    expect(pragueOffsetSeconds(DateTime.utc(2026, 3, 29, 1)), 7200);
    expect(pragueOffsetSeconds(DateTime.utc(2026, 10, 25, 0, 59)), 7200);
    expect(pragueOffsetSeconds(DateTime.utc(2026, 10, 25, 1)), 3600);
  });

  test('pragueToUtc converts wall-clock time', () {
    expect(pragueToUtc(2026, 11, 30, 12), DateTime.utc(2026, 11, 30, 11));
    expect(pragueToUtc(2026, 7, 1, 0), DateTime.utc(2026, 6, 30, 22));
    expect(
      const LocalDate(2026, 12, 1).startUtc(),
      DateTime.utc(2026, 11, 30, 23),
    );
  });

  test('LocalDate parses and rejects impossible dates', () {
    expect(LocalDate.parse('2026-02-28').toString(), '2026-02-28');
    expect(LocalDate.parse('2026-12-31').addDays(1).toString(), '2027-01-01');
    for (final bad in ['2026-02-30', '2026-13-01', '30.11.2026', '']) {
      expect(() => LocalDate.parse(bad), throwsA(isA<LedgerException>()));
    }
  });

  test('formatLocal and parseLocalTime', () {
    expect(formatLocal(DateTime.utc(2026, 11, 30, 23, 30), 3600), (
      '2026-12-01',
      '00:30',
    ));
    expect(parseLocalTime('7:05'), (7, 5));
    expect(() => parseLocalTime('24:00'), throwsA(isA<LedgerException>()));
  });
}
