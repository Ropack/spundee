using System.Security.Cryptography;

namespace Spundee.Server.Blobs;

/// <summary>
/// Stores blobs as files <c>&lt;root&gt;/&lt;first 2 hex&gt;/&lt;sha256&gt;</c>. New content is written to
/// <c>&lt;root&gt;/.tmp</c> while it is hashed and then moved into place, so a reader never sees a
/// partial file.
/// </summary>
public sealed class FolderBlobStore(string rootDirectory) : IBlobStore
{
    private const int BufferSize = 81920;

    public string RootDirectory { get; } = Path.GetFullPath(rootDirectory);

    public async Task<BlobInfo> PutAsync(Stream content, CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(content);

        var tempDirectory = Path.Combine(RootDirectory, ".tmp");
        Directory.CreateDirectory(tempDirectory);
        var tempFile = Path.Combine(tempDirectory, Guid.NewGuid().ToString("N"));

        try
        {
            string sha256;
            long size = 0;
            await using (var output = new FileStream(
                tempFile, FileMode.CreateNew, FileAccess.Write, FileShare.None, BufferSize, useAsync: true))
            {
                using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
                var buffer = new byte[BufferSize];
                int read;
                while ((read = await content.ReadAsync(buffer, cancellationToken)) > 0)
                {
                    hash.AppendData(buffer, 0, read);
                    await output.WriteAsync(buffer.AsMemory(0, read), cancellationToken);
                    size += read;
                }

                await output.FlushAsync(cancellationToken);
                sha256 = Convert.ToHexStringLower(hash.GetHashAndReset());
            }

            var target = PathFor(sha256);
            if (!File.Exists(target))
            {
                Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                try
                {
                    File.Move(tempFile, target, overwrite: false);
                }
                catch (IOException) when (File.Exists(target))
                {
                    // Stored by a concurrent writer; the content is the same.
                }
            }

            return new BlobInfo(sha256, size);
        }
        finally
        {
            File.Delete(tempFile);
        }
    }

    public Task<Stream?> OpenReadAsync(string sha256, CancellationToken cancellationToken = default)
    {
        var path = PathFor(sha256);
        if (!File.Exists(path))
        {
            return Task.FromResult<Stream?>(null);
        }

        Stream stream = new FileStream(
            path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete, BufferSize, useAsync: true);
        return Task.FromResult<Stream?>(stream);
    }

    public Task<bool> ExistsAsync(string sha256, CancellationToken cancellationToken = default) =>
        Task.FromResult(File.Exists(PathFor(sha256)));

    public Task<bool> DeleteAsync(string sha256, CancellationToken cancellationToken = default)
    {
        var path = PathFor(sha256);
        if (!File.Exists(path))
        {
            return Task.FromResult(false);
        }

        File.Delete(path);
        return Task.FromResult(true);
    }

    /// <summary>The file of a hash. Rejects anything but 64 hex digits, so no path can escape the root.</summary>
    public string PathFor(string sha256)
    {
        ArgumentNullException.ThrowIfNull(sha256);
        if (sha256.Length != 64 || !sha256.All(char.IsAsciiHexDigit))
        {
            throw new ArgumentException("Expected a SHA-256 hash as 64 hex digits.", nameof(sha256));
        }

        var key = sha256.ToLowerInvariant();
        return Path.Combine(RootDirectory, key[..2], key);
    }
}
