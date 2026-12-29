# ADR-0027: Trading 212 import as a server job, with a one-time copy of the CLI store

- **Status**: Proposed
- **Date**: 2026-12-29
- **Trekker**: TREK-112 (EPIC-11)

## Context

ADR-0020 built a local read-only import CLI "until the backend exists". ADR-0021 put the backend
on the owner's PC and named moving this import into a server job as follow-up work. The web
frontend (TREK-106, ADR-0023) starts with a screen of the trades, so the data must be in the
server database.

TREK-104 (realised gains, PR #35) found that the Trading 212 API does not return every stock
split. Lot matching then needs splits the owner supplies, so the data model must have a place for
them that a sync does not overwrite.

## Related decisions

- ADR-0020 (import CLI): its normalisation, deduplication and sync rules are kept. This record
  changes where the import runs and where new features read from.
- ADR-0021 (backend): follows *Server jobs* (idempotent, cursor-driven, caught up at start) and
  *Secrets*. It says money is stored as integer minor units; the `invest_*` tables keep the exact
  decimal text of ADR-0020 instead, for the same reason (fractional shares, long prices and rates).
- ADR-0024 (backups): the new tables are part of the database snapshot; nothing to add.
- ADR-0025 (sign-in): no endpoint is added here.
- ADR-0002 (scope): investments stay a single-owner feature.
- ADR-0011 (entry record store): differs as ADR-0020 does: imported rows are keyed by the
  broker's ids, not by client UUIDs, and have no soft deletes.
- ADR-0022 (realised gains, in PR #35, not merged yet): reads the CLI store and a local splits
  file; stays on the CLI for now.

## Options considered

### How to keep the two imports equal

1. **Port to C#, checked against files written by the Dart tests (chosen).** The Dart package
   writes what it stores for a made-up history to SQL dumps; the server tests must produce the
   same cells. Pro: a rule changed on one side only fails a test. Con: two implementations.
2. **Run the Dart CLI from the server.** One implementation, but it needs a Dart build in the
   service, another key store (DPAPI of the owner's user) and a second database.

### Existing data

1. **Copy the CLI store once (chosen).** Keeps rows from CSV files, raw items and ids.
2. **Import everything again from the API.** Simpler, but loses CSV rows.

### Owner-supplied splits

1. **Own table (chosen).** Imported rows stay exactly what the source said, and a sync or a new
   copy of the CLI store cannot remove the owner's data.
2. **Made-up `STOCK_SPLIT` trades.** No new table, but invented rows among imported facts, which
   would double if the API returns the split later.

## Decision

- **Job.** `Trading212SyncJob` on Quartz: every six hours and two minutes after server start. An
  incremental run costs one request per kind.
- **Client.** GET requests only, to the three history endpoints of the live host, which is not
  configurable. No redirects; a next page is accepted only on the same endpoint. Rate limits as in
  ADR-0020, with two differences: the wait is counted from the response's `Date` header, so a
  wrong PC clock does not matter, and a reset more than five minutes away ends the run instead of
  being cut short, which would ask too early.
- **No gaps.** As in ADR-0020: each page is one transaction, the start of a sync is stored before
  the first page and cleared at the end, and a run that finds the mark set reads every page. A
  server stop interrupts a waiting sync at once; the mark covers it. One kind failing does not stop
  the others, except when the key is rejected, the network fails or the rate limit is reached.
- **Full sync on request.** `Spundee.Server invest full-sync` sets the same mark, so the next sync
  reads every page. It is the counterpart of the CLI's `sync --full`.
- **Key.** Two secrets, `trading212.api-key` and `trading212.api-secret`, set by the owner with
  `secrets set`. The HTTP client's own logging is removed, and error messages name only the
  endpoint, the status and field names, not the response body.
- **Tables.** `invest_raw_items`, `invest_trades`, `invest_trade_charges`, `invest_dividends`,
  `invest_cash_transactions`, `invest_sync_state` with the columns, ids and values of the CLI
  store, and `invest_manual_splits` (ISIN, first Prague trade day on the new share count, new and
  old shares as decimal text, as in the splits file of TREK-104). Nothing writes the splits yet.
- **Migration.** `Spundee.Server invest migrate --from <trading212.db>`, run by the owner in an
  elevated console, copies the store in one transaction and commits only if row counts, all cells
  and the totals per currency are equal. It refuses when the server already has imported data,
  unless `--replace` is given. The CLI store is opened read-only. Both `invest` commands refuse
  while the Windows service runs, because a sync in progress would overwrite the sync state. The log of imported CSV files is not copied.
- **The CLI stays** as the fallback, for CSV imports and for the gains report. The server's data
  is what new features read. The CLI is retired when both of its remaining uses have moved.

## Consequences

- TREK-106 can read trades from the server database. **The tables have no owner column**: they
  hold one person's account. An endpoint over them must admit only the owner, not every
  allow-listed user, or the partner sees the data too.
- After the copy the two stores develop separately. A CSV file imported with the CLI later does
  not reach the server.
- A mapping fix must be followed by `invest full-sync`. Without it, items that were not understood
  before stay raw, without a row, unless they are on the newest pages.
- An import rule must be changed in both languages while the CLI exists; the shared fixtures make
  a forgotten side fail.
- A change of the CLI store's schema version needs a change in the migration.
- Revisit when the gains report moves to the server (it then uses `invest_manual_splits`), or when
  the investments domain is designed (TREK-52).
