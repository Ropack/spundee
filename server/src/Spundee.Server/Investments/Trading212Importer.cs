using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using Spundee.Server.Data;

namespace Spundee.Server.Investments;

/// <summary>Counts of one sync of one kind. Counts and field names only, so it can be logged.</summary>
internal sealed class SyncCounts
{
    /// <summary>Whether the sync was to read every page.</summary>
    public bool Full { get; set; }

    public int Pages { get; set; }

    public int Items { get; set; }

    public int Added { get; set; }

    /// <summary>Items joined with a row that came from a CSV export.</summary>
    public int Matched { get; set; }

    public int Updated { get; set; }

    public int Unchanged { get; set; }

    /// <summary>Orders without a fill: kept raw, no trade row.</summary>
    public int NotFilled { get; set; }

    /// <summary>Items that could not be mapped (kept raw); <see cref="Problems"/> says why.</summary>
    public int Unmapped { get; set; }

    public SortedSet<string> Problems { get; } = new(StringComparer.Ordinal);
}

/// <summary>Stores the Trading 212 history, with the sync and dedup rules of ADR-0020.</summary>
/// <remarks>Use a new instance and database context for each kind; a failed sync leaves the context dirty.</remarks>
internal sealed class Trading212Importer(SpundeeDbContext db, TimeProvider time)
{
    private static readonly HashSet<string> Bookkeeping =
        [.. typeof(ImportedRow).GetProperties().Select(property => property.Name)];

    /// <summary>
    /// Pulls the history of one kind. The first sync reads all pages; later ones stop after the
    /// first page whose items are all stored already, since the API returns the newest items first.
    /// </summary>
    /// <remarks>
    /// Each page is one transaction, so an interrupted sync keeps what it read. A sync marks its
    /// start before the first page and clears the mark when it finishes; when the next one finds the
    /// mark still set, it reads all pages. An early stop would then miss the pages never read.
    /// </remarks>
    public async Task<SyncCounts> SyncAsync(Trading212Client client, HistoryKind kind, CancellationToken cancellationToken)
    {
        var state = await db.Set<SyncState>().FindAsync([kind], cancellationToken);
        var counts = new SyncCounts { Full = state?.LastFullSyncAtUtc is null || state.SyncStartedAtUtc is not null };
        if (state is null)
        {
            state = new SyncState { Kind = kind };
            db.Add(state);
        }

        state.SyncStartedAtUtc = Now();
        await db.SaveChangesAsync(cancellationToken);

        await foreach (var page in client.ReadPagesAsync(kind, cancellationToken))
        {
            var allKnown = await StorePageAsync(kind, page, counts, cancellationToken);
            if (allKnown && !counts.Full)
            {
                break;
            }
        }

        // Read again: storing a page clears the change tracker.
        state = (await db.Set<SyncState>().FindAsync([kind], cancellationToken))!;
        state.LastSyncAtUtc = Now();
        state.LastFullSyncAtUtc = counts.Full ? state.LastSyncAtUtc : state.LastFullSyncAtUtc;
        state.SyncStartedAtUtc = null;
        await db.SaveChangesAsync(cancellationToken);
        return counts;
    }

    /// <summary>Stores a page and returns whether every item of it was stored before.</summary>
    private async Task<bool> StorePageAsync(
        HistoryKind kind, HistoryPage page, SyncCounts counts, CancellationToken cancellationToken)
    {
        await using var transaction = await db.Database.BeginTransactionAsync(cancellationToken);
        var allKnown = page.Items.Count > 0;
        foreach (var item in page.Items)
        {
            allKnown &= await PutRawAsync(kind, item, cancellationToken);
            await PutItemAsync(kind, item, counts, cancellationToken);

            // Per item, so that the lookups of the next one see it.
            await db.SaveChangesAsync(cancellationToken);
        }

        await transaction.CommitAsync(cancellationToken);
        db.ChangeTracker.Clear();
        counts.Pages++;
        counts.Items += page.Items.Count;
        return allKnown;
    }

    /// <summary>Keeps the raw item and returns whether it was stored before.</summary>
    private async Task<bool> PutRawAsync(HistoryKind kind, JsonElement item, CancellationToken cancellationToken)
    {
        var key = Trading212Mapping.RawKey(kind, item);
        var now = Now();
        var stored = await db.Set<RawItem>().FindAsync([ImportSource.Api, kind, key], cancellationToken);
        if (stored is null)
        {
            db.Add(new RawItem
            {
                Source = ImportSource.Api,
                Kind = kind,
                Key = key,
                Json = item.GetRawText(),
                FirstSeenAtUtc = now,
                LastSeenAtUtc = now,
            });
            return false;
        }

        stored.Json = item.GetRawText();
        stored.LastSeenAtUtc = now;
        return true;
    }

