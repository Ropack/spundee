using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;

namespace Spundee.Server.Secrets;

/// <summary>
/// The wire format of the local secrets pipe. There is exactly one request, <c>set</c>; the
/// protocol has no way to read a secret back.
/// </summary>
/// <remarks>
/// Request: magic <c>SPS1</c>, operation byte (1 = set), name length (1 byte), name (ASCII),
/// value length (int32, little endian), value (UTF-8). Response: status byte, message length
/// (1 byte), message (ASCII, never contains the value).
/// </remarks>
internal static class SecretPipeProtocol
{
    /// <summary>Default pipe name (Windows: <c>\\.\pipe\spundee-server-secrets</c>).</summary>
    public const string DefaultPipeName = "spundee-server-secrets";

    public const string PipeNameKey = "Spundee:Secrets:PipeName";

    public const byte SetOperation = 1;

    private static ReadOnlySpan<byte> Magic => "SPS1"u8;

    public static async Task WriteSetRequestAsync(
        Stream stream, string name, ReadOnlyMemory<byte> utf8Value, CancellationToken cancellationToken)
    {
        if (!SecretRules.IsValidName(name))
        {
            throw new ArgumentException("Invalid secret name.", nameof(name));
        }

        var nameBytes = Encoding.ASCII.GetBytes(name);
        var message = new byte[Magic.Length + 2 + nameBytes.Length + 4 + utf8Value.Length];
        try
        {
            var span = message.AsSpan();
            Magic.CopyTo(span);
            span[4] = SetOperation;
            span[5] = (byte)nameBytes.Length;
            nameBytes.CopyTo(span[6..]);
            var offset = 6 + nameBytes.Length;
            BinaryPrimitives.WriteInt32LittleEndian(span[offset..], utf8Value.Length);
            utf8Value.Span.CopyTo(span[(offset + 4)..]);
            await stream.WriteAsync(message, cancellationToken);
            await stream.FlushAsync(cancellationToken);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(message);
        }
    }

    /// <summary>
    /// Reads one set request. Throws <see cref="InvalidDataException"/> for anything else; the
    /// value buffer is the caller's to clear.
    /// </summary>
    public static async Task<(string Name, byte[] Value)> ReadSetRequestAsync(
        Stream stream, CancellationToken cancellationToken)
    {
        var header = new byte[6];
        await stream.ReadExactlyAsync(header, cancellationToken);
        if (!header.AsSpan(0, 4).SequenceEqual(Magic))
        {
            throw new InvalidDataException("Not a secrets pipe request.");
        }

        if (header[4] != SetOperation)
        {
            throw new InvalidDataException("Only the set operation is supported.");
        }

        var nameLength = header[5];
        if (nameLength is 0 or > SecretRules.MaxNameLength)
        {
            throw new InvalidDataException("Invalid secret name.");
        }

        var nameBytes = new byte[nameLength];
        await stream.ReadExactlyAsync(nameBytes, cancellationToken);
        var name = Encoding.ASCII.GetString(nameBytes);
        if (!SecretRules.IsValidName(name))
        {
            throw new InvalidDataException("Invalid secret name.");
        }

        var lengthBytes = new byte[4];
        await stream.ReadExactlyAsync(lengthBytes, cancellationToken);
        var valueLength = BinaryPrimitives.ReadInt32LittleEndian(lengthBytes);
        if (valueLength is <= 0 or > SecretRules.MaxValueBytes)
        {
            throw new InvalidDataException($"A secret value must be 1 to {SecretRules.MaxValueBytes} bytes.");
        }

        var value = new byte[valueLength];
        try
        {
            await stream.ReadExactlyAsync(value, cancellationToken);
        }
        catch
        {
            CryptographicOperations.ZeroMemory(value);
            throw;
        }

        return (name, value);
    }

    public static async Task WriteResponseAsync(
        Stream stream, SecretPipeStatus status, string message, CancellationToken cancellationToken)
    {
        var text = Encoding.ASCII.GetBytes(message.Length > 200 ? message[..200] : message);
        var response = new byte[2 + text.Length];
        response[0] = (byte)status;
        response[1] = (byte)text.Length;
        text.CopyTo(response, 2);
        await stream.WriteAsync(response, cancellationToken);
        await stream.FlushAsync(cancellationToken);
    }

    public static async Task<(SecretPipeStatus Status, string Message)> ReadResponseAsync(
        Stream stream, CancellationToken cancellationToken)
    {
        var header = new byte[2];
        await stream.ReadExactlyAsync(header, cancellationToken);
        var text = new byte[header[1]];
        await stream.ReadExactlyAsync(text, cancellationToken);
        return ((SecretPipeStatus)header[0], Encoding.ASCII.GetString(text));
    }
}

internal enum SecretPipeStatus : byte
{
    Ok = 0,
    InvalidRequest = 1,
    NotAllowed = 2,
    Failed = 3,
}
