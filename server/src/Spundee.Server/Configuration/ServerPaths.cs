using Microsoft.Data.Sqlite;

namespace Spundee.Server.Configuration;

/// <summary>
/// Where the server keeps its data: the SQLite database, the attachment folder and the Data
/// Protection key ring.
/// </summary>
/// <remarks>
/// The folder comes from the <c>Spundee:DataPath</c> setting (any standard .NET configuration
/// source, for example the <c>Spundee__DataPath</c> environment variable). A relative path is
/// resolved against the content root. Without a setting it is
/// <c>%PROGRAMDATA%\spundee\server</c> on Windows and <c>/var/lib/spundee</c> elsewhere
/// (the container).
/// </remarks>
public sealed record ServerPaths(string DataDirectory)
{
    public const string DataPathKey = "Spundee:DataPath";

    public string DatabaseFile => Path.Combine(DataDirectory, "spundee.db");

    public string BlobDirectory => Path.Combine(DataDirectory, "blobs");

    /// <summary>Data Protection key ring (XML files, each key encrypted with the certificate).</summary>
    public string KeyRingDirectory => Path.Combine(DataDirectory, "keys");

    public string ConnectionString => new SqliteConnectionStringBuilder
    {
        DataSource = DatabaseFile,
        Mode = SqliteOpenMode.ReadWriteCreate,
        ForeignKeys = true,
    }.ToString();

    public static ServerPaths Resolve(IConfiguration configuration, IHostEnvironment environment)
    {
        var configured = configuration[DataPathKey];
        var directory = string.IsNullOrWhiteSpace(configured)
            ? DefaultDataDirectory()
            : Path.GetFullPath(configured, environment.ContentRootPath);
        return new ServerPaths(directory);
    }

    public static string DefaultDataDirectory() => OperatingSystem.IsWindows()
        ? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "spundee",
            "server")
        : "/var/lib/spundee";
}
