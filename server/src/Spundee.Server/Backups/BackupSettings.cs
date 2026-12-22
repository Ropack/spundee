using Spundee.Server.Configuration;

namespace Spundee.Server.Backups;

/// <summary>
/// Backup settings, bound from the <c>Spundee:Backup</c> configuration section (ADR-0024).
/// </summary>
public sealed class BackupSettings
{
    public const string SectionName = "Spundee:Backup";

    /// <summary>Whether the nightly job runs. The on-demand command works either way.</summary>
    public bool Enabled { get; set; } = true;

    /// <summary>
    /// Backup folder. Empty: <c>backups</c> inside the data folder (same disk, protects against
    /// mistakes and corruption, not against a disk failure). A relative path is resolved against
    /// the content root.
    /// </summary>
    public string? TargetPath { get; set; }

    /// <summary>
    /// PEM file with the owner's backup public key. When set, every file written to the target
    /// is encrypted to it; required for a cloud-synced target.
    /// </summary>
    public string? PublicKeyFile { get; set; }

    /// <summary>Quartz cron expression of the nightly backup (server local time). Default 02:30.</summary>
    public string Schedule { get; set; } = "0 30 2 * * ?";

    /// <summary>A scheduled run is skipped when the newest snapshot is younger than this.</summary>
    public TimeSpan SkipIfNewerThan { get; set; } = TimeSpan.FromHours(12);

    /// <summary>Delay after server start of the catch-up run (a missed night while the PC was off).</summary>
    public TimeSpan CatchUpDelay { get; set; } = TimeSpan.FromMinutes(5);

    public int KeepDaily { get; set; } = 14;

    public int KeepWeekly { get; set; } = 8;

    public int KeepMonthly { get; set; } = 12;

    public static BackupSettings Bind(IConfiguration configuration)
    {
        ArgumentNullException.ThrowIfNull(configuration);
        var settings = new BackupSettings();
        configuration.GetSection(SectionName).Bind(settings);
        return settings;
    }

    /// <summary>The target folder as a full path.</summary>
    public string ResolveTarget(ServerPaths paths, string contentRoot)
    {
        ArgumentNullException.ThrowIfNull(paths);
        return string.IsNullOrWhiteSpace(TargetPath)
            ? Path.Combine(paths.DataDirectory, "backups")
            : Path.GetFullPath(TargetPath, contentRoot);
    }

    /// <summary>The public key file as a full path, or null when backups are not encrypted.</summary>
    public string? ResolvePublicKeyFile(string contentRoot) =>
        string.IsNullOrWhiteSpace(PublicKeyFile) ? null : Path.GetFullPath(PublicKeyFile, contentRoot);
}
