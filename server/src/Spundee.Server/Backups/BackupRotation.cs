using System.Globalization;

namespace Spundee.Server.Backups;

/// <summary>
/// Which snapshots to keep: the newest snapshot of each of the last <c>daily</c> days, of each of
/// the last <c>weekly</c> ISO weeks and of each of the last <c>monthly</c> months that have a
/// snapshot (grandfather-father-son), plus always the newest one. Periods are UTC.
/// </summary>
public static class BackupRotation
{
    public static IReadOnlySet<DateTime> SelectToKeep(
        IEnumerable<DateTime> snapshots, int daily, int weekly, int monthly)
    {
        ArgumentNullException.ThrowIfNull(snapshots);
        var newestFirst = snapshots.OrderByDescending(s => s).ToList();
        var keep = new HashSet<DateTime>();
        if (newestFirst.Count > 0)
        {
            keep.Add(newestFirst[0]);
        }

        KeepNewestPerPeriod(newestFirst, daily, s => s.Date.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), keep);
        KeepNewestPerPeriod(
            newestFirst,
            weekly,
            s => $"{ISOWeek.GetYear(s)}-W{ISOWeek.GetWeekOfYear(s)}",
            keep);
        KeepNewestPerPeriod(newestFirst, monthly, s => s.ToString("yyyy-MM", CultureInfo.InvariantCulture), keep);
        return keep;
    }

    private static void KeepNewestPerPeriod(
        List<DateTime> newestFirst, int count, Func<DateTime, string> period, HashSet<DateTime> keep)
    {
        var seen = new HashSet<string>();
        foreach (var snapshot in newestFirst)
        {
            if (seen.Count >= count)
            {
                break;
            }

            if (seen.Add(period(snapshot)))
            {
                keep.Add(snapshot);
            }
        }
    }
}
