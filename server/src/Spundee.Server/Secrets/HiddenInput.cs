using System.Text;

namespace Spundee.Server.Secrets;

/// <summary>Key input of the console; replaced in tests.</summary>
internal interface IConsoleKeys
{
    bool KeyAvailable { get; }

    ConsoleKeyInfo ReadKey();

    /// <summary>Waits a moment for more input to arrive (a paste is delivered in bursts).</summary>
    void Pause();
}

internal sealed class SystemConsoleKeys : IConsoleKeys
{
    public bool KeyAvailable => Console.KeyAvailable;

    public ConsoleKeyInfo ReadKey() => Console.ReadKey(intercept: true);

    public void Pause() => Thread.Sleep(50);
}

/// <summary>
/// Reads a secret without echoing it. After the value ends, every key still waiting in the
/// console input is read and thrown away, so nothing of a paste reaches the shell that runs
/// next (and its history file). If that left-over input held anything but line breaks, the
/// value is refused: a multi-line paste into the single-line prompt would otherwise store only
/// its first line.
/// </summary>
internal static class HiddenInput
{
    /// <summary>A line with only this ends a multi-line value.</summary>
    public const string EndMarker = ".";

    /// <summary>Consecutive empty checks after which pending input counts as drained.</summary>
    private const int QuietChecks = 4;

    /// <summary>
    /// The value as UTF-8 (the caller clears it), or null with <paramref name="error"/> set when
    /// it is refused. Single-line: up to the first line break. Multi-line: lines up to a line
    /// with only <see cref="EndMarker"/>, joined with <c>\n</c>, the end marker not included.
    /// </summary>
    public static byte[]? Read(IConsoleKeys keys, bool multiline, out string? error)
    {
        var text = new StringBuilder();
        var line = new StringBuilder();
        try
        {
            var previousWasCarriageReturn = false;
            while (true)
            {
                var key = keys.ReadKey();
                var isLineFeed = key.KeyChar == '\n';
                var isLineEnd = key.Key == ConsoleKey.Enter || key.KeyChar is '\r' or '\n';
                if (isLineFeed && previousWasCarriageReturn)
                {
                    // The second half of a CRLF line break.
                    previousWasCarriageReturn = false;
                    continue;
                }

                previousWasCarriageReturn = key.KeyChar == '\r' || (key.Key == ConsoleKey.Enter && !isLineFeed);
                if (isLineEnd)
                {
                    if (!multiline)
                    {
                        text.Append(line);
                        break;
                    }

                    if (line.Length == EndMarker.Length && line.ToString() == EndMarker)
                    {
                        if (text.Length > 0)
                        {
                            text.Length--; // the '\n' after the last line
                        }

                        break;
                    }

                    text.Append(line).Append('\n');
                    Clear(line);
                    continue;
                }

                if (key.Key == ConsoleKey.Backspace)
                {
                    if (line.Length > 0)
                    {
                        line[^1] = '\0';
                        line.Length--;
                    }

                    continue;
                }

                if (key.KeyChar == '\0' || char.IsControl(key.KeyChar))
                {
                    continue;
                }

                line.Append(key.KeyChar);
            }

            if (DrainPending(keys))
            {
                error = multiline
                    ? "More input followed the end marker; nothing was sent."
                    : "The value has more than one line; nothing was sent. For a multi-line value " +
                      "(such as a PEM key) use: secrets set <name> --multiline";
                return null;
            }

            error = null;
            return Encoding.UTF8.GetBytes(text.ToString());
        }
        finally
        {
            Clear(line);
            Clear(text);
        }
    }

    /// <summary>Reads and discards all pending input; true when it held more than line breaks.</summary>
    private static bool DrainPending(IConsoleKeys keys)
    {
        var content = false;
        var quiet = 0;
        while (quiet < QuietChecks)
        {
            if (keys.KeyAvailable)
            {
                var key = keys.ReadKey();
                content |= !(key.Key == ConsoleKey.Enter || key.KeyChar is '\r' or '\n' or '\0');
                quiet = 0;
            }
            else
            {
                keys.Pause();
                quiet++;
            }
        }

        return content;
    }

    private static void Clear(StringBuilder builder)
    {
        for (var i = 0; i < builder.Length; i++)
        {
            builder[i] = '\0';
        }

        builder.Clear();
    }
}
