using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace Spundee.Server.Data.Migrations
{
    /// <inheritdoc />
    public partial class AddInvestments : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.CreateTable(
                name: "invest_cash_transactions",
                columns: table => new
                {
                    id = table.Column<string>(type: "TEXT", nullable: false),
                    type = table.Column<string>(type: "TEXT", nullable: false),
                    amount = table.Column<string>(type: "TEXT", nullable: false),
                    currency = table.Column<string>(type: "TEXT", nullable: true),
                    occurred_at_utc = table.Column<string>(type: "TEXT", nullable: false),
                    match_key = table.Column<string>(type: "TEXT", nullable: false),
                    api_key = table.Column<string>(type: "TEXT", nullable: true),
                    csv_key = table.Column<string>(type: "TEXT", nullable: true),
                    csv_id = table.Column<string>(type: "TEXT", nullable: true),
                    created_at_utc = table.Column<string>(type: "TEXT", nullable: false),
                    updated_at_utc = table.Column<string>(type: "TEXT", nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_invest_cash_transactions", x => x.id);
                    table.CheckConstraint("ck_invest_cash_transactions_key", "api_key IS NOT NULL OR csv_key IS NOT NULL");
                });

            migrationBuilder.CreateTable(
                name: "invest_dividends",
                columns: table => new
                {
                    id = table.Column<string>(type: "TEXT", nullable: false),
                    type = table.Column<string>(type: "TEXT", nullable: true),
                    ticker = table.Column<string>(type: "TEXT", nullable: true),
                    isin = table.Column<string>(type: "TEXT", nullable: false),
                    name = table.Column<string>(type: "TEXT", nullable: true),
                    quantity = table.Column<string>(type: "TEXT", nullable: false),
                    gross_per_share = table.Column<string>(type: "TEXT", nullable: true),
                    instrument_currency = table.Column<string>(type: "TEXT", nullable: true),
                    amount = table.Column<string>(type: "TEXT", nullable: false),
                    currency = table.Column<string>(type: "TEXT", nullable: true),
                    amount_in_euro = table.Column<string>(type: "TEXT", nullable: true),
                    withholding_tax = table.Column<string>(type: "TEXT", nullable: true),
                    withholding_tax_currency = table.Column<string>(type: "TEXT", nullable: true),
                    paid_at_utc = table.Column<string>(type: "TEXT", nullable: false),
                    match_key = table.Column<string>(type: "TEXT", nullable: false),
                    api_key = table.Column<string>(type: "TEXT", nullable: true),
                    csv_key = table.Column<string>(type: "TEXT", nullable: true),
                    csv_id = table.Column<string>(type: "TEXT", nullable: true),
                    created_at_utc = table.Column<string>(type: "TEXT", nullable: false),
                    updated_at_utc = table.Column<string>(type: "TEXT", nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_invest_dividends", x => x.id);
                    table.CheckConstraint("ck_invest_dividends_key", "api_key IS NOT NULL OR csv_key IS NOT NULL");
                });

            migrationBuilder.CreateTable(
                name: "invest_manual_splits",
                columns: table => new
                {
                    id = table.Column<string>(type: "TEXT", maxLength: 36, nullable: false),
                    isin = table.Column<string>(type: "TEXT", nullable: false),
                    day = table.Column<string>(type: "TEXT", nullable: false),
                    new_shares = table.Column<string>(type: "TEXT", nullable: false),
                    old_shares = table.Column<string>(type: "TEXT", nullable: false),
                    created_at_utc = table.Column<string>(type: "TEXT", nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_invest_manual_splits", x => x.id);
                });

            migrationBuilder.CreateTable(
                name: "invest_raw_items",
                columns: table => new
                {
                    source = table.Column<string>(type: "TEXT", nullable: false),
                    kind = table.Column<string>(type: "TEXT", nullable: false),
                    key = table.Column<string>(type: "TEXT", nullable: false),
                    json = table.Column<string>(type: "TEXT", nullable: false),
                    first_seen_at_utc = table.Column<string>(type: "TEXT", nullable: false),
                    last_seen_at_utc = table.Column<string>(type: "TEXT", nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_invest_raw_items", x => new { x.source, x.kind, x.key });
                });

            migrationBuilder.CreateTable(
                name: "invest_sync_state",
                columns: table => new
                {
                    kind = table.Column<string>(type: "TEXT", nullable: false),
                    last_sync_at_utc = table.Column<string>(type: "TEXT", nullable: true),
                    last_full_sync_at_utc = table.Column<string>(type: "TEXT", nullable: true),
                    sync_started_at_utc = table.Column<string>(type: "TEXT", nullable: true)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_invest_sync_state", x => x.kind);
                });

            migrationBuilder.CreateTable(
                name: "invest_trades",
                columns: table => new
                {
                    id = table.Column<string>(type: "TEXT", nullable: false),
                    api_order_id = table.Column<string>(type: "TEXT", nullable: true),
                    side = table.Column<string>(type: "TEXT", nullable: false),
                    fill_type = table.Column<string>(type: "TEXT", nullable: false),
                    order_type = table.Column<string>(type: "TEXT", nullable: true),
                    ticker = table.Column<string>(type: "TEXT", nullable: true),
                    isin = table.Column<string>(type: "TEXT", nullable: false),
                    name = table.Column<string>(type: "TEXT", nullable: true),
                    quantity = table.Column<string>(type: "TEXT", nullable: false),
                    price = table.Column<string>(type: "TEXT", nullable: true),
                    instrument_currency = table.Column<string>(type: "TEXT", nullable: true),
                    account_currency = table.Column<string>(type: "TEXT", nullable: true),
                    fx_rate = table.Column<string>(type: "TEXT", nullable: true),
                    net_value = table.Column<string>(type: "TEXT", nullable: true),
                    realised_pnl = table.Column<string>(type: "TEXT", nullable: true),
                    filled_at_utc = table.Column<string>(type: "TEXT", nullable: false),
                    match_key = table.Column<string>(type: "TEXT", nullable: false),
                    api_key = table.Column<string>(type: "TEXT", nullable: true),
                    csv_key = table.Column<string>(type: "TEXT", nullable: true),
                    csv_id = table.Column<string>(type: "TEXT", nullable: true),
                    created_at_utc = table.Column<string>(type: "TEXT", nullable: false),
                    updated_at_utc = table.Column<string>(type: "TEXT", nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_invest_trades", x => x.id);
                    table.CheckConstraint("ck_invest_trades_key", "api_key IS NOT NULL OR csv_key IS NOT NULL");
                    table.CheckConstraint("ck_invest_trades_side", "side IN ('BUY', 'SELL')");
                });

            migrationBuilder.CreateTable(
                name: "invest_trade_charges",
                columns: table => new
                {
                    trade_id = table.Column<string>(type: "TEXT", nullable: false),
                    source = table.Column<string>(type: "TEXT", nullable: false),
                    position = table.Column<int>(type: "INTEGER", nullable: false),
                    name = table.Column<string>(type: "TEXT", nullable: false),
                    amount = table.Column<string>(type: "TEXT", nullable: false),
                    currency = table.Column<string>(type: "TEXT", nullable: true)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_invest_trade_charges", x => new { x.trade_id, x.source, x.position });
                    table.ForeignKey(
                        name: "FK_invest_trade_charges_invest_trades_trade_id",
                        column: x => x.trade_id,
                        principalTable: "invest_trades",
                        principalColumn: "id",
                        onDelete: ReferentialAction.Cascade);
                });

            migrationBuilder.CreateIndex(
                name: "IX_invest_cash_transactions_api_key",
                table: "invest_cash_transactions",
                column: "api_key",
                unique: true);

            migrationBuilder.CreateIndex(
                name: "IX_invest_cash_transactions_csv_id",
                table: "invest_cash_transactions",
                column: "csv_id");

            migrationBuilder.CreateIndex(
                name: "IX_invest_cash_transactions_csv_key",
                table: "invest_cash_transactions",
                column: "csv_key",
                unique: true);

            migrationBuilder.CreateIndex(
                name: "IX_invest_cash_transactions_match_key",
                table: "invest_cash_transactions",
                column: "match_key");

            migrationBuilder.CreateIndex(
                name: "IX_invest_cash_transactions_occurred_at_utc",
                table: "invest_cash_transactions",
                column: "occurred_at_utc");

            migrationBuilder.CreateIndex(
                name: "IX_invest_dividends_api_key",
                table: "invest_dividends",
                column: "api_key",
                unique: true);

            migrationBuilder.CreateIndex(
                name: "IX_invest_dividends_csv_id",
                table: "invest_dividends",
                column: "csv_id");

            migrationBuilder.CreateIndex(
                name: "IX_invest_dividends_csv_key",
                table: "invest_dividends",
                column: "csv_key",
                unique: true);

            migrationBuilder.CreateIndex(
                name: "IX_invest_dividends_match_key",
                table: "invest_dividends",
                column: "match_key");

            migrationBuilder.CreateIndex(
                name: "IX_invest_dividends_paid_at_utc",
                table: "invest_dividends",
                column: "paid_at_utc");

            migrationBuilder.CreateIndex(
                name: "IX_invest_manual_splits_isin_day",
                table: "invest_manual_splits",
                columns: new[] { "isin", "day" },
                unique: true);

            migrationBuilder.CreateIndex(
                name: "IX_invest_trades_api_key",
                table: "invest_trades",
                column: "api_key",
                unique: true);

            migrationBuilder.CreateIndex(
                name: "IX_invest_trades_api_order_id",
                table: "invest_trades",
                column: "api_order_id");

            migrationBuilder.CreateIndex(
                name: "IX_invest_trades_csv_id",
                table: "invest_trades",
                column: "csv_id");

            migrationBuilder.CreateIndex(
                name: "IX_invest_trades_csv_key",
                table: "invest_trades",
                column: "csv_key",
                unique: true);

            migrationBuilder.CreateIndex(
                name: "IX_invest_trades_filled_at_utc",
                table: "invest_trades",
                column: "filled_at_utc");

            migrationBuilder.CreateIndex(
                name: "IX_invest_trades_isin",
                table: "invest_trades",
                column: "isin");

            migrationBuilder.CreateIndex(
                name: "IX_invest_trades_match_key",
                table: "invest_trades",
                column: "match_key");
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropTable(
                name: "invest_cash_transactions");

            migrationBuilder.DropTable(
                name: "invest_dividends");

            migrationBuilder.DropTable(
                name: "invest_manual_splits");

            migrationBuilder.DropTable(
                name: "invest_raw_items");

            migrationBuilder.DropTable(
                name: "invest_sync_state");

            migrationBuilder.DropTable(
                name: "invest_trade_charges");

            migrationBuilder.DropTable(
                name: "invest_trades");
        }
    }
}
