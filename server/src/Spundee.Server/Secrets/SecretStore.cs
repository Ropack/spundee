using System.Buffers.Text;
using System.Security.Cryptography;
using System.Text;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.EntityFrameworkCore;
using Spundee.Server.Data;

namespace Spundee.Server.Secrets;

/// <summary>
/// The server's secrets (ADR-0021, Secrets): stored encrypted with Data Protection, set only
/// through the local <c>secrets set</c> command and read only by server code. No endpoint ever
/// returns a secret, and no secret is ever logged.
/// </summary>
public interface ISecretStore
{
    /// <summary>Encrypts and stores a secret, replacing an earlier value of the same name.</summary>
    Task SetAsync(string name, ReadOnlyMemory<byte> utf8Value, CancellationToken cancellationToken);

    /// <summary>The decrypted secret, or null when it was never set.</summary>
    Task<string?> GetAsync(string name, CancellationToken cancellationToken);
}

/// <summary>A row of the <c>secrets</c> table: the Data Protection payload of one secret.</summary>
public sealed class StoredSecret
{
    public required string Name { get; set; }

    /// <summary>Base64url of the Data Protection payload (never the plain value).</summary>
    public required string ProtectedValue { get; set; }

    public DateTime UpdatedAtUtc { get; set; }
}

/// <summary>Rules for secret names and values.</summary>
public static class SecretRules
{
    public const int MaxNameLength = 64;

    /// <summary>Largest value in UTF-8 bytes (a PEM private key is about 3 KB).</summary>
    public const int MaxValueBytes = 16 * 1024;

    /// <summary>Lowercase letters, digits, '.', '_' and '-', starting with a letter or digit.</summary>
    public static bool IsValidName(string? name) =>
        !string.IsNullOrEmpty(name)
        && name.Length <= MaxNameLength
        && (char.IsAsciiLetterLower(name[0]) || char.IsAsciiDigit(name[0]))
        && name.All(c => char.IsAsciiLetterLower(c) || char.IsAsciiDigit(c) || c is '.' or '_' or '-');
}

internal sealed class SecretStore(SpundeeDbContext db, IDataProtectionProvider dataProtection, TimeProvider time)
    : ISecretStore
{
    /// <summary>Purpose of every secret's protector; the name is a sub-purpose.</summary>
    public const string Purpose = "Spundee.Server.Secrets.v1";

    public async Task SetAsync(string name, ReadOnlyMemory<byte> utf8Value, CancellationToken cancellationToken)
    {
        CheckName(name);
        if (utf8Value.Length is 0 or > SecretRules.MaxValueBytes)
        {
            throw new ArgumentException(
                $"A secret value must be 1 to {SecretRules.MaxValueBytes} bytes.", nameof(utf8Value));
        }

        var plain = utf8Value.ToArray();
        string protectedValue;
        try
        {
            protectedValue = Base64Url.EncodeToString(Protector(name).Protect(plain));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plain);
        }

        var row = await db.Secrets.FindAsync([name], cancellationToken);
        if (row is null)
        {
            db.Secrets.Add(new StoredSecret
            {
                Name = name,
                ProtectedValue = protectedValue,
                UpdatedAtUtc = time.GetUtcNow().UtcDateTime,
            });
        }
        else
        {
            row.ProtectedValue = protectedValue;
            row.UpdatedAtUtc = time.GetUtcNow().UtcDateTime;
        }

        await db.SaveChangesAsync(cancellationToken);
    }

    public async Task<string?> GetAsync(string name, CancellationToken cancellationToken)
    {
        CheckName(name);
        var row = await db.Secrets.AsNoTracking().SingleOrDefaultAsync(s => s.Name == name, cancellationToken);
        if (row is null)
        {
            return null;
        }

        var plain = Protector(name).Unprotect(Base64Url.DecodeFromChars(row.ProtectedValue));
        try
        {
            return Encoding.UTF8.GetString(plain);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plain);
        }
    }

    // The name is part of the purpose, so a payload copied to another row does not decrypt.
    private IDataProtector Protector(string name) => dataProtection.CreateProtector(Purpose, name);

    private static void CheckName(string name)
    {
        if (!SecretRules.IsValidName(name))
        {
            throw new ArgumentException("Invalid secret name.", nameof(name));
        }
    }
}
