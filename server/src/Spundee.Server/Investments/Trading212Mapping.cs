using System.Diagnostics;
using System.Globalization;
using System.Text.Json;
using static Spundee.Server.Investments.Trading212Values;

namespace Spundee.Server.Investments;

/// <summary>A history item as a normalised row.</summary>
/// <param name="Row">The row, with its API key and match key set.</param>
/// <param name="ExpectedCsvId">The <c>ID</c> cell a CSV row of the same event has, if known.</param>
/// <param name="Charges">Itemised fees and taxes (trades only).</param>
internal sealed record MappedItem(ImportedRow Row, string? ExpectedCsvId, IReadOnlyList<TradeCharge> Charges);

/// <summary>
/// Maps Trading 212 API history items to rows, with the rules of <c>api_mapping.dart</c> (ADR-0020).
/// A field the mapping needs but cannot find fails with <c>unexpected_item</c>, so a changed API is
/// noticed instead of silently storing empty rows.
/// </summary>
internal static class Trading212Mapping
{
    /// <summary>
    /// The key of the raw item: order and fill id for orders (an order without a fill is kept too),
    /// <c>reference</c> otherwise.
    /// </summary>
    public static string RawKey(HistoryKind kind, JsonElement item)
    {
        var key = kind == HistoryKind.Trade
            ? OptionalId(OptionalObject(item, "order"), "id") is { } orderId
                ? $"{orderId}/{OptionalId(OptionalObject(item, "fill"), "id") ?? "-"}"
                : null
            : OptionalId(item, "reference");
        return key ?? throw new Trading212Exception(
            Trading212Exception.UnexpectedItem,
            $"A Trading 212 {kind} item has no id. The API may have changed.");
    }

    /// <summary>The row of an item, or null for an order without a fill (nothing was traded).</summary>
    public static MappedItem? Map(HistoryKind kind, JsonElement item) => kind switch
    {
        HistoryKind.Trade => MapTrade(item),
        HistoryKind.Dividend => MapDividend(item),
        HistoryKind.Transaction => MapTransaction(item),
        _ => throw new UnreachableException(),
    };

    private static MappedItem? MapTrade(JsonElement item)
    {
        var order = OptionalObject(item, "order") ?? throw Bad("order", "an object");
        if (!item.TryGetProperty("fill", out var fillValue) || fillValue.ValueKind == JsonValueKind.Null)
        {
            return null;
        }

        var fill = OptionalObject(item, "fill") ?? throw Bad("fill", "an object");
        var instrument = OptionalObject(order, "instrument");
        var wallet = OptionalObject(fill, "walletImpact");

        var fillId = OptionalId(fill, "id") ?? throw Bad("fill.id", "an id");
        var side = Text(order, "side");
        if (side is not ("BUY" or "SELL"))
        {
            throw Bad("order.side", "BUY or SELL");
        }

        var isin = Text(instrument, "isin");
        var quantity = WithoutSign(Number(fill, "quantity"));
        var filledAt = ParseTime(Text(fill, "filledAt"));
        var orderId = OptionalId(order, "id");

        var charges = new List<TradeCharge>();
        if (wallet is { } impact && impact.TryGetProperty("taxes", out var taxes) && taxes.ValueKind == JsonValueKind.Array)
        {
            foreach (var tax in taxes.EnumerateArray().Where(tax => tax.ValueKind == JsonValueKind.Object))
            {
                charges.Add(new TradeCharge
                {
                    Source = ImportSource.Api,
                    Position = charges.Count,
                    Name = Text(tax, "name"),
                    Amount = Number(tax, "quantity"),
                    Currency = OptionalText(tax, "currency"),
                });
            }
        }

        var row = new Trade
        {
            ApiKey = fillId,
            MatchKey = $"trade|{isin}|{side}|{quantity}|{ToSecond(filledAt)}",
            ApiOrderId = orderId,
            Side = side,
            FillType = OptionalText(fill, "type") ?? "TRADE",
            OrderType = OptionalText(order, "type"),
            Ticker = OptionalText(instrument, "ticker") ?? OptionalText(order, "ticker"),
            Isin = isin,
            Name = OptionalText(instrument, "name"),
            Quantity = quantity,
            Price = OptionalNumber(fill, "price"),
            InstrumentCurrency = OptionalText(instrument, "currency") ?? OptionalText(order, "currency"),
            AccountCurrency = OptionalText(wallet, "currency"),
            FxRate = OptionalNumber(wallet, "fxRate"),
            NetValue = OptionalNumber(wallet, "netValue"),
            RealisedPnl = OptionalNumber(wallet, "realisedProfitLoss"),
            FilledAtUtc = filledAt,
        };
        return new MappedItem(row, orderId is null ? null : $"EOF{orderId}", charges);
    }

