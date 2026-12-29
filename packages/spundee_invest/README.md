# spundee_invest

Read-only import of the owner's Trading 212 history (filled orders, dividends, cash
transactions) into a local SQLite store, and the `invest` CLI that Claude chat sessions call
([ADR-0020](../../docs/decisions/0020-trading212-import-cli.md)). Pure Dart, no Flutter.
First use: realised gains of this year's sales (TREK-104).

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

Tests: `dart test` in this folder (CI runs it). All fixtures are made up
(`test/fake_t212.dart`, `test/fixtures/*.csv`). `test/dpapi_test.dart` runs on Windows only.

## Setup (owner, once)

1. In the Trading 212 app (Settings, API), create an API key for the **Invest** account with the
   **history scopes only** (`history:orders`, `history:dividends`, `history:transactions`; no
   trading or account scopes). Restricting it to your home IP address is recommended.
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
| `status` | Counts per kind, source, side and type; raw item counts; last sync per kind and whether the last one did not finish (`unfinished`); CSV import count; `apiFieldNames`: the field names seen in raw API items (names only, never values). |

Error codes: `usage`, `no_terminal`, `key_empty`, `no_key`, `unauthorized` (401), `scope_missing`
(403), `rate_limited`, `http_error`, `network_error`, `unexpected_response`, `csv_invalid`,
`file_not_found`, `file_read_failed`, `key_store_corrupt`, `key_store_unreadable`,
`key_store_write_failed`, `unsupported_platform`, `store_open_failed`, `schema_too_new`,
`internal`.

## Location

| What | Path |
|---|---|
| Database | `<home>\invest\trading212.db` |
| API key (DPAPI) | `<home>\invest\trading212-key.dpapi` |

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
