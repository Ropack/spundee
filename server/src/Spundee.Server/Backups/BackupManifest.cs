using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Spundee.Server.Backups;

/// <summary>
/// What one snapshot holds (<c>manifest.json</c>, encrypted as <c>manifest.json.enc</c> when the
/// backup is encrypted). Restore checks every file against it.
/// </summary>
public sealed record BackupManifest(
    int FormatVersion,
    DateTime CreatedUtc,
    bool Encrypted,
    string? KeyId,
    BackupFile Database,
    IReadOnlyDictionary<string, long> TableRowCounts,
    IReadOnlyList<BackupBlob> Blobs,
    IReadOnlyList<BackupFile> KeyRingFiles)
{
    public const int CurrentFormatVersion = 1;

    internal static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    };
}

/// <summary>A file of a snapshot: its name in the snapshot and the SHA-256 and size of its plaintext.</summary>
public sealed record BackupFile(string Name, string Sha256, long SizeBytes);

/// <summary>
/// An attachment: its SHA-256 (the blob store key), size, and where the backup stores it,
/// relative to the target's <c>blobs</c> folder.
/// </summary>
public sealed record BackupBlob(string Sha256, long SizeBytes, string StoredPath);

/// <summary>Names inside a backup target (ADR-0024).</summary>
public static class BackupLayout
{
    public const string SnapshotsFolder = "snapshots";
    public const string BlobsFolder = "blobs";
    public const string KeysFolder = "keys";
    public const string PartialPrefix = ".partial-";
    public const string TargetMarkerFile = "spundee-backup.json";
    public const string LockFile = ".lock";
    public const string ManifestFile = "manifest.json";
    public const string EncryptedSuffix = ".enc";
    public const string DatabaseFile = "spundee.db";

    /// <summary>Plain list of the stored blob paths a snapshot references (for cleanup without the key).</summary>
    public const string ObjectsFile = "objects.txt";

    private const string NameFormat = "yyyyMMdd'T'HHmmss'Z'";

    public static string SnapshotName(DateTime utc) => utc.ToString(NameFormat, CultureInfo.InvariantCulture);

    public static bool TryParseSnapshotName(string name, out DateTime utc) =>
        DateTime.TryParseExact(
            name,
            NameFormat,
            CultureInfo.InvariantCulture,
            DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal,
            out utc);
}

/// <summary>
/// <c>spundee-backup.json</c> in the target root: whether the target holds encrypted backups. A
/// target once encrypted never receives a plain backup again, so a missing key setting cannot
/// put plaintext into a cloud folder.
/// </summary>
public sealed record BackupTargetMarker(int FormatVersion, bool Encrypted, string? KeyId);
