using System.Net;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using OpenIddict.Abstractions;
using OpenIddict.EntityFrameworkCore.Models;
using Quartz;
using Spundee.Server.Auth;
using Spundee.Server.Data;
using static OpenIddict.Abstractions.OpenIddictConstants;
using static Spundee.Server.Tests.AuthTestServer;

namespace Spundee.Server.Tests;

public sealed class TokenPruningTests
{
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    // With the default 30-day refresh tokens, rows created more than 44 days ago may go.
    [Fact]
    public async Task Removes_old_unusable_rows_and_keeps_the_rest()
    {
        await using var factory = new SpundeeServerFactory();
        using var client = factory.CreateClient();
        var kept = new List<string>();
        var removed = new List<string>();
        var keptAuthorizations = new List<string>();
        var removedAuthorizations = new List<string>();

        await using (var scope = factory.Services.CreateAsyncScope())
        {
            var now = DateTimeOffset.UtcNow;
            var authorizations = scope.ServiceProvider.GetRequiredService<IOpenIddictAuthorizationManager>();
            var tokens = scope.ServiceProvider.GetRequiredService<IOpenIddictTokenManager>();

            async Task<string> AuthorizationAsync(int ageDays, string status, string type, List<string> expected)
            {
                var row = await authorizations.CreateAsync(
                    new OpenIddictAuthorizationDescriptor
                    {
                        CreationDate = now.AddDays(-ageDays),
                        Status = status,
                        Subject = "test-subject",
                        Type = type,
                    },
                    Ct);
                var id = await authorizations.GetIdAsync(row, Ct);
                expected.Add(id!);
                return id!;
            }

            async Task TokenAsync(
                int ageDays, int expiresInDays, string status, string authorization, List<string> expected)
            {
                var row = await tokens.CreateAsync(
                    new OpenIddictTokenDescriptor
                    {
                        AuthorizationId = authorization,
                        CreationDate = now.AddDays(-ageDays),
                        ExpirationDate = now.AddDays(expiresInDays),
                        Status = status,
                        Subject = "test-subject",
                        Type = TokenTypeHints.RefreshToken,
                    },
                    Ct);
                expected.Add((await tokens.GetIdAsync(row, Ct))!);
            }

            var live = await AuthorizationAsync(90, Statuses.Valid, AuthorizationTypes.AdHoc, keptAuthorizations);
            await TokenAsync(50, -20, Statuses.Valid, live, removed);
            await TokenAsync(50, -20, Statuses.Redeemed, live, removed);
            await TokenAsync(50, -20, Statuses.Revoked, live, removed);
            // Younger than the threshold: redeemed or revoked rows stay for reuse detection and diagnosis.
            await TokenAsync(40, -10, Statuses.Redeemed, live, kept);
            await TokenAsync(20, 10, Statuses.Revoked, live, kept);
            await TokenAsync(1, 29, Statuses.Valid, live, kept);
            // Older than the threshold but still valid (a longer lifetime was configured).
            await TokenAsync(50, 10, Statuses.Valid, live, kept);

            var spent = await AuthorizationAsync(50, Statuses.Valid, AuthorizationTypes.AdHoc, removedAuthorizations);
            await TokenAsync(50, -20, Statuses.Redeemed, spent, removed);
            await AuthorizationAsync(50, Statuses.Revoked, AuthorizationTypes.Permanent, removedAuthorizations);
            await AuthorizationAsync(20, Statuses.Revoked, AuthorizationTypes.Permanent, keptAuthorizations);
            await AuthorizationAsync(50, Statuses.Valid, AuthorizationTypes.Permanent, keptAuthorizations);
        }

        await RunAsync(factory.Services);

        var (tokenIds, authorizationIds) = await RowsAsync(factory.Services);
        Assert.Equal(kept.Order(StringComparer.Ordinal), tokenIds);
        Assert.DoesNotContain(tokenIds, removed.Contains);
        Assert.Equal(keptAuthorizations.Order(StringComparer.Ordinal), authorizationIds);
        Assert.DoesNotContain(authorizationIds, removedAuthorizations.Contains);
    }

    [Fact]
    public async Task Refresh_token_reuse_is_still_detected_up_to_the_end_of_its_lifetime()
    {
        await using var server = new AuthTestServer();
        using var browser = server.CreateBrowser();
        var tokens = await SignInAsync(browser, "spundee-app", AppRedirectUri, "offline_access api");
        var first = tokens.GetProperty("refresh_token").GetString()!;
        var (status, refreshed) = await RefreshAsync(browser, "spundee-app", first);
        Assert.Equal(HttpStatusCode.OK, status);
        var second = refreshed.GetProperty("refresh_token").GetString()!;
        var (before, _) = await RowsAsync(server.Factory.Services);

        // A day before the first refresh token expires.
        server.Clock.Offset = TimeSpan.FromDays(29);
        await RunAsync(server.Factory.Services, server.Clock);

        Assert.Equal(before, (await RowsAsync(server.Factory.Services)).Tokens);
        var (reuse, _) = await RefreshAsync(browser, "spundee-app", first);
        Assert.Equal(HttpStatusCode.BadRequest, reuse);
        var (afterReuse, _) = await RefreshAsync(browser, "spundee-app", second);
        Assert.Equal(HttpStatusCode.BadRequest, afterReuse);

        // The revoked chain is gone once it is old enough, its authorization too.
        server.Clock.Offset = TimeSpan.FromDays(45);
        await RunAsync(server.Factory.Services, server.Clock);

        var (tokenIds, authorizationIds) = await RowsAsync(server.Factory.Services);
        Assert.Empty(tokenIds);
        Assert.Empty(authorizationIds);
    }

    [Fact]
    public async Task Is_scheduled_daily_with_a_catch_up_and_survives_a_restart()
    {
        var data = SpundeeServerFactory.NewDataDirectory();
        await using (var first = new SpundeeServerFactory(dataDirectory: data, keepData: true))
        {
            using var client = first.CreateClient();
            await AssertScheduledAsync(first.Services);
        }

        await using var restarted = new SpundeeServerFactory(dataDirectory: data);
        using var again = restarted.CreateClient();
        await AssertScheduledAsync(restarted.Services);
    }

    private static async Task AssertScheduledAsync(IServiceProvider services)
    {
        var scheduler = await services.GetRequiredService<ISchedulerFactory>().GetScheduler(Ct);
        var triggers = await scheduler.GetTriggersOfJob(TokenPruningJob.Key, Ct);
        Assert.Equal(
            ["token-pruning-catch-up", "token-pruning-daily"],
            triggers.Select(t => t.Key.Name).Order(StringComparer.Ordinal));
    }

    private static async Task RunAsync(IServiceProvider services, TimeProvider? time = null)
    {
        await using var scope = services.CreateAsyncScope();
        object[] arguments = time is null ? [] : [time];
        await ActivatorUtilities.CreateInstance<TokenPruningJob>(scope.ServiceProvider, arguments).Execute(null!, Ct);
    }

    private static async Task<(List<string> Tokens, List<string> Authorizations)> RowsAsync(IServiceProvider services)
    {
        await using var scope = services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<SpundeeDbContext>();
        var tokens = await db.Set<OpenIddictEntityFrameworkCoreToken>().Select(t => t.Id!).ToListAsync(Ct);
        var authorizations = await db.Set<OpenIddictEntityFrameworkCoreAuthorization>().Select(a => a.Id!).ToListAsync(Ct);
        return ([.. tokens.Order(StringComparer.Ordinal)], [.. authorizations.Order(StringComparer.Ordinal)]);
    }
}
