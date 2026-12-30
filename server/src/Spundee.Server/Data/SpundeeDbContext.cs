using Microsoft.EntityFrameworkCore;
using Spundee.Server.Auth;
using Spundee.Server.Investments;
using Spundee.Server.Secrets;

namespace Spundee.Server.Data;

/// <summary>
/// The server database: one SQLite file in WAL mode (ADR-0021). Schema changes are EF Core
/// migrations in <c>Data/Migrations</c>; the Quartz.NET job store tables live in the same file.
/// </summary>
public sealed class SpundeeDbContext(DbContextOptions<SpundeeDbContext> options) : DbContext(options)
{
    /// <summary>Encrypted secrets (see <see cref="ISecretStore"/>).</summary>
    public DbSet<StoredSecret> Secrets => Set<StoredSecret>();

    /// <summary>Allow-listed accounts that signed in (see <see cref="SpundeeUser"/>).</summary>
    public DbSet<SpundeeUser> Users => Set<SpundeeUser>();

    protected override void OnModelCreating(ModelBuilder modelBuilder)
    {
        // OpenIddict applications, authorizations, scopes and tokens (OpenIddict* tables).
        modelBuilder.UseOpenIddict();

        // Trading 212 history (invest_* tables).
        modelBuilder.AddInvestments();

        modelBuilder.Entity<SpundeeUser>(user =>
        {
            user.ToTable("users");
            user.HasKey(u => u.Id);
            user.Property(u => u.Id).HasColumnName("id");
            user.Property(u => u.GoogleSubject).HasColumnName("google_subject").HasMaxLength(255);
            user.HasIndex(u => u.GoogleSubject).IsUnique();
            user.Property(u => u.Email).HasColumnName("email").HasMaxLength(320);
            user.Property(u => u.DisplayName).HasColumnName("display_name").HasMaxLength(200);
            user.Property(u => u.CreatedAtUtc).HasColumnName("created_at_utc");
            user.Property(u => u.LastSignInAtUtc).HasColumnName("last_sign_in_at_utc");
        });

        modelBuilder.Entity<StoredSecret>(secret =>
        {
            secret.ToTable("secrets");
            secret.HasKey(s => s.Name);
            secret.Property(s => s.Name).HasColumnName("name").HasMaxLength(SecretRules.MaxNameLength);
            secret.Property(s => s.ProtectedValue).HasColumnName("protected_value");
            secret.Property(s => s.UpdatedAtUtc).HasColumnName("updated_at_utc");
        });
    }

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
