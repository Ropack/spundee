using System.Buffers.Binary;
using System.Security.Cryptography;

namespace Spundee.Server.Backups;

/// <summary>
/// Encryption of backup files to the owner's backup key (ADR-0024). The server holds only the
/// RSA public key; the private key (a password-protected PEM file) stays with the owner and is
/// needed only to restore.
/// </summary>
/// <remarks>
/// <para>File format, version 1:</para>
/// <code>
/// magic       8 bytes  "SPBKENC1"
/// key id     32 bytes  SHA-256 of the public key (SubjectPublicKeyInfo DER)
/// key length  2 bytes  big endian, length of the wrapped key
/// wrapped key          RSA-OAEP-SHA256 of a random 32-byte AES key, new for every file
/// chunks               AES-256-GCM, 64 KiB of plaintext each (the last one shorter, possibly
///                      empty), each followed by its 16-byte tag
/// </code>
/// <para>
/// The nonce of chunk <c>n</c> is <c>00 00 00 || n (8 bytes, big endian) || last</c>, where
/// <c>last</c> is 1 for the final chunk and 0 otherwise, so a truncated or reordered file fails
/// to decrypt (the STREAM construction). Every chunk authenticates the header as associated data.
/// The key is used for one file only, so the counter nonce never repeats under a key.
/// </para>
/// </remarks>
public static class BackupEncryption
{
    public const int ChunkSize = 64 * 1024;
    public const int TagSize = 16;
    public const int KeySizeBits = 4096;

    private const int NonceSize = 12;
    private const int ContentKeySize = 32;
    private static readonly byte[] Magic = "SPBKENC1"u8.ToArray();

    /// <summary>The id of a public key: lowercase hex SHA-256 of its SubjectPublicKeyInfo.</summary>
    public static string KeyId(RSA key)
    {
        ArgumentNullException.ThrowIfNull(key);
        return Convert.ToHexStringLower(KeyIdBytes(key));
    }

    private static byte[] KeyIdBytes(RSA key) => SHA256.HashData(key.ExportSubjectPublicKeyInfo());

    /// <summary>Reads an RSA public key from a PEM file ("PUBLIC KEY" or a certificate).</summary>
    public static RSA LoadPublicKey(string pemFile)
    {
        var rsa = RSA.Create();
        try
        {
            rsa.ImportFromPem(File.ReadAllText(pemFile));
            return rsa;
        }
        catch
        {
            rsa.Dispose();
            throw;
        }
    }

    /// <summary>Reads the owner's private key from a PEM file, encrypted with a password or not.</summary>
    public static RSA LoadPrivateKey(string pemFile, ReadOnlySpan<char> password)
    {
        var pem = File.ReadAllText(pemFile);
        var rsa = RSA.Create();
        try
        {
            if (pem.Contains("ENCRYPTED PRIVATE KEY", StringComparison.Ordinal))
            {
                rsa.ImportFromEncryptedPem(pem, password);
            }
            else
            {
                rsa.ImportFromPem(pem);
            }

            return rsa;
        }
        catch
        {
            rsa.Dispose();
            throw;
        }
    }

    /// <summary>Whether a PEM private key file needs a password.</summary>
    public static bool IsPasswordProtected(string pemFile) =>
        File.ReadAllText(pemFile).Contains("ENCRYPTED PRIVATE KEY", StringComparison.Ordinal);

    /// <summary>
    /// A new backup key: the public key as PEM and the private key as PKCS#8 PEM encrypted with
    /// <paramref name="password"/> (AES-256-CBC, PBKDF2-SHA256).
    /// </summary>
    public static (string PublicPem, string PrivatePem) CreateKeyPair(ReadOnlySpan<char> password)
    {
        using var rsa = RSA.Create(KeySizeBits);
        var publicPem = rsa.ExportSubjectPublicKeyInfoPem();
        var privatePem = rsa.ExportEncryptedPkcs8PrivateKeyPem(
            password,
            new PbeParameters(PbeEncryptionAlgorithm.Aes256Cbc, HashAlgorithmName.SHA256, iterationCount: 600_000));
        return (publicPem, privatePem);
    }