    private async Task PutItemAsync(HistoryKind kind, JsonElement item, SyncCounts counts, CancellationToken cancellationToken)
    {
        MappedItem? mapped;
        try
        {
            mapped = Trading212Mapping.Map(kind, item);
        }
        catch (Trading212Exception exception)
        {
            counts.Unmapped++;
            counts.Problems.Add(exception.Message);
            return;
        }

        switch (mapped?.Row)
        {
            case null:
                counts.NotFilled++;
                break;
            case Trade trade:
                await PutRowAsync(trade, mapped, counts, cancellationToken);
                break;
            case Dividend dividend:
                await PutRowAsync(dividend, mapped, counts, cancellationToken);
                break;
            case CashTransaction transaction:
                await PutRowAsync(transaction, mapped, counts, cancellationToken);
                break;
        }
    }

    /// <summary>Updates the row with the same API id, or completes the CSV row of the same event, or adds a row.</summary>
    private async Task PutRowAsync<T>(T row, MappedItem mapped, SyncCounts counts, CancellationToken cancellationToken)
        where T : ImportedRow
    {
        var stored = await db.Set<T>().SingleOrDefaultAsync(r => r.ApiKey == row.ApiKey, cancellationToken);
        if (stored is not null)
        {
            var changed = CopyData(row, stored);
            changed |= await ReplaceChargesAsync(stored.Id, mapped, cancellationToken);
            if (changed)
            {
                stored.UpdatedAtUtc = Now();
                counts.Updated++;
            }
            else
            {
                counts.Unchanged++;
            }

            return;
        }

        if (await FindCsvTwinAsync(row, mapped.ExpectedCsvId, cancellationToken) is { } twin)
        {
            twin.ApiKey = row.ApiKey;
            twin.MatchKey = row.MatchKey;
            twin.UpdatedAtUtc = Now();
            CopyData(row, twin);
            await ReplaceChargesAsync(twin.Id, mapped, cancellationToken);
            counts.Matched++;
            return;
        }

        row.Id = $"api:{row.ApiKey}";
        row.CreatedAtUtc = row.UpdatedAtUtc = Now();
        db.Add(row);
        await ReplaceChargesAsync(row.Id, mapped, cancellationToken);
        counts.Added++;
    }

    /// <summary>The CSV-only row of the same event: by the CSV id when exactly one has it, else by the match key.</summary>
    private async Task<T?> FindCsvTwinAsync<T>(T row, string? csvId, CancellationToken cancellationToken)
        where T : ImportedRow
    {
        var csvOnly = db.Set<T>().Where(r => r.ApiKey == null);
        if (csvId is not null)
        {
            var byId = await csvOnly.Where(r => r.CsvId == csvId).Take(2).ToListAsync(cancellationToken);
            if (byId.Count == 1)
            {
                return byId[0];
            }
        }

        return await csvOnly
            .Where(r => r.MatchKey == row.MatchKey)
            .OrderBy(r => r.CreatedAtUtc).ThenBy(r => r.Id)
            .FirstOrDefaultAsync(cancellationToken);
    }

    /// <summary>Copies the data columns and returns whether any of them changed.</summary>
    private bool CopyData<T>(T from, T to)
        where T : ImportedRow
    {
        var changed = false;
        foreach (var property in db.Entry(to).Properties.Where(p => !Bookkeeping.Contains(p.Metadata.Name)))
        {
            var value = property.Metadata.PropertyInfo!.GetValue(from);
            if (!Equals(property.CurrentValue, value))
            {
                property.CurrentValue = value;
                changed = true;
            }
        }

        return changed;
    }

    /// <summary>Makes the API charges of a trade match the item and returns whether any of them changed.</summary>
    private async Task<bool> ReplaceChargesAsync(string tradeId, MappedItem mapped, CancellationToken cancellationToken)
    {
        if (mapped.Row is not Trade)
        {
            return false;
        }

        var stored = await db.Set<TradeCharge>()
            .Where(c => c.TradeId == tradeId && c.Source == ImportSource.Api)
            .OrderBy(c => c.Position)
            .ToListAsync(cancellationToken);
        if (stored.Select(Content).SequenceEqual(mapped.Charges.Select(Content)))
        {
            return false;
        }

        // Deleted first: a new charge may have the key (trade, source, position) of an old one.
        db.RemoveRange(stored);
        await db.SaveChangesAsync(cancellationToken);
        foreach (var charge in mapped.Charges)
        {
            charge.TradeId = tradeId;
            db.Add(charge);
        }

        return true;

        static (string Name, string Amount, string? Currency) Content(TradeCharge c) => (c.Name, c.Amount, c.Currency);
    }

    private string Now() => Trading212Values.UtcText(time.GetUtcNow());
}
