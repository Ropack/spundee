namespace Spundee.Server.Blobs;

/// <summary>
/// Content-addressed storage for attachments, keyed by the lowercase hex SHA-256 of the
/// content (ADR-0011, ADR-0021). The folder implementation can later be replaced by
/// S3-compatible object storage.
/// </summary>
public interface IBlobStore
{
    /// <summary>Stores the content and returns its hash. Storing the same content twice keeps one copy.</summary>
    Task<BlobInfo> PutAsync(Stream content, CancellationToken cancellationToken = default);

    /// <summary>Opens the content for reading, or returns <c>null</c> when it is not stored.</summary>
    Task<Stream?> OpenReadAsync(string sha256, CancellationToken cancellationToken = default);

    Task<bool> ExistsAsync(string sha256, CancellationToken cancellationToken = default);

    /// <summary>Deletes the content; returns <c>false</c> when it was not stored.</summary>
    Task<bool> DeleteAsync(string sha256, CancellationToken cancellationToken = default);
}

/// <summary>A stored blob: its lowercase hex SHA-256 and size in bytes.</summary>
public sealed record BlobInfo(string Sha256, long SizeBytes);
