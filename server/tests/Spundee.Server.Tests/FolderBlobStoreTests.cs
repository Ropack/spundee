using System.Security.Cryptography;
using System.Text;
using Spundee.Server.Blobs;

namespace Spundee.Server.Tests;

public sealed class FolderBlobStoreTests : IDisposable
{
    private readonly string _root =
        Path.Combine(Path.GetTempPath(), "spundee-blob-tests", Guid.NewGuid().ToString("N"));

    public void Dispose()
    {
        if (Directory.Exists(_root))
        {
            Directory.Delete(_root, recursive: true);
        }
    }

    [Fact]
    public async Task Put_stores_content_under_its_sha256()
    {
        var store = new FolderBlobStore(_root);
        var content = Encoding.UTF8.GetBytes("receipt photo bytes");
        var expected = Convert.ToHexStringLower(SHA256.HashData(content));
        var ct = TestContext.Current.CancellationToken;

        var info = await store.PutAsync(new MemoryStream(content), ct);

        Assert.Equal(expected, info.Sha256);
        Assert.Equal(content.Length, info.SizeBytes);
        Assert.True(File.Exists(Path.Combine(_root, expected[..2], expected)));
        Assert.True(await store.ExistsAsync(expected, ct));

        await using var stream = await store.OpenReadAsync(expected, ct);
        Assert.NotNull(stream);
        using var copy = new MemoryStream();
        await stream.CopyToAsync(copy, ct);
        Assert.Equal(content, copy.ToArray());
    }

    [Fact]
    public async Task Put_of_the_same_content_twice_keeps_one_file_and_no_temp_files()
    {
        var store = new FolderBlobStore(_root);
        var content = new byte[200_000];
        Random.Shared.NextBytes(content);
        var ct = TestContext.Current.CancellationToken;

        var first = await store.PutAsync(new MemoryStream(content), ct);
        var second = await store.PutAsync(new MemoryStream(content), ct);

        Assert.Equal(first, second);
        Assert.Single(Directory.GetFiles(Path.Combine(_root, first.Sha256[..2])));
        Assert.Empty(Directory.GetFiles(Path.Combine(_root, ".tmp")));
    }

    [Fact]
    public async Task Missing_blob_reads_as_null_and_deletes_as_false()
    {
        var store = new FolderBlobStore(_root);
        var missing = new string('a', 64);
        var ct = TestContext.Current.CancellationToken;

        Assert.Null(await store.OpenReadAsync(missing, ct));
        Assert.False(await store.ExistsAsync(missing, ct));
        Assert.False(await store.DeleteAsync(missing, ct));
    }

    [Fact]
    public async Task Delete_removes_the_blob()
    {
        var store = new FolderBlobStore(_root);
        var ct = TestContext.Current.CancellationToken;
        var info = await store.PutAsync(new MemoryStream([1, 2, 3]), ct);

        Assert.True(await store.DeleteAsync(info.Sha256, ct));
        Assert.False(await store.ExistsAsync(info.Sha256, ct));
    }

    [Fact]
    public void Uppercase_hash_maps_to_the_lowercase_file()
    {
        var store = new FolderBlobStore(_root);
        var hash = new string('A', 64);

        Assert.Equal(Path.Combine(store.RootDirectory, "aa", new string('a', 64)), store.PathFor(hash));
    }

    [Theory]
    [InlineData("")]
    [InlineData("abc")]
    [InlineData("../../../../../../../../../../../../../../../../../../../../../etc/passwd")]
    [InlineData("zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz")]
    public void Anything_but_a_sha256_is_rejected(string key)
    {
        var store = new FolderBlobStore(_root);

        Assert.Throws<ArgumentException>(() => store.PathFor(key));
    }
}
