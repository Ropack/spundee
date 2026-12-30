namespace Spundee.Server.Investments;

/// <summary>The kinds of Trading 212 history, one table of normalised rows each.</summary>
public enum HistoryKind
{
    Trade,
    Dividend,
    Transaction,
}

/// <summary>Where an imported row or charge comes from. CSV rows exist only in data migrated from the CLI store.</summary>
public enum ImportSource
{
    Api,
    Csv,
}

/// <summary>
/// A normalised history row (ADR-0027). The same columns and values as the CLI store of ADR-0020:
/// numbers are exact decimal text, times fixed-width UTC text (<see cref="Trading212Values"/>).
/// </summary>
/// <remarks>
/// The properties of this base class are bookkeeping; <see cref="Trading212Importer"/> treats
/// every property declared in a derived class as data that an API item may update.
/// </remarks>
public abstract class ImportedRow
{
    /// <summary><c>api:&lt;api key&gt;</c> or <c>csv:&lt;csv key&gt;</c>, from the source that created the row.</summary>
    public string Id { get; set; } = string.Empty;

    /// <summary>Describes the event, so rows of the two sources can be joined without a common id.</summary>
    public required string MatchKey { get; set; }

    /// <summary>The API's stable id: the fill id of a trade, <c>reference</c> otherwise.</summary>
    public string? ApiKey { get; set; }

    public string? CsvKey { get; set; }

    /// <summary>The <c>ID</c> cell of the CSV row.</summary>
    public string? CsvId { get; set; }

    public string CreatedAtUtc { get; set; } = string.Empty;

    public string UpdatedAtUtc { get; set; } = string.Empty;
}

/// <summary>One fill of an order. Corporate actions such as splits are fills with their own <see cref="FillType"/>.</summary>
public sealed class Trade : ImportedRow
{
    public string? ApiOrderId { get; set; }

    /// <summary><c>BUY</c> or <c>SELL</c>.</summary>
    public required string Side { get; set; }

    public required string FillType { get; set; }

    public string? OrderType { get; set; }

    public string? Ticker { get; set; }

    public required string Isin { get; set; }

    public string? Name { get; set; }

    /// <summary>Without a sign; <see cref="Side"/> gives the direction.</summary>
    public required string Quantity { get; set; }

    public string? Price { get; set; }

    public string? InstrumentCurrency { get; set; }

    public string? AccountCurrency { get; set; }

    public string? FxRate { get; set; }

    public string? NetValue { get; set; }

    public string? RealisedPnl { get; set; }

    public required string FilledAtUtc { get; set; }
}

/// <summary>A fee or tax of a trade, with the API's name (<c>CURRENCY_CONVERSION_FEE</c>, ...).</summary>
public sealed class TradeCharge
{
    public string TradeId { get; set; } = string.Empty;

    public ImportSource Source { get; set; }

    public int Position { get; set; }

    public required string Name { get; set; }

    public required string Amount { get; set; }

    public string? Currency { get; set; }
}

public sealed class Dividend : ImportedRow
{
    public string? Type { get; set; }

    public string? Ticker { get; set; }

    public required string Isin { get; set; }

    public string? Name { get; set; }

    public required string Quantity { get; set; }

    public string? GrossPerShare { get; set; }

    public string? InstrumentCurrency { get; set; }

    public required string Amount { get; set; }

    public string? Currency { get; set; }

    public string? AmountInEuro { get; set; }

    public string? WithholdingTax { get; set; }

    public string? WithholdingTaxCurrency { get; set; }

    public required string PaidAtUtc { get; set; }
}

public sealed class CashTransaction : ImportedRow
{
    public required string Type { get; set; }

    public required string Amount { get; set; }

    public string? Currency { get; set; }

    public required string OccurredAtUtc { get; set; }
}

/// <summary>A source item as JSON, kept even when it cannot be mapped to a row.</summary>
public sealed class RawItem
{
    public ImportSource Source { get; set; }

    public HistoryKind Kind { get; set; }

    public required string Key { get; set; }

    public required string Json { get; set; }

    public required string FirstSeenAtUtc { get; set; }

    public required string LastSeenAtUtc { get; set; }
}

/// <summary>Sync progress of one kind.</summary>
public sealed class SyncState
{
    public HistoryKind Kind { get; set; }

    public string? LastSyncAtUtc { get; set; }

    public string? LastFullSyncAtUtc { get; set; }

    /// <summary>Set while a sync runs, and left set when it did not finish: the next one then reads every page.</summary>
    public string? SyncStartedAtUtc { get; set; }
}

/// <summary>
/// A stock split supplied by the owner, because the Trading 212 API does not return every split.
/// Kept apart from the imported rows: a sync never reads or changes it. Nothing writes this table
/// yet; it is ready for the task that moves the gains report to the server.
/// </summary>
public sealed class ManualSplit
{
    public Guid Id { get; set; }

    public required string Isin { get; set; }

    /// <summary>First trade day (Europe/Prague, <c>YYYY-MM-DD</c>) on the new share count.</summary>
    public required string Day { get; set; }

    /// <summary>Decimal text: this many new shares ...</summary>
    public required string NewShares { get; set; }

    /// <summary>... for this many old ones (10 and 1 for a 10:1 split).</summary>
    public required string OldShares { get; set; }

    public required string CreatedAtUtc { get; set; }
}
