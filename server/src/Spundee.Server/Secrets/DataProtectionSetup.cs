using System.Security.Cryptography.X509Certificates;
using Microsoft.AspNetCore.DataProtection;
using Spundee.Server.Configuration;

namespace Spundee.Server.Secrets;

/// <summary>
/// Where the Data Protection key ring is protected from (ADR-0021, Secrets): an X.509
/// certificate from the Windows certificate store (the PC) or from a file (a container or
/// hosting). Bound from the <c>Spundee:DataProtection</c> configuration section.
/// </summary>
public sealed class DataProtectionSettings
{
    public const string SectionName = "Spundee:DataProtection";

    /// <summary>Thumbprint of the current certificate in the Windows store.</summary>
    public string? CertificateThumbprint { get; set; }

    /// <summary>Store of <see cref="CertificateThumbprint"/>: LocalMachine (default) or CurrentUser.</summary>
    public StoreLocation CertificateStoreLocation { get; set; } = StoreLocation.LocalMachine;

    /// <summary>
    /// Thumbprints of earlier certificates, kept after a renewal so keys protected with them
    /// still decrypt. Looked up in the same store.
    /// </summary>
    public IList<string> PreviousCertificateThumbprints { get; } = [];

    /// <summary>
    /// The current certificate as a file instead of a store entry: a PKCS#12 file
    /// (<c>.pfx</c>/<c>.p12</c>) or a PEM file holding the certificate and its private key.
    /// </summary>
    public string? CertificateFile { get; set; }

    /// <summary>File holding the password of the PKCS#12 files (a mounted secret), if any.</summary>
    public string? CertificatePasswordFile { get; set; }

    /// <summary>Earlier certificates as files, same formats and password file.</summary>
    public IList<string> PreviousCertificateFiles { get; } = [];
}

/// <summary>
/// ASP.NET Core Data Protection for the server's secrets: the key ring lives in
/// <see cref="ServerPaths.KeyRingDirectory"/> and every key in it is encrypted with the
/// configured certificate (<c>ProtectKeysWithCertificate</c>). Earlier certificates decrypt
/// older keys after a renewal (<c>UnprotectKeysWithAnyCertificate</c>).
/// </summary>
internal static class DataProtectionSetup
{
    /// <summary>
    /// Fixed application name. Without it the key ring is isolated by the content root path, and a
    /// restore into another install folder or machine could not read it.
    /// </summary>
    public const string ApplicationName = "Spundee.Server";

    public static IServiceCollection AddSpundeeDataProtection(
        this IServiceCollection services,
        IConfiguration configuration,
        IHostEnvironment environment,
        ServerPaths paths)
    {
        var settings = new DataProtectionSettings();
        configuration.GetSection(DataProtectionSettings.SectionName).Bind(settings);

        var builder = services.AddDataProtection()
            .SetApplicationName(ApplicationName)
            .PersistKeysToFileSystem(new DirectoryInfo(paths.KeyRingDirectory));

        var current = LoadCurrent(settings);
        if (current is null)
        {
            if (!environment.IsDevelopment())
            {
                throw new InvalidOperationException(
                    "No Data Protection certificate is configured. Set " +
                    $"{DataProtectionSettings.SectionName}:CertificateThumbprint (Windows store) or " +
                    $"{DataProtectionSettings.SectionName}:CertificateFile; see server/README.md, Secrets.");
            }

            // Development only: the key ring is stored unencrypted (Data Protection logs a warning).
            return services;
        }

        var all = new List<X509Certificate2> { current };
        all.AddRange(LoadPrevious(settings));
        builder.ProtectKeysWithCertificate(current)
            .UnprotectKeysWithAnyCertificate([.. all]);
        return services;
    }

    private static X509Certificate2? LoadCurrent(DataProtectionSettings settings)
    {
        if (!string.IsNullOrWhiteSpace(settings.CertificateFile))
        {
            if (!string.IsNullOrWhiteSpace(settings.CertificateThumbprint))
            {
                throw new InvalidOperationException(
                    "Configure either CertificateThumbprint or CertificateFile for Data Protection, not both.");
            }

            return LoadFile(settings.CertificateFile, settings.CertificatePasswordFile);
        }

        return string.IsNullOrWhiteSpace(settings.CertificateThumbprint)
            ? null
            : LoadFromStore(settings.CertificateThumbprint, settings.CertificateStoreLocation);
    }

    private static IEnumerable<X509Certificate2> LoadPrevious(DataProtectionSettings settings)
    {
        foreach (var thumbprint in settings.PreviousCertificateThumbprints.Where(t => !string.IsNullOrWhiteSpace(t)))
        {
            yield return LoadFromStore(thumbprint, settings.CertificateStoreLocation);
        }

        foreach (var file in settings.PreviousCertificateFiles.Where(f => !string.IsNullOrWhiteSpace(f)))
        {
            yield return LoadFile(file, settings.CertificatePasswordFile);
        }
    }

    private static X509Certificate2 LoadFromStore(string thumbprint, StoreLocation location)
    {
        var normalized = new string([.. thumbprint.Where(char.IsAsciiHexDigit)]);
        using var store = new X509Store(StoreName.My, location);
        store.Open(OpenFlags.ReadOnly | OpenFlags.OpenExistingOnly);
        var found = store.Certificates.Find(X509FindType.FindByThumbprint, normalized, validOnly: false);
        // Dispose every certificate the search returned except the one kept.
        var certificate = found.Count == 1 ? found[0] : null;
        foreach (var other in found.Where(c => !ReferenceEquals(c, certificate)))
        {
            other.Dispose();
        }

        if (certificate is null)
        {
            throw new InvalidOperationException(
                $"Data Protection certificate {normalized} not found in {location}\\My.");
        }

        if (!certificate.HasPrivateKey)
        {
            certificate.Dispose();
            throw new InvalidOperationException(
                $"Data Protection certificate {normalized} has no private key the server can use.");
        }

        return certificate;
    }

    private static X509Certificate2 LoadFile(string path, string? passwordFile)
    {
        X509Certificate2 certificate;
        if (path.EndsWith(".pem", StringComparison.OrdinalIgnoreCase))
        {
            certificate = X509Certificate2.CreateFromPemFile(path);
        }
        else
        {
            var password = string.IsNullOrWhiteSpace(passwordFile)
                ? null
                : File.ReadAllText(passwordFile).TrimEnd('\r', '\n');
            // Ephemeral: the private key stays in memory; nothing is written to a key store.
            var flags = OperatingSystem.IsMacOS()
                ? X509KeyStorageFlags.DefaultKeySet
                : X509KeyStorageFlags.EphemeralKeySet;
            certificate = X509CertificateLoader.LoadPkcs12FromFile(path, password, flags);
        }

        if (!certificate.HasPrivateKey)
        {
            certificate.Dispose();
            throw new InvalidOperationException($"Data Protection certificate file {path} has no private key.");
        }

        return certificate;
    }
}
