using System.Globalization;
using Spundee.Server.Backups;

namespace Spundee.Server.Tests;

public sealed class BackupRotationTests
{
    [Fact]
    public void Keeps_14_daily_8_weekly_12_monthly()
    {
        var newest = new DateTime(2026, 12, 22, 14, 30, 0, DateTimeKind.Utc);
        // Two snapshots a day for two years.
        var snapshots = Enumerable.Range(0, 2 * 730).Select(i => newest.AddHours(-12 * i)).ToList();

        var keep = BackupRotation.SelectToKeep(snapshots, daily: 14, weekly: 8, monthly: 12);

        Assert.Contains(newest, keep);
        // The newest snapshot of each of the last 14 days.
        for (var day = 0; day < 14; day++)
        {
            Assert.Contains(newest.AddDays(-day), keep);
        }

        Assert.DoesNotContain(newest.AddHours(-12), keep); // the older snapshot of today
        var weeks = keep.Select(s => (ISOWeek.GetYear(s), ISOWeek.GetWeekOfYear(s))).Distinct().Count();
        Assert.True(weeks >= 8);
        var months = keep.Select(s => s.ToString("yyyy-MM", CultureInfo.InvariantCulture)).Distinct().ToList();
        Assert.Equal(12, months.Count);
        Assert.Equal("2026-01", months.Min());
        Assert.True(keep.Count <= 14 + 8 + 12);
        // The newest of each kept month is its last snapshot.
        Assert.Contains(new DateTime(2026, 1, 31, 14, 30, 0, DateTimeKind.Utc), keep);
    }

    [Fact]
    public void Keeps_everything_while_there_are_few_snapshots()
    {
        var newest = new DateTime(2026, 12, 22, 2, 30, 0, DateTimeKind.Utc);
        var snapshots = Enumerable.Range(0, 5).Select(i => newest.AddDays(-i)).ToList();
        Assert.Equal(5, BackupRotation.SelectToKeep(snapshots, 14, 8, 12).Count);
        Assert.Empty(BackupRotation.SelectToKeep([], 14, 8, 12));
    }
}
