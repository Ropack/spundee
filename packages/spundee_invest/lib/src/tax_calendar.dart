/// Calendar rules of the gains report (TREK-104, ADR-0022): the
/// Europe/Prague trade day, the assumed settlement day and the time-test
/// anniversary.
library;

import 'errors.dart';

/// A calendar day without time or zone.
class Day implements Comparable<Day> {
  Day(this.year, this.month, this.day) {
    final check = DateTime.utc(year, month, day);
    if (check.year != year || check.month != month || check.day != day) {
      throw InvestException('internal', 'Not a calendar day: $this.');
    }
  }

  factory Day.fromUtcDate(DateTime t) => Day(t.year, t.month, t.day);

  /// Parses `YYYY-MM-DD`.
  factory Day.parse(String text) {
    final m = RegExp(r'^(\d{4})-(\d\d)-(\d\d)$').firstMatch(text.trim());
    if (m == null) {
      throw InvestException(
        'invalid_date',
        'Not a date like 2030-01-31: "$text".',
      );
    }
    return Day(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  }

  final int year;
  final int month;
  final int day;

  DateTime get _utc => DateTime.utc(year, month, day);

  /// 1 = Monday ... 7 = Sunday.
  int get weekday => _utc.weekday;

  bool get isWeekend => weekday >= DateTime.saturday;

  Day addDays(int days) => Day.fromUtcDate(_utc.add(Duration(days: days)));

  /// Whole days from this day to [other] (positive when [other] is later).
  int daysUntil(Day other) => other._utc.difference(_utc).inDays;

  /// The day [years] later. A 29 February lands on 28 February in a year
  /// without one: OZ § 605 odst. 2 ends a period in years on the day with
  /// the same number, or the last day of the month when there is none.
  Day addYears(int years) {
    final y = year + years;
    final last = DateTime.utc(y, month + 1, 0).day;
    return Day(y, month, day > last ? last : day);
  }

  /// The day after [lag] business days (Monday to Friday; exchange
  /// holidays are not known, ADR-0022).
  Day addBusinessDays(int lag) {
    var d = this;
    var left = lag;
    while (left > 0) {
      d = d.addDays(1);
      if (!d.isWeekend) left--;
    }
    return d;
  }

  /// Business days (Monday to Friday) strictly after the earlier and up to
  /// and including the later of the two days; 0 for the same day.
  int businessDaysBetween(Day other) {
    var (a, b) = compareTo(other) <= 0 ? (this, other) : (other, this);
    var n = 0;
    while (a.compareTo(b) < 0) {
      a = a.addDays(1);
      if (!a.isWeekend) n++;
    }
    return n;
  }

  @override
  int compareTo(Day other) => _utc.compareTo(other._utc);

  bool operator <(Day other) => compareTo(other) < 0;
  bool operator <=(Day other) => compareTo(other) <= 0;
  bool operator >(Day other) => compareTo(other) > 0;
  bool operator >=(Day other) => compareTo(other) >= 0;

  @override
  bool operator ==(Object other) =>
      other is Day &&
      other.year == year &&
      other.month == month &&
      other.day == day;

  @override
  int get hashCode => Object.hash(year, month, day);

  @override
  String toString() =>
      '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}'
      '-${day.toString().padLeft(2, '0')}';
}

/// The Europe/Prague calendar day of a UTC instant: CET (UTC+1), and CEST
/// (UTC+2) from 01:00 UTC on the last Sunday of March to 01:00 UTC on the
/// last Sunday of October (EU rule, in force since 1996).
Day pragueDay(DateTime instant) {
  final t = instant.toUtc();
  DateTime lastSunday(int month) {
    var d = DateTime.utc(t.year, month + 1, 0);
    while (d.weekday != DateTime.sunday) {
      d = d.subtract(const Duration(days: 1));
    }
    return d.add(const Duration(hours: 1));
  }

  final summer =
      !t.isBefore(lastSunday(DateTime.march)) &&
      t.isBefore(lastSunday(DateTime.october));
  return Day.fromUtcDate(t.add(Duration(hours: summer ? 2 : 1)));
}

/// The market of an instrument, for the settlement lag.
enum Market { us, uk, eu }

/// The market from a Trading 212 ticker: `AAPL_US_EQ` is US, `VUSAl_EQ`
/// (lower-case `l` before `_EQ`) London, other lower-case letters European
/// exchanges (`d` Xetra, `p` Paris, `a` Amsterdam, ...). `null` when the
/// ticker does not follow this pattern.
Market? marketOfTicker(String? ticker) {
  if (ticker == null) return null;
  if (RegExp(r'_US_EQ$').hasMatch(ticker)) return Market.us;
  final m = RegExp(r'[a-z]_EQ$').firstMatch(ticker);
  if (m == null) return null;
  return ticker[m.start] == 'l' ? Market.uk : Market.eu;
}

/// Settlement lags in business days (an assumption, ADR-0022: Trading 212
/// data has no settlement date).
class SettlementLags {
  const SettlementLags({
    this.us = 1,
    this.usBeforeT1 = 2,
    this.uk = 2,
    this.eu = 2,
    this.unknown = 2,
  });

  /// The first US trade day settled T+1 (SEC rule 15c6-1 amendment).
  static final usT1From = Day(2024, 5, 28);

  final int us;
  final int usBeforeT1;
  final int uk;
  final int eu;

  /// Lag for a ticker whose market is not recognised.
  final int unknown;

  int lagFor(Market? market, Day tradeDay) => switch (market) {
    Market.us => tradeDay < usT1From ? usBeforeT1 : us,
    Market.uk => uk,
    Market.eu => eu,
    null => unknown,
  };

  Map<String, Object?> toJson() => {
    'us': us,
    'usBefore2024-05-28': usBeforeT1,
    'uk': uk,
    'eu': eu,
    'unknownMarket': unknown,
  };
}

/// The time test of § 4 odst. 1 písm. u) ZDP for one lot (ADR-0022).
class TimeTest {
  TimeTest._(this.acquisitionDay, this.saleDay, this.borderlineDays);

  /// Acquisition day = assumed settlement day; sale day = trade day.
  factory TimeTest.of({
    required Day acquisitionDay,
    required Day saleDay,
    int borderlineDays = 3,
  }) => TimeTest._(acquisitionDay, saleDay, borderlineDays);

  final Day acquisitionDay;
  final Day saleDay;
  final int borderlineDays;

  /// The third anniversary of the acquisition day: a sale on it is not
  /// exempt, because the period must exceed 3 years.
  Day get anniversary => acquisitionDay.addYears(3);

  /// The first day a sale is exempt.
  Day get firstExemptDay => anniversary.addDays(1);

  bool get exempt => saleDay >= firstExemptDay;

  int get holdingDays => acquisitionDay.daysUntil(saleDay);

  /// Within [borderlineDays] business days of [firstExemptDay] either way,
  /// so a different settlement or sale day could change the result.
  bool get borderline =>
      saleDay.businessDaysBetween(firstExemptDay) <= borderlineDays;
}
