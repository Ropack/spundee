using System.Security.Cryptography;
using System.Text;

namespace Spundee.Server.Secrets;

/// <summary>
/// <c>Spundee.Server.exe secrets set &lt;name&gt;</c>: reads a secret at a hidden prompt in the
/// owner's console and sends it to the running server over the local secrets pipe. The value is
/// never taken from an argument, an environment variable or redirected input, and never printed.
/// </summary>
internal static class SecretsCommand
{
    public const string CommandName = "secrets";

    public static bool Handles(string[] args) =>
        args.Length > 0 && string.Equals(args[0], CommandName, StringComparison.OrdinalIgnoreCase);

    public static async Task<int> RunAsync(
        string[] args, TextWriter output, TextWriter error, CancellationToken cancellationToken)
    {
        if (args.Length != 3 || args[1] != "set")
        {
            await error.WriteLineAsync(Usage);
            return 2;
        }

        var name = args[2];
        if (!SecretRules.IsValidName(name))
        {
            await error.WriteLineAsync(
                $"Invalid secret name. Use up to {SecretRules.MaxNameLength} lowercase letters, digits, '.', '_' or '-'.");
            return 2;
        }

        if (Console.IsInputRedirected)
        {
            await error.WriteLineAsync(
                "Refusing redirected input: type the secret at the hidden prompt of an interactive console.");
            return 2;
        }

        var value = ReadHidden($"Value of {name} (hidden): ", output);
        try
        {
            if (value.Length == 0)
            {
                await error.WriteLineAsync("Empty value; nothing was sent.");
                return 1;
            }

            if (value.Length > SecretRules.MaxValueBytes)
            {
                await error.WriteLineAsync($"The value is longer than {SecretRules.MaxValueBytes} bytes; nothing was sent.");
                return 1;
            }

            var client = new SecretPipeClient(PipeName());
            var (status, message) = await client.SetAsync(name, value, cancellationToken);
            if (status == SecretPipeStatus.Ok)
            {
                await output.WriteLineAsync($"Secret {name} stored by the server.");
                return 0;
            }

            await error.WriteLineAsync($"The server refused: {message}");
            return 1;
        }
        catch (TimeoutException)
        {
            await error.WriteLineAsync("The Spundee server is not running (no secrets pipe); nothing was sent.");
            return 1;
        }
        catch (UnauthorizedAccessException exception)
        {
            await error.WriteLineAsync(exception.Message);
            return 1;
        }
        catch (IOException exception)
        {
            await error.WriteLineAsync($"Talking to the server failed: {exception.Message}");
            return 1;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(value);
        }
    }

    private const string Usage = """
        Usage: Spundee.Server secrets set <name>

        Prompts for the value (hidden) and sends it to the running Spundee server, which
        encrypts and stores it. Run it in your own interactive console.
        """;

    // Same name the server reads from Spundee:Secrets:PipeName (environment Spundee__Secrets__PipeName).
    private static string PipeName() =>
        Environment.GetEnvironmentVariable("Spundee__Secrets__PipeName") is { Length: > 0 } name
            ? name
            : SecretPipeProtocol.DefaultPipeName;

    /// <summary>Reads a line without echoing it; returns its UTF-8 bytes (the caller clears them).</summary>
    private static byte[] ReadHidden(string prompt, TextWriter output)
    {
        output.Write(prompt);
        output.Flush();
        var chars = new char[256];
        var length = 0;
        try
        {
            while (true)
            {
                var key = Console.ReadKey(intercept: true);
                if (key.Key == ConsoleKey.Enter)
                {
                    break;
                }

                if (key.Key == ConsoleKey.Backspace)
                {
                    if (length > 0)
                    {
                        chars[--length] = '\0';
                    }

                    continue;
                }

                if (key.KeyChar == '\0' || char.IsControl(key.KeyChar))
                {
                    continue;
                }

                if (length == chars.Length)
                {
                    var bigger = new char[chars.Length * 2];
                    chars.AsSpan(0, length).CopyTo(bigger);
                    Array.Clear(chars);
                    chars = bigger;
                }

                chars[length++] = key.KeyChar;
            }

            output.WriteLine();
            return Encoding.UTF8.GetBytes(chars, 0, length);
        }
        finally
        {
            Array.Clear(chars);
        }
    }
}
