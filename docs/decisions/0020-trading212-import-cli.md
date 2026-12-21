# ADR-0020: Local read-only Trading 212 import CLI before the backend

- **Status**: Accepted (owner, 2026-12-21)
- **Date**: 2026-12-11
- **Trekker**: TREK-103 (EPIC-11)

## Context

The owner wants their Trading 212 history (filled orders, dividends, cash transactions) in a
store Spundee owns now, ahead of the investments domain (TREK-52) and the platform imports
(TREK-53). The first use is TREK-104: match this year's share sales to buy lots to see the
potentially taxable realised gains. The owner already drives Spendee from Claude chat sessions
through a pure-Dart CLI with a local SQLite store (ADR-0006, ADR-0011); they want the same shape
here.

The research spike (TREK-51, `docs/research/investments-data.md` section 1) found:

- The Trading 212 Public API v0 (beta) has read-only history endpoints for orders, dividends and
  transactions, cursor pagination (`nextPagePath`), per-account rate limits announced in
  `x-ratelimit-*` headers, HTTP Basic auth with an API key and secret, scopes per key and an
  optional IP restriction. The terms allow personal use for one's own account only.
- The activity statement CSV (app export, or the API's report endpoint) is the fallback. Its
  layout is not documented.
- It recommended running the API on the server (TREK-13), because the web build must not hold
  the key.

Hard requirements from the owner for this task: the key and secret are entered only by the owner
in their own terminal at a hidden prompt, stored with Windows DPAPI or Credential Manager, never
in the repository, logs or output, and never seen by Claude. No order placement in the client.
Real trade data, exports and account ids never go into git, Trekker or PRs (public repository).

## Related decisions

- ADR-0002 (product scope) — consistent with; investments stay a single-owner feature, as the
  API terms require.
- ADR-0006 (Claude chat as entry engine) — same pattern: Claude calls a local CLI with a JSON
  contract; read-only here, so no preview-and-yes step is needed.
- ADR-0011 (entry record store) — follows its storage choices: `package:sqlite3`, plain SQL with
  `TEXT`/`INTEGER` columns, schema version in `PRAGMA user_version`, a pure-Dart package, data
  under `%APPDATA%\spundee` (or `SPUNDEE_LEDGER_HOME`), made-up test data only, built with
  `dart build cli`. Differs on purpose in two points: money is decimal text, not minor units
  (see Decision), and the rows are imported facts keyed by the broker's ids, not records
  Spundee creates, so there are no client UUIDs or soft deletes.
- ADR-0019 (recording entries, repair from the journal) — consistent with; reviewed for the
  idempotency rules. Here the raw source items play the journal's role: every API item and CSV
  row is kept, so normalised rows can be rebuilt.
- ADR-0010 (Google sign-in token handover) — reviewed for secret handling. It keeps the Spendee
  refresh token in a plain JSON file with a hidden prompt; this record keeps the hidden prompt
  and adds DPAPI encryption at rest, as the owner asked for broker credentials.
- ADR-0005 (Spendee via Firestore), ADR-0009 (batch journal), ADR-0012 (account mode),
  ADR-0015 to ADR-0018 (entry preferences, labels, transfers, payment sources) — unrelated to
  investments; nothing here touches Spendee or the ledger.
- ADR-0001, ADR-0003, ADR-0004, ADR-0007, ADR-0008, ADR-0013, ADR-0014 — process; unrelated.
- Not decided yet: the backend (TREK-13), the investments domain (TREK-52), the platform
  imports (TREK-53), the Trading 212 cash source for spending (TREK-60). This record must not
  constrain them; it says how the data moves there.

## Options considered

### Where the import runs

1. **Local CLI on the owner's PC now (chosen).** Pros: available today, same workflow as the
   ledger CLI; the key stays on the PC, encrypted for the owner's Windows user; no server to
   build or secure first. Cons: the PC must be on; a second copy of the logic may be needed on
   the server later.
2. **Wait for the backend (TREK-13).** Pros: one implementation, key on the server as the
   research recommends. Cons: blocks TREK-104 for this tax year on an undecided backend.
3. **In the Flutter app.** Cons: the web build would expose the key; no app UI for investments
   yet. Rejected.

### Key storage

1. **Windows DPAPI, current-user scope, in a file next to the store (chosen).** `CryptProtectData`
   through `dart:ffi` with an application-specific entropy. Pros: no new dependency beyond
   `package:ffi` (already in the lock file); the blob is useless on another machine or for
   another Windows user; simple to back up or delete; testable with a round trip. Cons: any
   program running as the owner can decrypt it if it knows the entropy (same for every
   user-scope secret store).
2. **Windows Credential Manager (`CredWriteW`).** Pros: visible and removable in the Windows UI.
   Cons: same protection level (also DPAPI underneath), more FFI surface, and credentials may
   roam with a domain profile. No gain for this case.
3. **Plain file like the Spendee token (ADR-0010).** Rejected: the owner asked for encryption at
   rest for broker credentials.

### Money and numbers

1. **Exact decimal text as the source gives it (chosen).** Quantities are fractional, prices and
   FX rates have many decimals; the API sends JSON numbers, which are turned into their
   shortest exact text (`0.5`, never `0.50000000001`). Pros: no rounding, comparable between
   sources. Cons: consumers parse it into a decimal type for arithmetic.
2. **Minor units like ADR-0011.** Rejected: does not fit fractional shares and instrument
   prices.

### Deduplication between API and CSV

1. **One normalised row per event, joined by id where the ids correspond, else by a match key
   (chosen).** Pros: API and CSV imports never double count, and a CSV import can fill a period
   the API missed. Cons: the id correspondence and the CSV time zone are not documented; a
   wrong assumption shows up as unmatched rows, which `import-csv --dry-run` reports.
2. **Separate tables per source.** Pros: no matching. Cons: every consumer must merge; easy to
   double count. Rejected.

## Decision

- New pure-Dart package `packages/spundee_invest` with the `invest` CLI, wrapped by
  `tool\invest.cmd` (built with `dart build cli` by `tool\invest-build.ps1`, like the ledger).
  Commands: `key set|status|check|delete`, `sync [--full]`, `import-csv <file> [--dry-run]`,
  `list trades|dividends|transactions` with year, ISIN, side, type and limit filters, `status`.
  One JSON line per call. Contract in `packages/spundee_invest/README.md`.
- **Read-only client.** It issues GET requests to `/api/v0/equity/history/orders`,
  `/dividends` and `/transactions` on the live host only. There is no code path for any other
  method or endpoint (a test checks the sources). `nextPagePath` is followed only as a relative
  path on the same endpoint, so credentials cannot be sent elsewhere. Rate limits come from the
  `x-ratelimit-remaining` and `x-ratelimit-reset` headers; 429, 408, 5xx and network errors are
  retried with the reset time or an exponential backoff. Instrument metadata is not fetched:
  order and dividend items already carry ticker, ISIN, name and currency. The CSV report
  endpoint is not used (it is a POST); the owner exports the CSV from the app.
- **Key handling.** `invest key set` asks for the key and the secret at a prompt without echo,
  only when stdin is an interactive console that can turn echo off; otherwise it fails with
  `no_terminal`. The key is never an argument, environment variable or piped input. The pair is
  encrypted with DPAPI (current user, entropy `spundee-trading212-credentials-v1`) and written to
  `<home>\invest\trading212-key.dpapi`. Output and error messages never contain the key, the
  secret or the `Authorization` header (`T212Credentials.toString` is redacted; HTTP errors
  quote only a short excerpt of the response body). The owner creates a key with the history
  scopes only (`history:orders`, `history:dividends`, `history:transactions`) and may restrict
  it to their IP address; `key check` reports which scopes work.
- **Store.** SQLite at `<home>\invest\trading212.db` (`<home>` = `SPUNDEE_LEDGER_HOME` or
  `%APPDATA%\spundee`), separate from the entry record store. `raw_items` keeps every API item
  and CSV row as JSON. Normalised tables: `trades` (one row per fill: side, fill type, order
  type, ticker, ISIN, name, quantity, price, instrument and account currency, FX rate, net
  value, realised P/L, fill time, order id) with `trade_charges` (itemised fees and taxes with
  the API's names), `dividends`, `cash_transactions`; plus `sync_state` and `csv_imports`.
  Numbers are exact decimal text, times fixed-width UTC text.
- **Idempotency and incremental sync.** API rows are keyed by the API's ids (fill id,
  `reference`); a re-sync updates changed rows and adds nothing else. The first sync of a kind
  walks every page; later ones stop after the first page whose items are all stored (newest
  first). Each page is one transaction. A sync records its start in `sync_state` before the
  first page and clears the mark when it finishes; when the next sync finds the mark still set
  (an error or crash in between), it walks every page, so an interrupted incremental sync
  cannot leave a gap behind the first, already stored page. A repeating `nextPagePath` stops
  the sync with an error.
- **CSV fallback and dedup.** The parser reads the header row (any column order, currency in a
  `Currency (X)` column or in the header like `Total (EUR)`), maps trade, dividend and cash
  actions to the same normalised rows, and skips other actions by name. A CSV row and an API
  item for the same event become one row: matched by id when exactly one candidate has it (CSV
  `EOF<n>` and API order id `<n>`; CSV ID and API `reference`), otherwise by a match key (trade:
  ISIN, side, quantity, time to the second; dividend: ISIN, UTC pay day, quantity; cash: type,
  absolute amount, time to the second). API values win. CSV rows are re-recognised by their ID
  (or, without one, by their content, so two truly identical ID-less rows in one export
  collapse into one; rare and accepted). The layout, the time zone (read as UTC) and the id
  correspondence are to be confirmed on a real export by the owner, locally, with
  `import-csv --dry-run` after a sync; only counts are reported. **The owner skipped this check
  in TREK-103 (2026-12-18)**, so the CSV path is verified on made-up fixtures only; the package
  README says how to run it later.
- **Privacy.** Nothing under `<home>` goes into the repository; `.gitignore` blocks CSV files in
  the package except the made-up fixtures. Tests use made-up data only. `status` shows counts
  and API field names, never values. Sessions report only counts to Trekker and PRs.

## Consequences

- TREK-104 can read trades with itemised charges for any year from `list trades --year`.
- TREK-52 and TREK-53 can take this package as the Trading 212 adapter: the client and the
  mapping have no CLI or Windows dependency except the DPAPI store, so a server (TREK-13) can
  reuse them with its own secret storage, and the raw items allow a lossless migration.
- TREK-60 (Trading 212 cash source) and TREK-57 (verify sources) get the card answer from
  `status` after a real sync; this task records it in `docs/research/bank-integration.md`.
- The Spendee refresh token (ADR-0010) is still a plain file. Moving it to the same DPAPI store
  is a possible follow-up; not done here (ledger scope).
- Risks: the API is beta and may change field names (unmapped items are kept raw and counted,
  not lost); the CSV layout may change (the parser fails loudly on a missing `Action` or `Time`
  column and reports unused columns). Revisit when the backend exists (TREK-13), when the
  investments domain is designed (TREK-52), or when Trading 212 documents the CSV.
