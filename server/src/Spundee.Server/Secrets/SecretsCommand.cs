using System.Security.Cryptography;

namespace Spundee.Server.Secrets;

/// <summary>
/// <c>Spundee.Server.exe secrets set &lt;name&gt; [--multiline]</c>: reads a secret at a hidden prompt in the
/// owner's console and sends it to the running server over the local secrets pipe. The value is
/// never taken from an argument, an environment variable or redirected input, and never printed.
/// </summary>
internal static class SecretsCommand
{
    public const string CommandName = "secrets";

    public static bool Handles(string[] args) =>
        args.Length > 0 && string.Equals(args[0], CommandName, StringComparison.OrdinalIgnoreCase);

    public const string MultilineOption = "--multiline";

    public static Task<int> RunAsync(
        string[] args, TextWriter output, TextWriter error, CancellationToken cancellationToken) =>
        RunAsync(args, output, error, new SystemConsoleKeys(), Console.IsInputRedirected, cancellationToken);

    internal static async Task<int> RunAsync(
        string[] args,
        TextWriter output,
        TextWriter error,
        IConsoleKeys keys,
        bool inputRedirected,
        CancellationToken cancellationToken,
        string? pipeName = null)
    {
        var multiline = args.Length == 4 && args[3] == MultilineOption;
        if (args.Length is not (3 or 4) || args[1] != "set" || (args.Length == 4 && !multiline))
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

        if (inputRedirected)
        {
            await error.WriteLineAsync(
                "Refusing redirected input: type the secret at the hidden prompt of an interactive console.");
            return 2;
        }

        await output.WriteAsync(multiline
            ? $"Value of {name} (hidden). Paste or type it, then a line with only '{HiddenInput.EndMarker}' and Enter:{Environment.NewLine}"
            : $"Value of {name} (hidden): ");
        await output.FlushAsync(cancellationToken);
        var value = HiddenInput.Read(keys, multiline, out var inputError);
        await output.WriteLineAsync();
        if (value is null)
        {
            await error.WriteLineAsync(inputError);
            return 1;
        }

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

            var client = new SecretPipeClient(pipeName ?? PipeName());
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
        Usage: Spundee.Server secrets set <name> [--multiline]

        Prompts for the value (hidden) and sends it to the running Spundee server, which
        encrypts and stores it. Run it in your own interactive console. The value is one line;
        with --multiline (for example a PEM key) it ends at a line with only '.'.
        """;

    // Same name the server reads from Spundee:Secrets:PipeName (environment Spundee__Secrets__PipeName).
    private static string PipeName() =>
        Environment.GetEnvironmentVariable("Spundee__Secrets__PipeName") is { Length: > 0 } name
            ? name
            : SecretPipeProtocol.DefaultPipeName;
}
