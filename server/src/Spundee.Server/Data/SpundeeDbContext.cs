using Microsoft.EntityFrameworkCore;

namespace Spundee.Server.Data;

/// <summary>
/// The server database: one SQLite file in WAL mode (ADR-0021). Schema changes are EF Core
/// migrations in <c>Data/Migrations</c>; the Quartz.NET job store tables live in the same file.
/// </summary>
public sealed class SpundeeDbContext(DbContextOptions<SpundeeDbContext> options) : DbContext(options)
{
    protected override void ConfigureConventions(ModelConfigurationBuilder configurationBuilder) =>
        ApplyConventions(configurationBuilder);

    /// <summary>Column conventions of every server table.</summary>
    public static void ApplyConventions(ModelConfigurationBuilder configurationBuilder)
    {
        ArgumentNullException.ThrowIfNull(configurationBuilder);
        // Portable column types (ADR-0011, ADR-0021): client-generated UUIDs are stored as
        // lowercase text, the form the Dart clients use. Money is a long (integer minor units).
        configurationBuilder.Properties<Guid>().HaveConversion<string>().HaveMaxLength(36);
    }
}
