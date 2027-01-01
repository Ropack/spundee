# spundee_records

Local store for transactions entered through Claude chat sessions
([ADR-0011](../../docs/decisions/0011-entry-record-store.md)). It records each Spendee
transaction created by the ledger CLI together with what Spendee cannot hold: the payment source,
the joint flag, receipt attachments, and the Spendee and batch ids. Pure Dart, no Flutter.

- `lib/spundee_records.dart`: models (`EntryRecord`, `PaymentSource`, `Attachment`,
  `EntryAttachment`), the `RecordStore` interface, the joint rule (`isJointEntry`), record ids
  (`newRecordId`) and `MemoryRecordStore` for tests. No `dart:io` or FFI (checked by
  `test/pure_core_test.dart`), so the app and a hosted server can use it.
  Also the attachment rules: `AttachmentType` (accepted types, detected from content),
  `maxAttachmentBytes`, `AttachmentErrors`, the `AttachmentFiles` interface and
  `importAttachment`.
- `lib/sqlite.dart`: `SqliteRecordStore` on [`package:sqlite3`](https://pub.dev/packages/sqlite3)
  with plain SQL, the schema and its migrations, `RecordsLocation`, and
  `DirectoryAttachmentFiles` (the attachment folder on disk).

Tests: `dart test` in this folder (CI runs it). The same contract suite
(`test/store_contract.dart`) runs against the memory store, an in-memory SQLite database and a
temporary SQLite file. Tests use made-up data only.

## Location

| What | Path |
|---|---|
| Database | `<home>\records\entries.db` |
| Attachments | `<home>\records\attachments\<first 2 hex>\<sha256>.<ext>` |

`<home>` is `SPUNDEE_LEDGER_HOME` when set, otherwise `%APPDATA%\spundee` (`~/.config/spundee`
without `APPDATA`): the same home as the ledger CLI's stored login and batch journal. Use
`RecordsLocation.fromEnvironment()`. Nothing in this folder is ever written to the repository.

## Schema

Tables `entries`, `payment_sources`, `attachments` and `entry_attachments` as listed in ADR-0011,
with the payment source columns `currency` and `walletDefault` of ADR-0018 (version 2) and, in
version 3 (`lib/src/schema.dart`, ADR-0019):

- entry type `transfer` (ADR-0017): one record per transfer, keyed by the source leg
  (`spendeeWalletId`, `spendeeTransactionId`), with `transferWalletId`, `transferTransactionId`
  and `transferWalletName` for the target leg, a positive `amount`, no category, payee, joint
  override or original currency, and never joint;
- the ADR-0018 entry fields `originalCurrency`, `originalAmount`, `exchangeRate` (all three or
  none; `exchangeRate` is decimal text) and `paidAmount` plus `settlementSourceId` (both or
  none, expenses only, larger in absolute value than `amount`). Minor units of a foreign
  currency follow ISO 4217 (`currencyMinorDigits`).

Rules:

- `TEXT` and `INTEGER` column types only, so the schema can move to another SQL database.
- Every table has `id` (client UUID v4), `createdAt`, `updatedAt` and `deletedAt` (soft delete).
- Timestamps are UTC ISO-8601 text with microseconds, fixed width
  (`2030-01-01T08:00:00.000000Z`), so text order is time order.
- Money is a signed integer in minor units of `currency` (haléře for CZK); expenses are negative.
- `date` is `YYYY-MM-DD`, `time` is `HH:mm` (Europe/Prague), as in the ledger contract.
- Booleans are `0`/`1`; `jointOverride` is `NULL` when not set.
- Partial unique indexes: one active payment source per nickname, one active wallet default per
  Spendee wallet (`wallet_default_taken`), one live entry per Spendee
  transaction id (a transfer's target leg counts too), one live link per entry and attachment. `attachments.sha256` is unique.

The schema version is `PRAGMA user_version`. `SqliteRecordStore.open` runs the missing steps of
`schemaMigrations` (one transaction per step) and refuses a file from a newer version with
`schema_too_new`. To change the schema, append a step; never edit a released one. Steps run
with foreign key enforcement off, so a step can rebuild a table (version 3 rebuilds `entries`,
because SQLite cannot change a `CHECK` in place); each step must pass
`PRAGMA foreign_key_check` before it commits.

## Store rules

- New records bring their own id and UTC timestamps; updates keep `id` and `createdAt` and set
  `updatedAt` from the store clock. Only the editable entry fields change on update: status,
  time, payee, note, name snapshots, payment source, joint override and `deletedAt`; the
  transfer and ADR-0018 fields are set when the entry is added.
- `addEntries` stores a whole batch or nothing.
- `setBatchStatus(batch, from: {...}, to: ...)` changes only live entries whose status is in
  `from`, because a retry may reuse a failed batch id (ADR-0009) and the old `failed` entries
  stay live. The ledger uses `{pending} -> committed`, `{pending} -> failed` and
  `{committed} -> undone` with `softDelete: true` (undo).
- A payment source cannot fund itself or be part of a funding cycle.
- `updateEntry` checks the payment source only when it changes, so an entry whose source was
  deleted later can still be edited.
- An entry is joint when `jointOverride` is `true`, or when it is empty and its payment source is
  joint.
- Errors are `RecordStoreException` with a stable `code` (`RecordStoreErrors`): `invalid_record`,
  `not_found`, `duplicate_id`, `nickname_taken`, `duplicate_transaction`,
  `duplicate_attachment`, `schema_too_new`, `store_open_failed`. SQLite errors are mapped too:
  `store_busy` (another process holds the lock past the 5 s busy timeout), `constraint_failed`
  (a database constraint caught a race the store's own checks could not see) and
  `storage_failed` (anything else).
- Migrations read the schema version inside the write transaction, so two processes opening a
  new database at the same time do not run a step twice.

## Attachments

Receipt photos and PDFs (ADR-0011, Receipt photos). The attachment record (`attachments`) holds
`sha256`, `mediaType`, `sizeBytes` and `originalName`; the file lives in the attachment folder,
named by its hash, so the same content is stored once and can be linked to several entries
(`entry_attachments`).

- Accepted: JPEG, PNG, HEIC, WebP and PDF, at most `maxAttachmentBytes` (20 MB).
  `AttachmentType.detect` reads the type from the first bytes (file signature, or the `ftyp`
  brands for HEIC); the extension of the source is not trusted. The stored file gets the
  extension of the detected type.
- `DirectoryAttachmentFiles.copyIn(path)` reads the source once (size checked before reading),
  checks it, hashes it and writes it through a temporary file and a rename. A stored file with
  the same content is kept: the stored file's own SHA-256 is checked (size first, as a quick
  test), so a damaged or truncated copy is replaced. `inspect(path)`
  does the same checks without writing (dry runs).
- Source paths are never stored: Claude Code's upload paths are transient. Only the file name
  is kept, as `originalName`.
- `importAttachment(store, files, path)` copies the file and returns the attachment record for
  its content, the existing one or a new one. It does not link; call `linkAttachment`. The
  ledger's `record attach` and, with TREK-87, `create` use it.
- Errors are `RecordStoreException` with an `AttachmentErrors` code: `attachment_not_found`,
  `attachment_too_large`, `attachment_type_unsupported` (also an empty file),
  `attachment_read_failed`, `attachment_write_failed`.
- Unlinking keeps the file; nothing removes unused files yet. The backup
  ([ledger README](../spundee_ledger/README.md#backup)) copies every attachment the database
  lists, through `snapshotDatabase` and `inspectDatabase` (`lib/src/database_backup.dart`).

## Native SQLite in a compiled program

`package:sqlite3` 3.x ships SQLite through a Dart build hook (native assets). Checked on Windows
on 2026-12-02 (Dart 3.14.0, sqlite3 3.9.2) with `example/sqlite_check.dart`, which writes and
reads one made-up record:

- `dart compile exe` (what `tool/ledger-build.ps1` used before TREK-84) builds the exe, but it **fails at
  run time**: `Couldn't resolve native function 'sqlite3_initialize' ... No available native
  assets`. A `sqlite3.dll` next to the exe does not help, because the library is looked up as a
  native asset, not by file name.
- `dart build cli` **works**: it runs the build hook and writes a bundle with
  `bin\<name>.exe` and `lib\sqlite3.dll` (SQLite 3.54.1). The exe finds the library through its
  relative path, so the bundle must be kept or copied as a whole.

```powershell
cd packages/spundee_records
dart build cli -t example/sqlite_check.dart -o build/check
.\build\check\bundle\bin\sqlite_check.exe   # prints: OK: SQLite <version>, schema 1
```

So the ledger CLI, which depends on this package since TREK-84, is built with `dart build cli`
by `tool/ledger-build.ps1`, and `tool/ledger.cmd` runs the exe from the bundle
(`packages/spundee_ledger/build/cli/bundle`).
