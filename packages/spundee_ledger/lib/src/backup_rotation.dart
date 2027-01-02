/// Which snapshots to keep, as for the server backups (ADR-0024): the newest
/// of each of the last 14 days, 8 ISO weeks and 12 months that have a
/// snapshot, plus always the newest one. Periods are UTC.
Set<DateTime> snapshotsToKeep(
  Iterable<DateTime> snapshots, {
  int daily = 14,
  int weekly = 8,
  int monthly = 12,
}) {
  final newestFirst = snapshots.toList()..sort((a, b) => b.compareTo(a));
  final keep = <DateTime>{if (newestFirst.isNotEmpty) newestFirst.first};

  void keepNewestPerPeriod(int count, Object Function(DateTime) period) {
    final seen = <Object>{};
    for (final snapshot in newestFirst) {
      if (seen.length >= count) break;
      if (seen.add(period(snapshot))) keep.add(snapshot);
    }
  }

  keepNewestPerPeriod(daily, (s) => (s.year, s.month, s.day));
  // An ISO week is identified by its Monday.
  keepNewestPerPeriod(
    weekly,
    (s) => DateTime.utc(s.year, s.month, s.day - (s.weekday - DateTime.monday)),
  );
  keepNewestPerPeriod(monthly, (s) => (s.year, s.month));
  return keep;
}
