using Spundee.Server.Secrets;

namespace Spundee.Server.Tests;

public sealed class SecretsCommandTests
{
    [Theory]
    [InlineData("secrets")]
    [InlineData("secrets get spendee.refresh-token")]
    [InlineData("secrets set")]
    [InlineData("secrets set a value-as-argument")]
    [InlineData("secrets list")]
    [InlineData("secrets set a --multi")]
    [InlineData("secrets set a --multiline extra")]
    public async Task Anything_but_set_with_one_name_prints_usage(string commandLine)
    {
        using var output = new StringWriter();
        using var error = new StringWriter();

        var exitCode = await SecretsCommand.RunAsync(
            commandLine.Split(' '), output, error, TestContext.Current.CancellationToken);

        Assert.Equal(2, exitCode);
        Assert.Contains("Usage: Spundee.Server secrets set <name> [--multiline]", error.ToString(), StringComparison.Ordinal);
        Assert.Empty(output.ToString());
    }

    [Fact]
    public async Task Invalid_name_is_refused_before_any_prompt()
    {
        using var output = new StringWriter();
        using var error = new StringWriter();

        var exitCode = await SecretsCommand.RunAsync(
            ["secrets", "set", "Bad/Name"], output, error, TestContext.Current.CancellationToken);

        Assert.Equal(2, exitCode);
        Assert.Contains("Invalid secret name", error.ToString(), StringComparison.Ordinal);
        Assert.Empty(output.ToString());
    }

    [Fact]
    public async Task Redirected_input_is_refused()
    {
        if (!Console.IsInputRedirected)
        {
            Assert.Skip("Needs a test host with redirected standard input.");
            return;
        }

        using var output = new StringWriter();
        using var error = new StringWriter();

        var exitCode = await SecretsCommand.RunAsync(
            ["secrets", "set", "a"], output, error, TestContext.Current.CancellationToken);

        Assert.Equal(2, exitCode);
        Assert.Contains("Refusing redirected input", error.ToString(), StringComparison.Ordinal);
        Assert.Empty(output.ToString());
    }

    [Theory]
    [InlineData("secrets", true)]
    [InlineData("SECRETS", true)]
    [InlineData("--urls", false)]
    public void Only_the_secrets_verb_runs_the_command(string first, bool handled) =>
        Assert.Equal(handled, SecretsCommand.Handles([first, "set", "a"]));
}
