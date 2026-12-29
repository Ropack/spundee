using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

namespace Spundee.Server.Tests;

/// <summary>Self-signed RSA certificates written as PKCS#12 files, standing in for the Data Protection certificate.</summary>
public static class TestCertificates
{
    private static readonly Lazy<string> SharedFile = new(() => Create("shared"));

    /// <summary>One certificate file shared by every test that does not care which certificate it uses.</summary>
    public static string Shared => SharedFile.Value;

    /// <summary>Creates a new certificate and returns the path of its PKCS#12 file (no password unless given).</summary>
    public static string Create(string label, string? password = null)
    {
        var directory = Path.Combine(Path.GetTempPath(), "spundee-server-tests", "certs");
        Directory.CreateDirectory(directory);
        var path = Path.Combine(directory, $"{label}-{Guid.NewGuid():N}.pfx");

        using var rsa = RSA.Create(2048);
        var request = new CertificateRequest(
            $"CN=Spundee test Data Protection {label}", rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        request.CertificateExtensions.Add(new X509KeyUsageExtension(
            X509KeyUsageFlags.KeyEncipherment | X509KeyUsageFlags.DataEncipherment, critical: true));
        using var certificate = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddYears(1));
        File.WriteAllBytes(path, certificate.Export(X509ContentType.Pkcs12, password));
        return path;
    }
}
