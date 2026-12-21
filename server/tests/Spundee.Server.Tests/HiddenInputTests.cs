using Microsoft.Extensions.DependencyInjection;
using Spundee.Server.Secrets;

namespace Spundee.Server.Tests;

public sealed class HiddenInputTests
{
    private const string Pem = "-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0BAQEFAASC\nBKcwggSjAgEAAoIBAQC7\n-----END PRIVATE KEY-----";

    [Fact]
    public void Single_line_ends_at_enter()
    {
        var keys = new FakeKeys("abc\r");
        Assert.Equal("abc", Read(keys, multiline: false, out var error));
        Assert.Null(error);
    }

    [Fact]
    public void Trailing_line_break_of_a_paste_is_not_a_second_line()
    {
        var keys = new FakeKeys("token-123\r\n");
        Assert.Equal("token-123", Read(keys, multiline: false, out _));
        Assert.True(keys.IsEmpty);
    }

    [Fact]
    public void Backspace_removes_the_last_character()
    {
        var keys = new FakeKeys("abx\bc\r");
        Assert.Equal("abc", Read(keys, multiline: false, out _));
    }

    [Theory]
    [InlineData("\r\n")]
    [InlineData("\r")]
    [InlineData("\n")]
    public void Multi_line_paste_into_the_single_line_prompt_is_refused_and_fully_drained(string lineBreak)
    {
        var keys = new FakeKeys(Pem.Replace("\n", lineBreak, StringComparison.Ordinal) + lineBreak);

        Assert.Null(Read(keys, multiline: false, out var error));
        Assert.Contains("nothing was sent", error, StringComparison.Ordinal);
        Assert.Contains("--multiline", error, StringComparison.Ordinal);
        // Nothing is left for the shell that reads the console next.
        Assert.True(keys.IsEmpty);
    }

    [Fact]
    public void Input_that_arrives_in_a_later_burst_is_drained_too()
    {
        var keys = new FakeKeys("first\r", "second line\r", "third\r");

        Assert.Null(Read(keys, multiline: false, out _));
        Assert.True(keys.IsEmpty);
    }

    [Theory]
    [InlineData("\r\n")]
    [InlineData("\r")]
    public void Multiline_reads_up_to_the_end_marker(string lineBreak)
    {
        var keys = new FakeKeys((Pem + "\n.\n").Replace("\n", lineBreak, StringComparison.Ordinal));

        Assert.Equal(Pem, Read(keys, multiline: true, out var error));
        Assert.Null(error);
        Assert.True(keys.IsEmpty);
    }

    [Fact]
    public void Multiline_refuses_input_after_the_end_marker()
    {
        var keys = new FakeKeys("line\r.\rleftover\r");

        Assert.Null(Read(keys, multiline: true, out var error));
        Assert.Contains("nothing was sent", error, StringComparison.Ordinal);
        Assert.True(keys.IsEmpty);
    }

    [Fact]
    public async Task Command_sends_nothing_for_a_multi_line_paste_and_stores_it_with_multiline()
    {
        await using var factory = new SpundeeServerFactory();
        await factory.Services.GetRequiredService<SecretPipeListener>().Listening
            .WaitAsync(TimeSpan.FromSeconds(10), TestContext.Current.CancellationToken);

        using var output = new StringWriter();
        using var error = new StringWriter();
        var refused = await SecretsCommand.RunAsync(
            ["secrets", "set", "bank.key"], output, error, new FakeKeys(Pem.Replace("\n", "\r", StringComparison.Ordinal) + "\r"),
            inputRedirected: false, TestContext.Current.CancellationToken, factory.PipeName);
        Assert.Equal(1, refused);
        Assert.Null(await SecretStoreTests.GetAsync(factory, "bank.key"));

        var stored = await SecretsCommand.RunAsync(
            ["secrets", "set", "bank.key", "--multiline"], output, error,
            new FakeKeys((Pem + "\n.\n").Replace("\n", "\r\n", StringComparison.Ordinal)),
            inputRedirected: false, TestContext.Current.CancellationToken, factory.PipeName);
        Assert.Equal(0, stored);
        Assert.Equal(Pem, await SecretStoreTests.GetAsync(factory, "bank.key"));
        Assert.DoesNotContain("MIIEvQ", output.ToString() + error, StringComparison.Ordinal);
    }

    private static string? Read(FakeKeys keys, bool multiline, out string? error)
    {
        var bytes = HiddenInput.Read(keys, multiline, out error);
        return bytes is null ? null : System.Text.Encoding.UTF8.GetString(bytes);
    }

    /// <summary>
    /// Console input as bursts of characters: the next burst becomes available after a pause,
    /// like a paste the console delivers in parts.
    /// </summary>
    private sealed class FakeKeys(params string[] bursts) : IConsoleKeys
    {
        private readonly Queue<string> _bursts = new(bursts.Skip(1));
        private readonly Queue<char> _available = new(bursts.Length > 0 ? bursts[0] : string.Empty);

        public bool IsEmpty => _available.Count == 0 && _bursts.Count == 0;

        public bool KeyAvailable => _available.Count > 0;

        public ConsoleKeyInfo ReadKey()
        {
            while (_available.Count == 0)
            {
                Pause();
                if (_available.Count == 0 && _bursts.Count == 0)
                {
                    throw new InvalidOperationException("Read past the end of the test input.");
                }
            }

            var c = _available.Dequeue();
            var key = c switch
            {
                '\r' => ConsoleKey.Enter,
                '\b' => ConsoleKey.Backspace,
                '\n' => ConsoleKey.J, // Ctrl+J, as the Windows console reports a bare LF
                _ => ConsoleKey.A,
            };
            return new ConsoleKeyInfo(c, key, shift: false, alt: false, control: c == '\n');
        }

        public void Pause()
        {
            if (_bursts.Count > 0)
            {
                foreach (var c in _bursts.Dequeue())
                {
                    _available.Enqueue(c);
                }
            }
        }
    }
}