    private static MappedItem MapDividend(JsonElement item)
    {
        var instrument = OptionalObject(item, "instrument");
        var reference = Text(item, "reference");
        var isin = Text(instrument, "isin");
        var paidAt = ParseTime(Text(item, "paidOn"));
        var quantity = WithoutSign(Number(item, "quantity"));
        var row = new Dividend
        {
            ApiKey = reference,
            MatchKey = $"dividend|{isin}|{ToDay(paidAt)}|{quantity}",
            Type = OptionalText(item, "type"),
            Ticker = OptionalText(instrument, "ticker") ?? OptionalText(item, "ticker"),
            Isin = isin,
            Name = OptionalText(instrument, "name"),
            Quantity = quantity,
            GrossPerShare = OptionalNumber(item, "grossAmountPerShare"),
            InstrumentCurrency = OptionalText(item, "tickerCurrency") ?? OptionalText(instrument, "currency"),
            Amount = Number(item, "amount"),
            Currency = OptionalText(item, "currency"),
            AmountInEuro = OptionalNumber(item, "amountInEuro"),
            PaidAtUtc = paidAt,
        };
        return new MappedItem(row, ExpectedCsvId: null, []);
    }

    private static MappedItem MapTransaction(JsonElement item)
    {
        var reference = Text(item, "reference");
        var type = Text(item, "type");
        var amount = Number(item, "amount");
        var time = ParseTime(Text(item, "dateTime"));
        var row = new CashTransaction
        {
            ApiKey = reference,
            MatchKey = $"transaction|{type}|{WithoutSign(amount)}|{ToSecond(time)}",
            Type = type,
            Amount = amount,
            Currency = OptionalText(item, "currency"),
            OccurredAtUtc = time,
        };
        return new MappedItem(row, ExpectedCsvId: reference, []);
    }

    private static Trading212Exception Bad(string field, string expected) => new(
        Trading212Exception.UnexpectedItem,
        $"A Trading 212 history item has no valid \"{field}\" ({expected} expected). The API may have changed.");

    private static JsonElement? Property(JsonElement? parent, string name, JsonValueKind kind) =>
        parent is { ValueKind: JsonValueKind.Object } element
        && element.TryGetProperty(name, out var value)
        && value.ValueKind == kind
            ? value
            : null;

    private static JsonElement? OptionalObject(JsonElement? parent, string name) =>
        Property(parent, name, JsonValueKind.Object);

    private static string Text(JsonElement? parent, string name) =>
        OptionalText(parent, name) ?? throw Bad(name, "text");

    private static string? OptionalText(JsonElement? parent, string name) =>
        Property(parent, name, JsonValueKind.String)?.GetString() is { Length: > 0 } text ? text : null;

    private static string Number(JsonElement? parent, string name) =>
        OptionalNumber(parent, name) ?? throw Bad(name, "a number");

    private static string? OptionalNumber(JsonElement? parent, string name) =>
        Property(parent, name, JsonValueKind.Number) is { } number ? DecimalText(number) : null;

    // Ids are integers in the API docs; text ids are accepted as they are.
    private static string? OptionalId(JsonElement? parent, string name) =>
        Property(parent, name, JsonValueKind.Number) is { } number && number.TryGetInt64(out var id)
            ? id.ToString(CultureInfo.InvariantCulture)
            : OptionalText(parent, name);
}
