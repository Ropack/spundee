using System.Security.Cryptography;
using Spundee.Server.Backups;

namespace Spundee.Server.Tests;

public sealed class BackupEncryptionTests
{
    private static readonly Lazy<RSA> Key = new(() => RSA.Create(2048));

    [Theory]
    [InlineData(0)]
    [InlineData(1)]
    [InlineData(BackupEncryption.ChunkSize - 1)]
    [InlineData(BackupEncryption.ChunkSize)]
    [InlineData(BackupEncryption.ChunkSize + 1)]
    [InlineData((3 * BackupEncryption.ChunkSize) + 17)]
    public async Task Round_trips_any_length(int length)
    {
        var plain = RandomNumberGenerator.GetBytes(length);
        var encrypted = await EncryptAsync(plain, Key.Value);

        Assert.Equal(plain, await DecryptAsync(encrypted, Key.Value));
        if (length > 16)
        {
            Assert.Equal(-1, encrypted.AsSpan().IndexOf(plain.AsSpan(0, 16)));
        }
    }

    [Fact]
    public async Task Same_content_encrypts_differently_each_time()
    {
        var plain = RandomNumberGenerator.GetBytes(1000);
        Assert.NotEqual(await EncryptAsync(plain, Key.Value), await EncryptAsync(plain, Key.Value));
    }

    [Fact]
    public async Task A_changed_byte_fails()
    {
        var encrypted = await EncryptAsync(RandomNumberGenerator.GetBytes(1000), Key.Value);
        encrypted[^20] ^= 1;
        await Assert.ThrowsAnyAsync<CryptographicException>(() => DecryptAsync(encrypted, Key.Value));
    }

    [Fact]
    public async Task A_file_cut_at_a_chunk_boundary_fails()
    {
        var encrypted = await EncryptAsync(RandomNumberGenerator.GetBytes(2 * BackupEncryption.ChunkSize + 10), Key.Value);
        // Drop the last chunk (10 bytes + tag): the remaining chunks are intact but none is marked last.
        var cut = encrypted.AsSpan(0, encrypted.Length - 10 - BackupEncryption.TagSize).ToArray();
        await Assert.ThrowsAnyAsync<CryptographicException>(() => DecryptAsync(cut, Key.Value));
    }

    [Fact]
    public async Task Another_key_is_refused_by_key_id()
    {
        var encrypted = await EncryptAsync([1, 2, 3], Key.Value);
        using var other = RSA.Create(2048);
        var error = await Assert.ThrowsAnyAsync<CryptographicException>(() => DecryptAsync(encrypted, other));
        Assert.Contains(BackupEncryption.KeyId(Key.Value), error.Message, StringComparison.Ordinal);
    }

    [Fact]
    public void Key_pair_files_load_with_the_password_only()
    {
        var folder = Directory.CreateTempSubdirectory("spundee-backup-key-");
        try
        {
            var (publicPem, privatePem) = BackupEncryption.CreateKeyPair("correct horse battery");
            var publicFile = Path.Combine(folder.FullName, "public.pem");
            var privateFile = Path.Combine(folder.FullName, "private.pem");
            File.WriteAllText(publicFile, publicPem);
            File.WriteAllText(privateFile, privatePem);

            Assert.True(BackupEncryption.IsPasswordProtected(privateFile));
            using var publicKey = BackupEncryption.LoadPublicKey(publicFile);
            using var privateKey = BackupEncryption.LoadPrivateKey(privateFile, "correct horse battery");
            Assert.Equal(BackupEncryption.KeyId(publicKey), BackupEncryption.KeyId(privateKey));
            Assert.Equal(BackupEncryption.KeySizeBits, publicKey.KeySize);
            Assert.ThrowsAny<CryptographicException>(() => BackupEncryption.LoadPrivateKey(privateFile, "wrong"));
        }
        finally
        {
            folder.Delete(recursive: true);
        }
    }

    private static async Task<byte[]> EncryptAsync(byte[] plain, RSA key)
    {
        using var output = new MemoryStream();
        await BackupEncryption.EncryptAsync(new MemoryStream(plain), output, key, TestContext.Current.CancellationToken);
        return output.ToArray();
    }

    private static async Task<byte[]> DecryptAsync(byte[] encrypted, RSA key)
    {
        using var output = new MemoryStream();
        await BackupEncryption.DecryptAsync(new MemoryStream(encrypted), output, key, TestContext.Current.CancellationToken);
        return output.ToArray();
    }
}
