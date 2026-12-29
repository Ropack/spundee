using System.Data.Common;
using System.Globalization;
using Microsoft.Data.Sqlite;
using Spundee.Server.Configuration;

namespace Spundee.Server.Investments;

/// <summary>
/// Copies the store of the <c>invest</c> CLI (ADR-0020, <c>trading212.db</c>) into the server
/// database, in one transaction that commits only when both sides are equal (ADR-0027). The CLI
/// store is opened read-only.
/// </summary>
internal static class CliStoreMigration
{
    /// <summary>The schema version (<c>PRAGMA user_version</c>) of the CLI store this code knows.</summary>
    public const int CliSchemaVersion = 2;

    private static readonly string[] RowColumns = ["id", "matchKey", "apiKey", "csvKey", "csvId", "createdAt", "updatedAt"];

    // Parents before children. Not copied: csv_imports, the CLI's log of imported files.
    private static readonly Table[] Tables =
    [
        new("raw_items", ["source", "kind", "key", "json", "firstSeenAt", "lastSeenAt"]),
        new("trades",
            [.. RowColumns, "apiOrderId", "side", "fillType", "orderType", "ticker", "isin", "name", "quantity", "price",
                "instrumentCurrency", "accountCurrency", "fxRate", "netValue", "realisedPnl", "filledAt"],
            new Total("side", "quantity"), new Total("accountCurrency", "netValue"), new Total("accountCurrency", "realisedPnl")),
        new("trade_charges", ["tradeId", "source", "position", "name", "amount", "currency"], new Total("currency", "amount")),
        new("dividends",
            [.. RowColumns, "type", "ticker", "isin", "name", "quantity", "grossPerShare", "instrumentCurrency", "amount",
                "currency", "amountInEuro", "withholdingTax", "withholdingTaxCurrency", "paidAt"],
            new Total("currency", "amount"), new Total("withholdingTaxCurrency", "withholdingTax")),
        new("cash_transactions", [.. RowColumns, "type", "amount", "currency", "time"], new Total("currency", "amount")),
        new("sync_state", ["kind", "lastSyncAt", "lastFullSyncAt", "syncStartedAt"]),
    ];

    /// <summary>
    /// The connection string of the server database for <see cref="RunAsync"/>. SQLite accepts the
    /// read-only option of ATTACH only on a connection that was itself opened with a file URI.
    /// </summary>
    public static string ConnectionString(ServerPaths paths) =>
        new SqliteConnectionStringBuilder(paths.ConnectionString) { DataSource = FileUri(paths.DatabaseFile) }.ToString();

    /// <summary>Copies the store and returns the row count of each server table.</summary>
    /// <param name="connection">An open connection to the migrated server database, from <see cref="ConnectionString"/>.</param>
    /// <param name="cliStore">Path of the CLI store.</param>
    /// <param name="replace">Delete what the server imported so far, instead of refusing to touch it.</param>
    /// <exception cref="InvalidOperationException">Nothing was changed; the message says why.</exception>
    public static async Task<IReadOnlyList<(string Table, long Rows)>> RunAsync(
        SqliteConnection connection, string cliStore, bool replace, CancellationToken cancellationToken)
    {
        if (!File.Exists(cliStore))
        {
            throw new InvalidOperationException($"There is no CLI store at {cliStore}.");
        }

        await AttachReadOnlyAsync(connection, cliStore, cancellationToken);
        try
        {
            await using var transaction = await connection.BeginTransactionAsync(cancellationToken);
            var result = await CopyAsync(connection, transaction, replace, cancellationToken);
            await transaction.CommitAsync(cancellationToken);
            return result;
        }
        finally
        {
            // A pooled connection would keep the CLI store open.
            await ExecuteAsync(connection, null, "DETACH DATABASE cli", CancellationToken.None);
        }
    }

    /// <summary>Attaches the CLI store as <c>cli</c>, so that SQLite itself refuses to write to it.</summary>
    internal static async Task AttachReadOnlyAsync(SqliteConnection connection, string cliStore, CancellationToken cancellationToken)
    {
        await using var attach = connection.CreateCommand();
        attach.CommandText = "ATTACH DATABASE $uri AS cli";
        attach.Parameters.AddWithValue("$uri", FileUri(cliStore) + "?mode=ro");
        await attach.ExecuteNonQueryAsync(cancellationToken);
    }

    private static string FileUri(string path) => new Uri(Path.GetFullPath(path)).AbsoluteUri;

