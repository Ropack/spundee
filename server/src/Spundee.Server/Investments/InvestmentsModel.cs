using System.Text.RegularExpressions;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Metadata.Builders;

namespace Spundee.Server.Investments;

/// <summary>The <c>invest_*</c> tables (ADR-0027).</summary>
internal static partial class InvestmentsModel
{
    public static ModelBuilder AddInvestments(this ModelBuilder modelBuilder)
    {
        modelBuilder.Entity<Trade>(trade =>
        {
            ConfigureRow(trade, "invest_trades", t => t.HasCheckConstraint("ck_invest_trades_side", "side IN ('BUY', 'SELL')"));
            trade.HasIndex(t => t.ApiOrderId);
            trade.HasIndex(t => t.FilledAtUtc);
            trade.HasIndex(t => t.Isin);
        });

        modelBuilder.Entity<TradeCharge>(charge =>
        {
            charge.ToTable("invest_trade_charges");
            charge.HasKey(c => new { c.TradeId, c.Source, c.Position });
            charge.HasOne<Trade>().WithMany().HasForeignKey(c => c.TradeId).OnDelete(DeleteBehavior.Cascade);
            charge.Property(c => c.Source).HasConversion(source => Text(source), text => Parse<ImportSource>(text));
            UseSnakeCaseColumns(charge);
        });

        modelBuilder.Entity<Dividend>(dividend =>
        {
            ConfigureRow(dividend, "invest_dividends");
            dividend.HasIndex(d => d.PaidAtUtc);
        });

        modelBuilder.Entity<CashTransaction>(transaction =>
        {
            ConfigureRow(transaction, "invest_cash_transactions");
            transaction.HasIndex(t => t.OccurredAtUtc);
        });

        modelBuilder.Entity<RawItem>(item =>
        {
            item.ToTable("invest_raw_items");
            item.HasKey(i => new { i.Source, i.Kind, i.Key });
            item.Property(i => i.Source).HasConversion(source => Text(source), text => Parse<ImportSource>(text));
            item.Property(i => i.Kind).HasConversion(kind => Text(kind), text => Parse<HistoryKind>(text));
            UseSnakeCaseColumns(item);
        });

        modelBuilder.Entity<SyncState>(state =>
        {
            state.ToTable("invest_sync_state");
            state.HasKey(s => s.Kind);
            state.Property(s => s.Kind).HasConversion(kind => Text(kind), text => Parse<HistoryKind>(text));
            UseSnakeCaseColumns(state);
        });

        modelBuilder.Entity<ManualSplit>(split =>
        {
            split.ToTable("invest_manual_splits");
            split.HasKey(s => s.Id);
            split.HasIndex(s => new { s.Isin, s.Day }).IsUnique();
            UseSnakeCaseColumns(split);
        });

        return modelBuilder;
    }

    /// <summary><c>FilledAtUtc</c> or <c>filledAt</c> style names as <c>filled_at_utc</c>, <c>filled_at</c>.</summary>
    public static string SnakeCase(string name) => WordStart().Replace(name, "_$0").ToLowerInvariant();

    /// <summary>The stored text of an enum value, the same as in the CLI store.</summary>
    private static string Text<T>(T value)
        where T : struct, Enum => value.ToString().ToLowerInvariant();

    private static T Parse<T>(string text)
        where T : struct, Enum => Enum.Parse<T>(text, ignoreCase: true);

    private static void ConfigureRow<T>(EntityTypeBuilder<T> row, string table, Action<TableBuilder<T>>? configureTable = null)
        where T : ImportedRow
    {
        row.ToTable(table, t =>
        {
            t.HasCheckConstraint($"ck_{table}_key", "api_key IS NOT NULL OR csv_key IS NOT NULL");
            configureTable?.Invoke(t);
        });
        row.HasKey(r => r.Id);
        row.HasIndex(r => r.ApiKey).IsUnique();
        row.HasIndex(r => r.CsvKey).IsUnique();
        row.HasIndex(r => r.MatchKey);
        row.HasIndex(r => r.CsvId);
        UseSnakeCaseColumns(row);
    }

    private static void UseSnakeCaseColumns(EntityTypeBuilder entity)
    {
        foreach (var property in entity.Metadata.GetProperties())
        {
            property.SetColumnName(SnakeCase(property.Name));
        }
    }

    [GeneratedRegex("(?<!^)[A-Z]")]
    private static partial Regex WordStart();
}
