using Microsoft.Data.Sqlite;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Spundee.Server.Configuration;
using Spundee.Server.Data;

namespace Spundee.Server.Tests;

public sealed class DatabaseTests
{
    [Fact]
    public async Task Startup_creates_the_database_file_in_the_data_folder_with_all_migrations()
    {
        await using var factory = new SpundeeServerFactory();
        using var client = factory.CreateClient();

        var paths = factory.Services.GetRequiredService<ServerPaths>();
        Assert.Equal(Path.Combine(factory.DataDirectory, "spundee.db"), paths.DatabaseFile);
        Assert.True(File.Exists(paths.DatabaseFile));

        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<SpundeeDbContext>();
        var ct = TestContext.Current.CancellationToken;
        Assert.Empty(await db.Database.GetPendingMigrationsAsync(ct));
        Assert.Contains("20261221191658_InitialCreate", await db.Database.GetAppliedMigrationsAsync(ct));
    }

    [Fact]
    public async Task Database_uses_wal_mode_and_has_the_quartz_tables()
    {
        await using var factory = new SpundeeServerFactory();
        using var client = factory.CreateClient();
        var paths = factory.Services.GetRequiredService<ServerPaths>();
        var ct = TestContext.Current.CancellationToken;

        await using var connection = new SqliteConnection(paths.ConnectionString);
        await connection.OpenAsync(ct);

        Assert.Equal("wal", await ScalarAsync(connection, "PRAGMA journal_mode;", ct));
        Assert.Equal(
            1L,
            await ScalarAsync(
                connection,
                "SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = 'QRTZ_JOB_DETAILS';",
                ct));
    }

    [Fact]
    public async Task Restart_on_an_existing_database_keeps_it_and_applies_nothing_new()
    {
        var dataDirectory = SpundeeServerFactory.NewDataDirectory();
        var ct = TestContext.Current.CancellationToken;
        await using (var first = new SpundeeServerFactory(dataDirectory: dataDirectory, keepData: true))
        {
            using var client = first.CreateClient();
        }

        await using var second = new SpundeeServerFactory(dataDirectory: dataDirectory);
        using var secondClient = second.CreateClient();
        using var response = await secondClient.GetAsync("/health", ct);
        Assert.True(response.IsSuccessStatusCode);

        await using var scope = second.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<SpundeeDbContext>();
        Assert.Equal(db.Database.GetMigrations(), await db.Database.GetAppliedMigrationsAsync(ct));
        Assert.Empty(await db.Database.GetPendingMigrationsAsync(ct));
    }

    [Fact]
    public void Guids_are_stored_as_lowercase_text()
    {
        using var db = new GuidTestContext();
        var property = db.Model.FindEntityType(typeof(GuidRow))!.FindProperty(nameof(GuidRow.Id))!;
        var converter = property.GetTypeMapping().Converter!;

        var id = Guid.Parse("0F8FAD5B-D9CB-469F-A165-70867728950E");
        Assert.Equal("0f8fad5b-d9cb-469f-a165-70867728950e", converter.ConvertToProvider(id));
        Assert.Equal("TEXT", property.GetColumnType());
    }

    private static async Task<object?> ScalarAsync(SqliteConnection connection, string sql, CancellationToken ct)
    {
        await using var command = connection.CreateCommand();
        command.CommandText = sql;
        return await command.ExecuteScalarAsync(ct);
    }

    private sealed class GuidRow
    {
        public Guid Id { get; set; }
    }

    /// <summary>The server's conventions applied to a one-table model.</summary>
    private sealed class GuidTestContext() : DbContext(
        new DbContextOptionsBuilder<GuidTestContext>().UseSqlite("Data Source=:memory:").Options)
    {
        protected override void ConfigureConventions(ModelConfigurationBuilder configurationBuilder) =>
            SpundeeDbContext.ApplyConventions(configurationBuilder);

        protected override void OnModelCreating(ModelBuilder modelBuilder) => modelBuilder.Entity<GuidRow>();
    }
}
