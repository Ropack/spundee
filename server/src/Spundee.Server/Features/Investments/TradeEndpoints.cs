using System.Globalization;
using Microsoft.EntityFrameworkCore;
using Spundee.Server.Auth;
using Spundee.Server.Data;
using Spundee.Server.Investments;

namespace Spundee.Server.Features.Investments;

/// <summary>One fill of an order. Numbers are exact decimal text, never JSON numbers.</summary>
/// <param name="FilledAtUtc">UTC time (<c>2030-01-31T14:05:00.000Z</c>).</param>
/// <param name="Side"><c>BUY</c> or <c>SELL</c>; quantities and values have no sign.</param>
/// <param name="FillType"><c>TRADE</c> for an ordinary trade, otherwise for example <c>STOCK_SPLIT</c>.</param>
/// <param name="Price">Per share, in <paramref name="InstrumentCurrency"/>.</param>
/// <param name="NetValue">What the fill moved, in <paramref name="AccountCurrency"/>.</param>
/// <param name="RealisedPnl">The broker's own figure, in <paramref name="AccountCurrency"/>.</param>
public sealed record TradeItem(
    string Id,
    string FilledAtUtc,
    string Side,
    string FillType,
    string? Ticker,
    string Isin,
    string? Name,
    string Quantity,
    string? Price,
    string? InstrumentCurrency,
    string? NetValue,
    string? RealisedPnl,
    string? AccountCurrency);

/// <summary>Sums over the ordinary trades of one account currency and side.</summary>
/// <param name="Currency">The account currency, or null when the source did not give one.</param>
/// <param name="Side"><c>BUY</c> or <c>SELL</c>.</param>
/// <param name="Count">Number of trades in the group.</param>
/// <param name="NetValue">Sum of the known net values, null when none is known.</param>
/// <param name="RealisedPnl">Sum of the known realised results, null when none is known.</param>
/// <param name="WithoutNetValue">Trades of the group that have no net value, so the sum misses them.</param>
public sealed record TradeTotal(
    string? Currency,
    string Side,
    int Count,
    string? NetValue,
    string? RealisedPnl,
    int WithoutNetValue);

/// <summary>A page of the filtered trades, newest first, with figures over the whole filtered set.</summary>
/// <param name="Items">The trades of this page.</param>
/// <param name="Page">Number of this page, from 1.</param>
/// <param name="PageSize">Largest number of trades on a page.</param>
/// <param name="TotalCount">Trades that match the filters.</param>
/// <param name="Totals">Sums per account currency and side over all matching ordinary trades.</param>
/// <param name="OtherFillCount">Matching fills that are not ordinary trades (splits); no total counts them.</param>
/// <param name="Years">All years (Europe/Prague) that have trades, newest first, whatever the filters.</param>
public sealed record TradePage(
    IReadOnlyList<TradeItem> Items,
    int Page,
    int PageSize,
    int TotalCount,
    IReadOnlyList<TradeTotal> Totals,
    int OtherFillCount,
    IReadOnlyList<int> Years);

/// <summary><c>GET /api/invest/trades</c>: the owner's imported trades (ADR-0027), read-only.</summary>
internal static class TradeEndpoints
{
    public const string TradesPath = "/api/invest/trades";
    public const int DefaultPageSize = 50;
    public const int MaxPageSize = 200;
    public const int MaxSearchLength = 100;

    private const string OrdinaryFill = "TRADE";

    public static IEndpointRouteBuilder MapTradeEndpoints(this IEndpointRouteBuilder endpoints)
    {
        endpoints.MapGet(TradesPath, GetTradesAsync)
            .RequireAuthorization(OAuthServerInfo.OwnerPolicy)
            .WithTags("Investments")
            .WithName("GetTrades")
            .WithSummary("The owner's trades, filtered and paged, with totals. Only the owner may call it.")
            .Produces<TradePage>()
            .Produces(StatusCodes.Status400BadRequest)
            .Produces(StatusCodes.Status401Unauthorized)
            .Produces(StatusCodes.Status403Forbidden);
        return endpoints;
    }

