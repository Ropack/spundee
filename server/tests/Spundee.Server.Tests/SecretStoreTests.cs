using System.Security.Cryptography;
using System.Text;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.DependencyInjection;
using Spundee.Server.Secrets;

namespace Spundee.Server.Tests;

public sealed class SecretStoreTests
{
    private const string PlainValue = "plain-test-value-1234567890";

    private static readonly string[] DatabaseFiles = ["spundee.db", "spundee.db-wal"];

    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Set_then_get_returns_the_value_and_the_database_holds_only_ciphertext()
    {
        var dataDirectory = SpundeeServerFactory.NewDataDirectory();
        await using (var factory = new SpundeeServerFactory(dataDirectory: dataDirectory, keepData: true))
        {
            await SetAsync(factory, "spendee.refresh-token", PlainValue);

            Assert.Equal(PlainValue, await GetAsync(factory, "spendee.refresh-token"));
            Assert.Null(await GetAsync(factory, "never-set"));
        }

        // The server is stopped (connections closed), and the files are opened with full sharing
        // anyway, so nothing else holding them can make the read fail.
        try
        {
            var needle = Encoding.UTF8.GetBytes(PlainValue);
            foreach (var file in DatabaseFiles.Select(f => Path.Combine(dataDirectory, f)))
            {
                var bytes = File.Exists(file) ? await ReadSharedAsync(file) : [];
                Assert.Equal(-1, bytes.AsSpan().IndexOf(needle));
            }
        }
        finally
        {
            SqliteConnection.ClearAllPools();
            Directory.Delete(dataDirectory, recursive: true);
        }
    }

    /// <summary>Reads a file without denying other readers or writers (SQLite, Data Protection).</summary>
    internal static async Task<byte[]> ReadSharedAsync(string path)
    {
        await using var stream = new FileStream(
            path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 4096, useAsync: true);
        using var memory = new MemoryStream();
        await stream.CopyToAsync(memory, Ct);
        return memory.ToArray();
    }

    [Fact]
    public async Task Setting_again_replaces_the_value()
    {
        await using var factory = new SpundeeServerFactory();
        await SetAsync(factory, "t212.key", "first");
        await SetAsync(factory, "t212.key", "second");

        Assert.Equal("second", await GetAsync(factory, "t212.key"));
    }

    [Fact]
    public async Task Key_ring_is_encrypted_with_the_certificate()
    {
        await using var factory = new SpundeeServerFactory();
        await SetAsync(factory, "a", PlainValue);

        var keyFiles = Directory.GetFiles(Path.Combine(factory.DataDirectory, "keys"), "key-*.xml");
        Assert.NotEmpty(keyFiles);
        foreach (var file in keyFiles)
        {
            var xml = Encoding.UTF8.GetString(await ReadSharedAsync(file));
            Assert.Contains("encryptedSecret", xml, StringComparison.Ordinal);
            Assert.Contains("EncryptedXmlDecryptor", xml, StringComparison.Ordinal);
            Assert.DoesNotContain("<value>", xml, StringComparison.Ordinal);
        }
    }

    [Fact]
    public async Task Secret_survives_a_restart_with_the_same_certificate()
    {
        var dataDirectory = SpundeeServerFactory.NewDataDirectory();
        await using (var first = new SpundeeServerFactory(dataDirectory: dataDirectory, keepData: true))
        {
            await SetAsync(first, "survivor", PlainValue);
        }

        await using var second = new SpundeeServerFactory(dataDirectory: dataDirectory);
        Assert.Equal(PlainValue, await GetAsync(second, "survivor"));
    }

    [Fact]
    public async Task Another_certificate_cannot_read_the_key_ring()
    {
        var dataDirectory = SpundeeServerFactory.NewDataDirectory();
        await using (var first = new SpundeeServerFactory(dataDirectory: dataDirectory, keepData: true))
        {
            await SetAsync(first, "guarded", PlainValue);
        }

        await using var other = new SpundeeServerFactory(
            dataDirectory: dataDirectory, certificateFile: TestCertificates.Create("other"));
        await Assert.ThrowsAnyAsync<CryptographicException>(() => GetAsync(other, "guarded"));
    }

    [Fact]
    public async Task After_renewal_the_previous_certificate_still_decrypts_old_keys()
    {
        var dataDirectory = SpundeeServerFactory.NewDataDirectory();
        var oldCertificate = TestCertificates.Create("old");
        var newCertificate = TestCertificates.Create("new");
        await using (var before = new SpundeeServerFactory(
            dataDirectory: dataDirectory, keepData: true, certificateFile: oldCertificate))
        {
            await SetAsync(before, "renewed", PlainValue);
        }

        await using var after = new SpundeeServerFactory(
            dataDirectory: dataDirectory, certificateFile: newCertificate, previousCertificateFiles: [oldCertificate]);
        Assert.Equal(PlainValue, await GetAsync(after, "renewed"));
    }

    [Fact]
    public async Task Password_protected_certificate_file_loads_with_its_password_file()
    {
        var passwordFile = Path.Combine(Path.GetTempPath(), "spundee-server-tests", "certs", Guid.NewGuid().ToString("N") + ".txt");
        await File.WriteAllTextAsync(passwordFile, "test-password\n", Ct);
        var certificate = TestCertificates.Create("protected", "test-password");
        await using var factory = new SpundeeServerFactory(
            certificateFile: certificate,
            settings: new Dictionary<string, string> { ["Spundee:DataProtection:CertificatePasswordFile"] = passwordFile });

        using var scope = factory.Services.CreateScope();
        var store = scope.ServiceProvider.GetRequiredService<ISecretStore>();
        await store.SetAsync("p", Encoding.UTF8.GetBytes(PlainValue), Ct);
        Assert.Equal(PlainValue, await store.GetAsync("p", Ct));
    }

    [Fact]
    public async Task Production_refuses_to_start_without_a_certificate()
    {
        await using var factory = new SpundeeServerFactory("Production", certificateFile: string.Empty);
        var exception = Assert.ThrowsAny<Exception>(() => factory.Services);
        Assert.Contains("No Data Protection certificate", exception.ToString(), StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("spendee.refresh-token", true)]
    [InlineData("t212_key", true)]
    [InlineData("0abc", true)]
    [InlineData("", false)]
    [InlineData("Upper", false)]
    [InlineData(".hidden", false)]
    [InlineData("has space", false)]
    [InlineData("slash/name", false)]
    [InlineData("ž", false)]
    public void Secret_names_are_restricted(string name, bool valid) =>
        Assert.Equal(valid, SecretRules.IsValidName(name));

    [Fact]
    public void Secret_names_have_a_length_limit()
    {
        Assert.True(SecretRules.IsValidName(new string('a', SecretRules.MaxNameLength)));
        Assert.False(SecretRules.IsValidName(new string('a', SecretRules.MaxNameLength + 1)));
    }

    internal static async Task SetAsync(SpundeeServerFactory factory, string name, string value)
    {
        using var scope = factory.Services.CreateScope();
        await scope.ServiceProvider.GetRequiredService<ISecretStore>()
            .SetAsync(name, Encoding.UTF8.GetBytes(value), Ct);
    }

    internal static async Task<string?> GetAsync(SpundeeServerFactory factory, string name)
    {
        using var scope = factory.Services.CreateScope();
        return await scope.ServiceProvider.GetRequiredService<ISecretStore>().GetAsync(name, Ct);
    }
}
