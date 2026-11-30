/// Local time handling for the `Europe/Prague` time zone without a time zone
/// database: CET (UTC+1) with EU summer time (UTC+2) from the last Sunday of
/// March 01:00 UTC to the last Sunday of October 01:00 UTC.
library;

import 'ledger.dart';

/// Time zone name written to Spendee transactions.
const pragueTimeZone = 'Europe/Prague';

/// UTC offset of Europe/Prague at the UTC instant [utc], in seconds.
int pragueOffsetSeconds(DateTime utc) {
  final u = utc.toUtc();
  final start = _lastSundayAt1Utc(u.year, 3);
  final end = _lastSundayAt1Utc(u.year, 10);
  return !u.isBefore(start) && u.isBefore(end) ? 7200 : 3600;
}

DateTime _lastSundayAt1Utc(int year, int month) {
  final lastDay = DateTime.utc(year, month + 1, 0, 1);
  return lastDay.subtract(Duration(days: lastDay.weekday % 7));
}

/// Converts a Prague wall-clock time to UTC. For the hour that does not exist
/// (spring forward) or exists twice (fall back) the summer-time reading wins.
DateTime pragueToUtc(
  int year,
  int month,
  int day, [
  int hour = 0,
  int minute = 0,
]) {
  final naive = DateTime.utc(year, month, day, hour, minute);
  for (final offset in const [7200, 3600]) {
    final candidate = naive.subtract(Duration(seconds: offset));
    if (pragueOffsetSeconds(candidate) == offset) return candidate;
  }
  return naive.subtract(const Duration(seconds: 3600));
}

/// A calendar date `YYYY-MM-DD`.
class LocalDate {
  const LocalDate(this.year, this.month, this.day);

  /// Parses `YYYY-MM-DD` and rejects impossible dates like `2026-02-30`.
  factory LocalDate.parse(String text, {String field = 'date'}) {
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(text.trim());
    if (m != null) {
      final d = LocalDate(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
      final check = DateTime.utc(d.year, d.month, d.day);
      if (check.month == d.month && check.day == d.day) return d;
    }
    throw LedgerException(
      'invalid_date',
      '$field "$text" is not a valid date in the form YYYY-MM-DD.',
    );
  }

  final int year;
  final int month;
  final int day;

  LocalDate addDays(int days) {
    final d = DateTime.utc(year, month, day).add(Duration(days: days));
    return LocalDate(d.year, d.month, d.day);
  }

  /// Start of this day in Prague, as UTC.
  DateTime startUtc() => pragueToUtc(year, month, day);

  bool isAfter(LocalDate other) => DateTime.utc(
    year,
    month,
    day,
  ).isAfter(DateTime.utc(other.year, other.month, other.day));

  @override
  String toString() =>
      '${year.toString().padLeft(4, '0')}-${_two(month)}-${_two(day)}';
}

/// Parses `HH:mm` into `(hour, minute)`.
(int, int) parseLocalTime(String text) {
  final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(text.trim());
  if (m != null) {
    final h = int.parse(m[1]!);
    final min = int.parse(m[2]!);
    if (h < 24 && min < 60) return (h, min);
  }
  throw LedgerException(
    'invalid_time',
    'time "$text" is not a valid time in the form HH:mm.',
  );
}

/// Formats [utc] shifted by [offsetSeconds] as `(YYYY-MM-DD, HH:mm)`.
(String, String) formatLocal(DateTime utc, int offsetSeconds) {
  final l = utc.toUtc().add(Duration(seconds: offsetSeconds));
  return (
    LocalDate(l.year, l.month, l.day).toString(),
    '${_two(l.hour)}:${_two(l.minute)}',
  );
}

String _two(int v) => v.toString().padLeft(2, '0');
