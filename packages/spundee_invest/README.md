# spundee_invest

Read-only import of the owner's Trading 212 history (filled orders, dividends, cash
transactions) into a local SQLite store, and the `invest` CLI that Claude chat sessions call
([ADR-0020](../../docs/decisions/0020-trading212-import-cli.md)). Pure Dart, no Flutter.
It also computes the realised gains of a tax year's sales for the Czech tax return
([ADR-0022](../../docs/decisions/0022-realised-gains-report.md)); **not tax advice**.

The server now imports the same history itself
([ADR-0027](../../docs/decisions/0027-trading212-server-import.md), `server/README.md`,
*Trading 212*), and new features read the server's data. This CLI stays as the fallback, for CSV
imports and for the gains report; its store is separate and is copied to the server once with
`Spundee.Server invest migrate`. The two must store the same rows: `test/server_parity_test.dart`
writes what the CLI stores for a made-up history to `test/fixtures/server/`, and the server tests
compare against those files. Change an import rule in both places, and a schema change here also
needs `CliStoreMigration` on the server.

- `lib/src/t212_client.dart`: client for the Trading 212 Public API v0 (live). **GET requests
  to the three history endpoints only**; there is no code for orders, exports or any other
  write. Cursor pagination through `nextPagePath` (accepted only as a relative path on the same
  endpoint, so the key is never sent elsewhere), rate limits from the `x-ratelimit-*` headers,
  retries on 429, 408, 5xx and network errors.
- `lib/src/api_mapping.dart`, `lib/src/csv_import.dart`: API items and activity statement CSV
  rows to normalised rows (`lib/src/models.dart`).
- `lib/src/invest_store.dart`, `lib/src/schema.dart`: the SQLite store.
- `lib/src/dpapi_credential_store.dart`: the API key and secret, encrypted with Windows DPAPI.
- `lib/src/cli.dart`, `bin/invest.dart`: the CLI.
- Gains report (ADR-0022): `lib/src/decimal.dart` (exact decimals), `lib/src/tax_calendar.dart`
  (Prague day, settlement lag, time test), `lib/src/cnb_rates.dart` (ČNB daily and uniform
  rates, cached), `lib/src/gains.dart` (FIFO lot engine, year totals),
  `lib/src/gains_report.dart` (text, CSV, JSON).

Tests: `dart test` in this folder (CI runs it). All fixtures are made up
(`test/fake_t212.dart`, `test/fixtures/*.csv`). `test/dpapi_test.dart` runs on Windows only.

## Setup (owner, once)

1. In the Trading 212 app (Settings, API), create an API key for the **Invest** account with the
   **history scopes** (`history:orders`, `history:dividends`, `history:transactions`) and, for
   `positions-check`, `portfolio`; no trading or account scopes. Restricting it to your home IP address is recommended.
2. In **your own** terminal (not through Claude), from the repository folder, run:

   ```powershell
   tool\invest.cmd key set
   ```

   It asks for the key and the secret without showing them and stores them encrypted for your
   Windows user. The key is never an argument, never read from a pipe, never printed.
3. `tool\invest.cmd key check` tells which scopes the key has (one request per endpoint).

`key delete` forgets the key. Revoke a key you no longer use in the Trading 212 app.

## Commands

Every call prints exactly one JSON line on stdout (`{"ok": true, ...}` or
`{"ok": false, "error": {"code": ..., "message": ...}}`); exit code 0, 1 (error) or 2 (usage).
`--pretty` indents it. `tool\invest.cmd` builds the native bundle when the sources changed
(messages on stderr), like `tool\ledger.cmd`.