    private static async Task<IReadOnlyList<(string Table, long Rows)>> CopyAsync(
        SqliteConnection connection, DbTransaction transaction, bool replace, CancellationToken cancellationToken)
    {
        var version = await CountAsync(connection, transaction, "PRAGMA cli.user_version", cancellationToken);
        if (version != CliSchemaVersion)
        {
            throw new InvalidOperationException(
                $"The CLI store has schema version {version}, expected {CliSchemaVersion}. " +
                "Run `tool\\invest.cmd status` once to update an older store.");
        }

        foreach (var table in Tables.Reverse())
        {
            if (replace)
            {
                await ExecuteAsync(connection, transaction, $"DELETE FROM main.{table.ServerName}", cancellationToken);
            }
            else if (await CountAsync(connection, transaction, $"SELECT count(*) FROM main.{table.ServerName}", cancellationToken) > 0)
            {
                throw new InvalidOperationException(
                    $"The server already has imported data ({table.ServerName}). Use --replace to delete it first; " +
                    "the next sync fetches again what the CLI store lacks.");
            }
        }

        var result = new List<(string, long)>();
        foreach (var table in Tables)
        {
            await ExecuteAsync(
                connection,
                transaction,
                $"INSERT INTO main.{table.ServerName} ({table.ServerColumns}) SELECT {table.CliColumns} FROM cli.{table.Name}",
                cancellationToken);
            result.Add((table.ServerName, await VerifyAsync(connection, transaction, table, cancellationToken)));
        }

        return result;
    }

    /// <summary>Compares counts, all cells and the totals of the amounts; returns the row count.</summary>
    private static async Task<long> VerifyAsync(
        SqliteConnection connection, DbTransaction transaction, Table table, CancellationToken cancellationToken)
    {
        var server = $"SELECT {table.ServerColumns} FROM main.{table.ServerName}";
        var cli = $"SELECT {table.CliColumns} FROM cli.{table.Name}";
        var rows = await CountAsync(connection, transaction, $"SELECT count(*) FROM ({server})", cancellationToken);
        var equal = rows == await CountAsync(connection, transaction, $"SELECT count(*) FROM ({cli})", cancellationToken)
            && await CountAsync(connection, transaction, $"SELECT count(*) FROM ({server} EXCEPT {cli})", cancellationToken) == 0
            && await CountAsync(connection, transaction, $"SELECT count(*) FROM ({cli} EXCEPT {server})", cancellationToken) == 0;
        foreach (var total in table.Totals)
        {
            var serverTotals = await TotalsAsync(
                connection, transaction, $"main.{table.ServerName}", ServerColumn(total.Group), ServerColumn(total.Value), cancellationToken);
            var cliTotals = await TotalsAsync(
                connection, transaction, $"cli.{table.Name}", total.Group, total.Value, cancellationToken);
            equal &= serverTotals.Count == cliTotals.Count
                && serverTotals.All(t => cliTotals.TryGetValue(t.Key, out var other) && other == t.Value);
        }

        return equal
            ? rows
            : throw new InvalidOperationException($"{table.ServerName} does not match the CLI store after the copy; nothing was changed.");
    }

    // Summed as decimal: SQLite would add the texts as floating point numbers.
    private static async Task<Dictionary<string, decimal>> TotalsAsync(
        SqliteConnection connection, DbTransaction transaction, string table, string group, string value, CancellationToken cancellationToken)
    {
        await using var command = Command(
            connection, transaction, $"SELECT coalesce({group}, ''), {value} FROM {table} WHERE {value} IS NOT NULL ORDER BY 1, 2");
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        var totals = new Dictionary<string, decimal>(StringComparer.Ordinal);
        while (await reader.ReadAsync(cancellationToken))
        {
            var key = reader.GetString(0);
            totals[key] = totals.GetValueOrDefault(key)
                + decimal.Parse(reader.GetString(1), NumberStyles.Number, CultureInfo.InvariantCulture);
        }

        return totals;
    }

    private static async Task<long> CountAsync(
        SqliteConnection connection, DbTransaction transaction, string sql, CancellationToken cancellationToken)
    {
        await using var command = Command(connection, transaction, sql);
        return (long)(await command.ExecuteScalarAsync(cancellationToken))!;
    }

    private static async Task ExecuteAsync(
        SqliteConnection connection, DbTransaction? transaction, string sql, CancellationToken cancellationToken)
    {
        await using var command = Command(connection, transaction, sql);
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    private static SqliteCommand Command(SqliteConnection connection, DbTransaction? transaction, string sql)
    {
        var command = connection.CreateCommand();
        command.Transaction = (SqliteTransaction?)transaction;
#pragma warning disable CA2100 // Built from the constant table and column names above.
        command.CommandText = sql;
#pragma warning restore CA2100
        return command;
    }

    // filledAt is filled_at_utc on the server, and "time" got a clearer name.
    private static string ServerColumn(string cliColumn) =>
        cliColumn == "time" ? "occurred_at_utc"
        : cliColumn.EndsWith("At", StringComparison.Ordinal) ? InvestmentsModel.SnakeCase(cliColumn) + "_utc"
        : InvestmentsModel.SnakeCase(cliColumn);

    private sealed record Total(string Group, string Value);

    private sealed record Table(string Name, string[] Columns, params Total[] Totals)
    {
        public string ServerName => $"invest_{Name}";

        public string CliColumns => string.Join(", ", Columns);

        public string ServerColumns => string.Join(", ", Columns.Select(ServerColumn));
    }
}
