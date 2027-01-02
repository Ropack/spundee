using System.Globalization;
using Spundee.Server.Data;
using Spundee.Server.Investments;

namespace Spundee.Server.DevHost;

/// <summary>Invented trades of invented instruments, so the Trades screen has something to show.</summary>
internal static class MadeUpTrades
{
    private static readonly (string Ticker, string Isin, string Name, string Currency, decimal Price)[] Instruments =
    [
        ("FAKE1_US_EQ", "XS0000000001", "Made-up Widgets Inc", "USD", 104.5m),
        ("FAKE2_EQ", "XS0000000002", "Příklad a.s.", "CZK", 1250m),
        ("FAKE3l_EQ", "XS0000000003", "Invented World Index ETF with a rather long name (Acc)", "EUR", 87.34m),
    ];

    public static async Task AddAsync(IServiceProvider services)
    {
        await using var scope = services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<SpundeeDbContext>();
        var first = new DateTimeOffset(2028, 1, 3, 9, 30, 0, TimeSpan.Zero);
        for (var i = 0; i < 66; i++)
        {
            var instrument = Instruments[i % Instruments.Length];
            var sell = i % 5 == 4;
            var quantity = 1 + (i % 7 * 0.25m);
            var price = instrument.Price + (i % 11);
            db.Add(Trade(i, instrument, first.AddDays(i * 17).AddHours(i % 6), sell ? "SELL" : "BUY", "TRADE", quantity, price, sell ? 120.4m - (i % 9 * 31.7m) : null));
        }

        // A split of 1 share into 10: the old shares go out, the new ones come in.
        var split = new DateTimeOffset(2030, 6, 3, 7, 0, 0, TimeSpan.Zero);
        db.Add(Trade(1000, Instruments[0], split, "SELL", "STOCK_SPLIT", 5m, 110m, null));
        db.Add(Trade(1001, Instruments[0], split, "BUY", "STOCK_SPLIT", 50m, 11m, null));
        await db.SaveChangesAsync();
    }

    private static Trade Trade(
        int number,
        (string Ticker, string Isin, string Name, string Currency, decimal Price) instrument,
        DateTimeOffset time,
        string side,
        string fillType,
        decimal quantity,
        decimal price,
        decimal? realised)
    {
        var rate = instrument.Currency switch { "USD" => 22.9m, "EUR" => 24.6m, _ => 1m };
        return new Trade
        {
            Id = $"api:made-up-{number}",
            ApiKey = $"made-up-{number}",
            MatchKey = $"made-up-{number}",
            Side = side,
            FillType = fillType,
            Ticker = instrument.Ticker,
            Isin = instrument.Isin,
            Name = instrument.Name,
            Quantity = Text(quantity),
            Price = Text(price),
            InstrumentCurrency = instrument.Currency,
            AccountCurrency = "CZK",
            NetValue = Text(Math.Round(quantity * price * rate, 2)),
            RealisedPnl = realised is { } value ? Text(value) : null,
            FilledAtUtc = time.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", CultureInfo.InvariantCulture),
        };
    }

    private static string Text(decimal value) => value.ToString("0.##########", CultureInfo.InvariantCulture);
}