| Command | What it does |
|---|---|
| `key set` | Owner only, interactive terminal: stores the key (see Setup). Fails with `no_terminal` otherwise. |
| `key status` | Whether a key is stored, and where. |
| `key check` | Reads one item from each history endpoint; reports `ok` or the error code per scope. |
| `key delete` | Forgets the key. |
| `sync [--full]` | Pulls orders, dividends and cash transactions. The first sync of each kind (or `--full`) reads every page; later syncs stop after the first page that holds only stored items (the API returns the newest first). A sync that did not finish (error, crash) leaves a mark in `sync_state`, and the next sync of that kind reads every page again, so no items are skipped. A `nextPagePath` that repeats stops the sync with `unexpected_response`. Reports per kind: `pages`, `items`, `added`, `matched` (joined with a CSV row), `updated`, `unchanged`, `notFilled` (orders without a fill), `unmapped` (kept raw; `problems` names the field), and the request statistics. |
| `import-csv <file> [--dry-run]` | Imports an activity statement CSV. Reports per kind `added`, `matched` (joined with an API row) and `already` (imported before), `skippedActions` (by action text), the header `columns` and the `unusedColumns`. `--dry-run` keeps nothing. |
| `list trades\|dividends\|transactions` | Rows, oldest first. Filters: `--year YYYY` (UTC calendar year), `--isin`, `--side BUY\|SELL` (trades), `--type` (dividends, transactions), `--limit`. Each row has `source`: `api`, `csv` or `api+csv`; trades have their `charges`. |
| `gains --year YYYY` | Realised gains of the sales whose trade day (Europe/Prague) is in the year; only fills up to 31 December of the year are matched, so later trades never block it; see *Gains report*. Prints counts, warning codes and file paths only. |
| `positions-check [--details]` | Matches all history by quantity (no exchange rates needed; the splits file applies) and compares the open lots per ISIN with the current Trading 212 positions (`GET /equity/positions`, needs the `portfolio` scope). Prints `isins`, `match`, `nearMatch` (within 0.000001), `mismatch`, `onlyInOpenLots`, `onlyInPositions`, `manualSplits`, `possibleMissingSplits` (see *Gains report*); `--details` writes the per-ISIN differences to `<home>\invest\reports\positions-check.csv`. |
| `status` | Counts per kind, source, side and type; raw item counts; last sync per kind and whether the last one did not finish (`unfinished`); CSV import count; `apiFieldNames`: the field names seen in raw API items (names only, never values). |

Error codes: `usage`, `no_terminal`, `key_empty`, `no_key`, `unauthorized` (401), `scope_missing`
(403), `rate_limited`, `http_error`, `network_error`, `unexpected_response`, `csv_invalid`,
`file_not_found`, `file_read_failed`, `key_store_corrupt`, `key_store_unreadable`,
`key_store_write_failed`, `unsupported_platform`, `store_open_failed`, `schema_too_new`,
`rate_missing`, `unmatched_sale`, `split_mismatch`, `unsupported_fill_type`, `missing_price`,
`missing_charge_currency`, `splits_file_invalid`, `split_duplicate`, `internal`.

## Location

| What | Path |
|---|---|
| Database | `<home>\invest\trading212.db` |
| API key (DPAPI) | `<home>\invest\trading212-key.dpapi` |
| ČNB rate cache | `<home>\invest\cnb\daily-<year>.json` |
| Gains reports | `<home>\invest\reports\gains-<year>[-fxfee].txt\|csv\|json` |
| Splits the history lacks (owner) | `<home>\invest\splits.csv` |

`<home>` is `SPUNDEE_LEDGER_HOME` when set, otherwise `%APPDATA%\spundee`, the same home as the
ledger CLI and the entry record store. Nothing here is ever written to the repository; real
exports must not be put in the repository either (`.gitignore` blocks CSV files in this package
except the test fixtures).

## Store

Plain SQL, `TEXT` and `INTEGER` columns only, schema version in `PRAGMA user_version`
(migrations appended in `schema.dart`, never edited).