    /// <summary>
    /// The first moment of a year in Europe/Prague, as the stored UTC text. Prague is on CET (UTC+1)
    /// at every New Year, so this needs no time zone database: with InvariantGlobalization Windows
    /// does not know the IANA name, and a slim Linux image may have no zone data.
    /// </summary>
    internal static string PragueYearStart(int year) =>
        string.Create(CultureInfo.InvariantCulture, $"{year - 1:D4}-12-31T23:00:00.000Z");

    // The same rule the other way round: an hour later, UTC is in the Prague year.
    private static int PragueYear(string filledAtUtc) =>
        DateTimeOffset.Parse(filledAtUtc, CultureInfo.InvariantCulture).ToUniversalTime().AddHours(1).Year;

    private static async Task<IResult> GetTradesAsync(
        SpundeeDbContext db,
        CancellationToken ct,
        int? year = null,
        string? search = null,
        string? side = null,
        int page = 1,
        int pageSize = DefaultPageSize)
    {
        if (year is < 2000 or > 9998
            || side is not (null or "BUY" or "SELL")
            || search?.Length > MaxSearchLength
            || pageSize is < 1 or > MaxPageSize
            || page < 1
            || page > int.MaxValue / pageSize)
        {
            return Results.BadRequest();
        }

        var trades = db.Set<Trade>().AsNoTracking();
        var query = trades;
        if (year is { } y)
        {
            // Fixed-width UTC text: text order is time order.
            var from = PragueYearStart(y);
            var to = PragueYearStart(y + 1);
            query = query.Where(t => string.Compare(t.FilledAtUtc, from) >= 0 && string.Compare(t.FilledAtUtc, to) < 0);
        }

        if (side is not null)
        {
            query = query.Where(t => t.Side == side);
        }

        // One person's trades fit in memory, where the sums stay exact decimals (SQLite would add
        // the text as floating point) and the search ignores case beyond ASCII.
        IEnumerable<Trade> found = await query
            .OrderByDescending(t => t.FilledAtUtc)
            .ThenByDescending(t => t.Id)
            .ToListAsync(ct);
        if (search?.Trim() is { Length: > 0 } text)
        {
            found = found.Where(t => Contains(t.Isin, text) || Contains(t.Ticker, text) || Contains(t.Name, text));
        }

        var matching = found.ToList();
        var ordinary = matching.Where(t => t.FillType == OrdinaryFill).ToList();
        var totals = ordinary
            .GroupBy(t => (t.AccountCurrency, t.Side))
            .OrderBy(g => g.Key.AccountCurrency, StringComparer.Ordinal)
            .ThenBy(g => g.Key.Side, StringComparer.Ordinal)
            .Select(g => new TradeTotal(
                g.Key.AccountCurrency,
                g.Key.Side,
                g.Count(),
                Sum(g.Select(t => t.NetValue)),
                Sum(g.Select(t => t.RealisedPnl)),
                g.Count(t => t.NetValue is null)))
            .ToList();
        var times = await trades.Select(t => t.FilledAtUtc).ToListAsync(ct);

        return Results.Ok(new TradePage(
            [.. matching.Skip((page - 1) * pageSize).Take(pageSize).Select(Item)],
            page,
            pageSize,
            matching.Count,
            totals,
            matching.Count - ordinary.Count,
            [.. times.Select(PragueYear).Distinct().OrderDescending()]));
    }

    private static bool Contains(string? value, string text) =>
        value?.Contains(text, StringComparison.OrdinalIgnoreCase) == true;

    private static string? Sum(IEnumerable<string?> values)
    {
        decimal? sum = null;
        foreach (var value in values)
        {
            if (value is not null)
            {
                sum = (sum ?? 0m) + decimal.Parse(value, NumberStyles.Float, CultureInfo.InvariantCulture);
            }
        }

        // No trailing zeros, as the stored values.
        return sum?.ToString("0.############################", CultureInfo.InvariantCulture);
    }

    private static TradeItem Item(Trade t) => new(
        t.Id,
        t.FilledAtUtc,
        t.Side,
        t.FillType,
        t.Ticker,
        t.Isin,
        t.Name,
        t.Quantity,
        t.Price,
        t.InstrumentCurrency,
        t.NetValue,
        t.RealisedPnl,
        t.AccountCurrency);
}