    public static async Task EncryptAsync(
        Stream plaintext, Stream output, RSA publicKey, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(plaintext);
        ArgumentNullException.ThrowIfNull(output);
        ArgumentNullException.ThrowIfNull(publicKey);

        var contentKey = RandomNumberGenerator.GetBytes(ContentKeySize);
        try
        {
            var wrapped = publicKey.Encrypt(contentKey, RSAEncryptionPadding.OaepSHA256);
            var header = new byte[Magic.Length + 32 + 2 + wrapped.Length];
            Magic.CopyTo(header, 0);
            KeyIdBytes(publicKey).CopyTo(header, Magic.Length);
            BinaryPrimitives.WriteUInt16BigEndian(header.AsSpan(Magic.Length + 32), checked((ushort)wrapped.Length));
            wrapped.CopyTo(header, Magic.Length + 32 + 2);
            await output.WriteAsync(header, cancellationToken);

            using var aes = new AesGcm(contentKey, TagSize);
            var current = new byte[ChunkSize];
            var next = new byte[ChunkSize];
            var cipher = new byte[ChunkSize + TagSize];
            var currentLength = await plaintext.ReadAtLeastAsync(current, ChunkSize, throwOnEndOfStream: false, cancellationToken);
            for (ulong counter = 0; ; counter++)
            {
                // Read ahead: a chunk is the last one when nothing follows it.
                var nextLength = currentLength == ChunkSize
                    ? await plaintext.ReadAtLeastAsync(next, ChunkSize, throwOnEndOfStream: false, cancellationToken)
                    : 0;
                var last = nextLength == 0;
                var nonce = Nonce(counter, last);
                aes.Encrypt(
                    nonce,
                    current.AsSpan(0, currentLength),
                    cipher.AsSpan(0, currentLength),
                    cipher.AsSpan(currentLength, TagSize),
                    header);
                await output.WriteAsync(cipher.AsMemory(0, currentLength + TagSize), cancellationToken);
                if (last)
                {
                    break;
                }

                (current, next) = (next, current);
                currentLength = nextLength;
            }

            CryptographicOperations.ZeroMemory(current);
            CryptographicOperations.ZeroMemory(next);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(contentKey);
        }
    }

    /// <exception cref="CryptographicException">
    /// The file is not an encrypted backup file, was made for another key, or was changed or truncated.
    /// </exception>
    public static async Task DecryptAsync(
        Stream encrypted, Stream output, RSA privateKey, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(encrypted);
        ArgumentNullException.ThrowIfNull(output);
        ArgumentNullException.ThrowIfNull(privateKey);

        var prefix = new byte[Magic.Length + 32 + 2];
        await ReadExactlyOrThrowAsync(encrypted, prefix, cancellationToken);
        if (!prefix.AsSpan(0, Magic.Length).SequenceEqual(Magic))
        {
            throw new CryptographicException("Not an encrypted Spundee backup file.");
        }

        if (!prefix.AsSpan(Magic.Length, 32).SequenceEqual(KeyIdBytes(privateKey)))
        {
            throw new CryptographicException(
                $"The file was encrypted for backup key {Convert.ToHexStringLower(prefix.AsSpan(Magic.Length, 32))}, " +
                $"not for the given key {KeyId(privateKey)}.");
        }

        var wrappedLength = BinaryPrimitives.ReadUInt16BigEndian(prefix.AsSpan(Magic.Length + 32));
        var header = new byte[prefix.Length + wrappedLength];
        prefix.CopyTo(header, 0);
        await ReadExactlyOrThrowAsync(encrypted, header.AsMemory(prefix.Length), cancellationToken);
        var contentKey = privateKey.Decrypt(header.AsSpan(prefix.Length).ToArray(), RSAEncryptionPadding.OaepSHA256);
        try
        {
            using var aes = new AesGcm(contentKey, TagSize);
            var current = new byte[ChunkSize + TagSize];
            var next = new byte[ChunkSize + TagSize];
            var plain = new byte[ChunkSize];
            var currentLength = await encrypted.ReadAtLeastAsync(current, current.Length, throwOnEndOfStream: false, cancellationToken);
            for (ulong counter = 0; ; counter++)
            {
                if (currentLength < TagSize)
                {
                    throw new CryptographicException("The encrypted backup file is truncated.");
                }

                var nextLength = currentLength == current.Length
                    ? await encrypted.ReadAtLeastAsync(next, next.Length, throwOnEndOfStream: false, cancellationToken)
                    : 0;
                var last = nextLength == 0;
                var plainLength = currentLength - TagSize;
                aes.Decrypt(
                    Nonce(counter, last),
                    current.AsSpan(0, plainLength),
                    current.AsSpan(plainLength, TagSize),
                    plain.AsSpan(0, plainLength),
                    header);
                await output.WriteAsync(plain.AsMemory(0, plainLength), cancellationToken);
                if (last)
                {
                    break;
                }

                (current, next) = (next, current);
                currentLength = nextLength;
            }

            CryptographicOperations.ZeroMemory(plain);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(contentKey);
        }
    }

    private static byte[] Nonce(ulong counter, bool last)
    {
        var nonce = new byte[NonceSize];
        BinaryPrimitives.WriteUInt64BigEndian(nonce.AsSpan(3), counter);
        nonce[NonceSize - 1] = last ? (byte)1 : (byte)0;
        return nonce;
    }

    private static async Task ReadExactlyOrThrowAsync(Stream stream, Memory<byte> buffer, CancellationToken cancellationToken)
    {
        try
        {
            await stream.ReadExactlyAsync(buffer, cancellationToken);
        }
        catch (EndOfStreamException exception)
        {
            throw new CryptographicException("The encrypted backup file is truncated.", exception);
        }
    }
}