- `raw_items`: every API item and CSV row as JSON, keyed by source, kind and key (API: the
  order and fill ids, or `reference`; CSV: the row's dedup key). Kept even when an item cannot
  be mapped.
- `trades` (one row per fill), `trade_charges` (itemised fees and taxes, per source),
  `dividends`, `cash_transactions`: normalised rows. Bookkeeping columns: `id`, `matchKey`,
  `apiKey` (fill id or `reference`), `csvKey`, `csvId` (the CSV `ID` cell), `createdAt`,
  `updatedAt`.
- `sync_state` (last and last full sync per kind; `syncStartedAt` is set while a sync runs and
  left set when it did not finish), `csv_imports` (counts per imported file).

Values:

- Numbers are exact decimal text as the source gives them (`0.5`, `-185.4`), not floats and not
  minor units: quantities are fractional and prices have more than two decimals. Each value is
  in the currency named next to it (`price` in `instrumentCurrency`; `netValue`, `realisedPnl`
  in `accountCurrency`). Signs and the direction of `fxRate` are stored as each source gives
  them; they are not documented, so consumers check them on real data (TREK-104).
- `quantity` is without sign; `side` says `BUY` or `SELL`.
- Times are UTC text with milliseconds (`2030-03-01T14:30:05.120Z`). CSV times are read as UTC.

## Deduplication between API and CSV

A CSV row and an API item describing the same event become **one row** (`source: api+csv`;
API values win, CSV-only values such as dividend withholding tax are kept only on CSV rows).
They are matched in this order:

1. By id, when exactly one candidate has it: a CSV trade with ID `EOF<n>` and the API order
   with id `<n>`; a CSV cash row whose ID equals the API `reference`.
2. By match key:
   - trade: ISIN, side, quantity, fill time to the second;
   - dividend: ISIN, pay day (UTC), quantity;
   - cash transaction: type, amount without sign, time to the second.

Re-importing a CSV row is recognised by its `csvKey` (action plus ID, or, without an ID, action,
time, ISIN, shares and total); a re-synced API item by its id. A CSV row without an ID is
therefore matched by its content: two truly identical ID-less rows in one export (same action,
time, ISIN, shares and total) collapse into one row. This is rare and accepted.

**Not yet checked on a real export.** The CSV layout, the id correspondence in step 1 and the
CSV time zone are assumptions from public descriptions of the export; the parser is tested on
made-up fixtures only. The owner skipped the real-export check in TREK-103 (2026-12-18). To run
it later, sync first, then:

```powershell
tool\invest.cmd import-csv <path to the export> --dry-run
```

CSV rows that describe synced events should all count as `matched`, and `unusedColumns` shows
columns the parser does not know. Report only these counts and column names, never values.

CSV actions mapped: `Market|Limit|Stop|Stop limit buy|sell` (trades), `Dividend (<type>)`,
`Deposit`, `Withdrawal`, `Interest on cash`, `Lending interest`, `Card debit`, `Card credit`,
`Spending cashback`, `Currency conversion`. Anything else is skipped and counted by name.

## Gains report

**Not tax advice.** The owner's choices and the legal basis are in
[ADR-0022](../../docs/decisions/0022-realised-gains-report.md) and
`docs/research/cz-securities-tax.md` section 12.

```powershell
tool\invest.cmd sync
tool\invest.cmd gains --year 2026
tool\invest.cmd positions-check
```

`gains` options: `--include-fx-fee` (count the currency conversion fee on both legs; off by
default), `--us-lag N` (US settlement lag from 2024-05-28, default 1; T+2 before), `--uk-lag N`
and `--eu-lag N` (default 2), `--borderline-days N` (default 3).

- FIFO per ISIN over the whole history; a split (`STOCK_SPLIT` SELL and BUY) scales the open
  lots and keeps their cost and acquisition day. A sale without an open lot, a split that does
  not fit, or another fill type stops the report with an error.
- **Splits the history lacks.** The Trading 212 API does not return every split (one real 10:1
  split had no `STOCK_SPLIT` fill and no raw item at all). Add such a split to
  `<home>\invest\splits.csv`, one per line as `ISIN,YYYY-MM-DD,NEW:OLD` (the date is the first
  trade day on the new share count; `10:1` = ten new shares for one old; a header line starting
  with `isin` and `#` comments are allowed). `gains` and `positions-check` apply it before the
  fills of that day, the reports list it with the open quantity before and after, and both
  print the `manualSplits` count. A line that does not parse stops with `splits_file_invalid`
  (naming the line number); a split that the imported history already has, or that the file
  lists twice (same ISIN within 7 days), stops with `split_duplicate`.
- **Missing split hint.** `positions-check` finds a missing split only while the position is
  open. For positions sold in full, both commands count `possibleMissingSplits`: neighbouring
  trades of one ISIN whose split-adjusted prices differ by about 4, 5, 6, 8, 10, 15, 20, 25, 30,
  50 or 100 times (either way, within 10 %) with no split between. The reports list them. It is
  a hint: a large price move also triggers it, and 2:1 and 3:1 splits are not detected (prices
  often double between trades months apart). Check each hint against the company's corporate
  actions and add real splits to the splits file.
- Trade day = Europe/Prague date of the fill. Both CZK methods are computed: the ČNB daily rate
  of each leg's trade day, and the uniform rate of each leg's year (published GFŘ value when
  known, otherwise computed from the month-end ČNB rates and flagged).
- Time test per lot: acquisition day = trade day + settlement lag (business days, holidays not
  known), sale day = trade day; exempt only after the third anniversary; borderline lots are
  flagged.
- Per year and method: both 100 000 Kč value-test totals, time-test-exempt proceeds (2025: the
  40 000 000 Kč cap), taxable gains and losses, the net result floored at zero, příloha č. 2
  type D reference values, exempt sales over 5 000 000 Kč (§ 38v), the average cost comparison.

The text file is for reading, the CSV has one row per matched lot with both methods, the JSON
has everything. They stay outside the repository; never paste their contents into Trekker, a PR
or git.
