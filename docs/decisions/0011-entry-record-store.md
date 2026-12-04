# ADR-0011: Local entry record store for transactions entered through Claude

- **Status**: Accepted (owner, 2026-12-02); amended by ADR-0018
- **Date**: 2026-12-02
- **Trekker**: TREK-81 (EPIC-12)

## Context

The owner enters Spendee transactions by chatting with Claude in the `entry/` workspace
(ADR-0006). Claude calls the ledger CLI (`packages/spundee_ledger`, `tool/ledger.cmd`), which
writes to Spendee over Firestore REST (ADR-0005) and records each batch in a local journal
(ADR-0009). Spendee keeps only what its own app writes: no extra fields are allowed (ADR-0009),
there is no payee field, and the owner's main wallet only tells cash from card.

The owner wants every transaction entered through Claude to be recorded also in a store that
Spundee owns, with the details Spendee cannot hold. The store runs on the owner's PC first and
moves to a hosted backend later (TREK-13, TREK-71). The data feeds Excel exports and the joint
expenses data (EPIC-6, TREK-31).

### What the owner decided (2026-12-02, in the TREK-81 session)

- **Extra fields from the start**: the payment source (which bank account, card or cash really
  paid), the receipt photo, and whether the expense is a joint expense. Spendee ids and the batch
  id are always kept.
- **No receipt line items** for now.
- **No raw dictation text.** The chat text is not stored.
- **Joint** means paid from a joint account. An expense paid from a personal source can be marked
  joint, and the reverse. Joint expenses carry no share and no payer.

### Where Claude Code keeps images sent into a session

Checked on 2026-12-02 (Claude Code 2.1.330, desktop app on Windows) in the session transcripts:

- **Phone over Remote Control**: the image is saved as
  `%USERPROFILE%\.claude\uploads\<session id>\<id>-image.jpg` (full-size JPEG) and Claude gets a
  system note with that path. Verified with a receipt photo sent from the phone into an entry
  session on 2026-12-01.
- **Desktop app (paste or drop)**: the image is saved as
  `%TEMP%\claude\<hash>\<session id>\images\<n>.png` and Claude gets a note
  `[Image: source: <path>]`. The temp folder is cleared by a reboot or temp cleanup. Older
  desktop versions sent only the image itself, without a file path.
- The image bytes are also in the session transcript (`.jsonl`), but that format is internal
  and undocumented.
- With the Claude mobile or web app and a remote MCP connector (ADR-0006 phase 2) there is no
  file at all: the model sees the image but has nothing to hand over.

Both file locations are internal to Claude Code and transient, so they can be used only as the
source of an immediate copy.

## Related decisions

- ADR-0002 (product scope) — consistent with; the store keeps data the future Spundee model needs
  (external ids, wallet membership) without designing that model.
- ADR-0005 (Spendee via Firestore) — consistent with; nothing extra is written to Spendee.
- ADR-0006 (Claude chat as entry engine) — refines; the entry flow also records metadata, under
  the same preview-and-yes rule. Phase 2 (remote MCP connector) and phase 3 (Spundee as target)
  keep working, see Consequences.
- ADR-0009 (ledger batch journal) — consistent with; the journal stays the source of truth for
  undo, the store links to batches by batch id.
- ADR-0010 (Google sign-in, open PR #13) — consistent with; one stored login can switch
  between accounts, which is why every entry records the Spendee account (`spendeeUserId`).
- ADR-0001, ADR-0003, ADR-0004 — unrelated (process, sessions, Flutter version). ADR-0007 and
  ADR-0008 (open PRs #8 and #9, process) — unrelated.
- Not decided yet: the backend (TREK-13) and the core data model (TREK-16). This record must not
  constrain them; it says how the data moves there.

## Options considered

### Store and journal

1. **Separate store next to the ADR-0009 journal (chosen).** Pros: the tested write and undo path
   stays as it is; the store can fail without risking Spendee writes. Cons: two local places that
   must agree; a repair command is needed.
2. **The store replaces the journal.** Pros: one source of truth. Cons: rewrites the just-shipped
   create and undo path (TREK-69) and its failure handling for a gain that matters only once both
   move to a server; better done then (TREK-92).

### Storage

1. **SQLite file through `package:sqlite3`, plain SQL, in a new pure-Dart package (chosen).**
   Pros: one file, transactions, easy consistent backup (`VACUUM INTO`); no code generation;
   plain SQL with portable types moves to any hosted SQL database. Cons: a native SQLite library
   must ship with the compiled CLI.
2. **drift** (the app's proposed local DB). Pros: same library as the app. Cons: code generation
   and more machinery for a few tables that live on the PC only until the hosted backend; the
   app will import the data (TREK-72), not share these tables.
3. **JSON files like the journal.** Pros: no dependency. Cons: no queries for exports, no
   transactions, hard to keep consistent.

### Service shape

1. **New commands in the existing ledger CLI (chosen).** Pros: same JSON contract, permission
   model and wrapper the entry skill already uses; metadata can be validated in the same dry
   run and written in the same flow as the Spendee batch. Cons: the PC must be on (true for all
   of phase 1 anyway).
2. **Local HTTP service.** Pros: closer to a later hosted API. Cons: a process to keep running,
   a port, local authentication; the only client in phase 1 is Claude Code on the same PC. The
   hosted shape is decided with TREK-13 and TREK-71, not here.

### Getting the receipt photo into the store

1. **Copy from the path Claude Code reports (chosen for phase 1).** Pros: works today for both the
   phone and the desktop. Cons: relies on Claude Code internals; the source can disappear, so the
   copy must happen during the entry session.
2. **Read the image from the session transcript.** Pros: works also when no path is reported.
   Cons: undocumented format; Claude would have to read its own transcript. Rejected.
3. **Owner saves photos to a folder (for example a phone folder synced to the PC).** Pros: no
   Claude Code internals. Cons: an extra manual step for every receipt. Kept as the fallback.

## Decision

### Data model

One **entry record** per Spendee transaction created through the ledger CLI. A receipt split into
several transactions gives several records that share the same attachment. All tables follow the
sync-ready rules of `docs/ARCHITECTURE.md`: client-generated UUID `id`, UTC `createdAt` and
`updatedAt`, nullable `deletedAt` (soft delete). Money is a signed integer in minor units of `currency` (haléře for CZK). Dates and
times are stored as ISO text (`YYYY-MM-DD`, `HH:mm`, Europe/Prague, as in the ledger contract).

**entries**

| Field | Meaning |
|---|---|
| `id`, `createdAt`, `updatedAt`, `deletedAt` | Sync-ready columns. |
| `status` | `pending` (written before the Spendee commit), `committed`, `failed`, `undone`. |
| `spendeeUserId` | Spendee account the transaction was written to (as in the journal). |
| `batchId` | Ledger batch (ADR-0009 journal). |
| `spendeeWalletId`, `spendeeTransactionId` | Spendee ids; both are known before the commit (the CLI generates transaction ids), so they are stored with the `pending` record. |
| `type` | `expense` or `income`. |
| `amount` | Signed integer in minor units (negative for expenses, as in Spendee). |
| `currency` | `CZK` for now. |
| `date`, `time` | As written to Spendee. |
| `payee` | Optional, separate from the note (Spendee has no payee field). |
| `note` | As written to Spendee. |
| `spendeeCategoryId`, `categoryName`, `walletName` | Category id plus name snapshots, so exports read well even if names change in Spendee. |
| `paymentSourceId` | Optional link to a payment source; unknown for backfilled or unclear records. |
| `jointOverride` | Optional boolean. Empty: joint follows the payment source. `true`: a joint expense paid from a personal source. `false`: a personal expense paid from the joint account. |

**payment_sources**

| Field | Meaning |
|---|---|
| `id`, `createdAt`, `updatedAt`, `deletedAt` | Sync-ready columns. |
| `nickname` | Short name chosen by the owner, unique among active sources. |
| `kind` | `bank_account`, `card`, `cash` or `other`. |
| `fundingSourceId` | Optional: the bank account a card draws from. |
| `joint` | Whether the source belongs to the joint account (a joint account, or a card drawing from it). |
| `spendeeWalletId` | The Spendee wallet this source is recorded in; used to propose a default. |
| `retiredAt` | Set when the source is no longer used; old records keep their link. |

No account numbers, card numbers or bank names are needed; a nickname is enough.

**attachments** (`id`, `sha256` unique, `mediaType`, `sizeBytes`, `originalName`, sync columns)
and **entry_attachments** (`entryId`, `attachmentId`, sync columns). The file itself lives in the
attachment folder, named by its SHA-256 hash, so the same photo is stored once.

An entry is **joint** when `jointOverride` is set to `true`, or when it is empty and the payment
source is `joint`. Joint expenses carry no share, percentage or payer.

Not stored, by the owner's decision: the dictation or chat text, receipt line items, and the payer of
a joint-account payment. They can be added later with a schema migration.

The schema version is kept in SQLite `PRAGMA user_version`; migrations run in code on open.

### Storage and location

- New pure-Dart package `packages/spundee_records`: models and a store interface without
  `dart:io` or FFI (so the app and a hosted server can use them), plus a SQLite implementation on
  `package:sqlite3` and an in-memory one for tests. Plain SQL with `TEXT` and `INTEGER` types
  only, so the schema can move to another SQL database.
- Database `%APPDATA%\spundee\records\entries.db`, attachments in
  `%APPDATA%\spundee\records\attachments\<first 2 hex>\<sha256>.<ext>`. `SPUNDEE_LEDGER_HOME`
  overrides `%APPDATA%\spundee` for both, as for the token and the journal.
- Backup (TREK-91): a consistent snapshot with `VACUUM INTO` plus a copy of new attachment files
  to a folder the owner chooses, with rotation and a tested restore.

### Service shape

The ledger CLI gets the store; there is no local HTTP service in phase 1.

- `create` accepts an optional `record` object per transaction (payment source, joint override,
  payee, attachment file paths). The dry run validates it too (payment source exists and is
  active, files exist, allowed type and size), and the preview shows it.
- Write order in `create`: validate everything; journal `pending` (ADR-0009); store records
  `pending` and copy the attachments; Spendee commit; journal `committed`; store records
  `committed`. If the store cannot be written before the commit, nothing is
  written to Spendee (like `journal_write_failed`). If only the final store update fails after a
  successful commit, the command still reports success with a warning, and a repair command
  brings the records in step from the journal.
- `undo-batch` and `delete` mark the matching records `undone` and soft-delete them.
- New commands with the same JSON contract and error style: payment sources (list, add, update,
  retire), records (list, show, update, attach, detach), repair and one-off backfill from the
  journal, and export (TREK-89). Read-only commands may run without a permission prompt in the
  entry workspace; writes keep the prompt and the explicit yes in chat.
- A remote MCP server (TREK-71) later calls the same package against the hosted database
  instead of shelling out to the CLI.

### Receipt photos

- The entry skill passes the file path Claude Code reports for the image (Remote Control:
  `.claude\uploads\...`, desktop: `%TEMP%\claude\...\images\...`) to `create` or `record attach`.
  The CLI copies the file into the attachment folder at once and never keeps the source path.
- Accepted: JPEG, PNG, HEIC, WebP and PDF, up to 20 MB per file.
- If no path is reported, Claude says so, and the owner either sends the photo again from the
  phone (Remote Control always saves a file) or attaches it later from the desktop with
  `record attach`. Claude never reads session transcripts to get an image.
- For phase 2 (remote MCP connector, no files) the hosted store needs its own upload path, for
  example a short-lived upload link the owner opens on the phone. Decided in TREK-92 with TREK-13
  and TREK-71.

### Moving to the hosted backend and to Spundee

- Hosted backend (TREK-92): the schema already uses client UUIDs, UTC timestamps and soft
  deletes, so records are copied as they are; attachments move to object storage keyed by their
  hash. A migration script compares counts, amount totals and attachment hashes, then the PC store
  becomes read-only. The batch journal can merge into the hosted database at the same time.
- Spundee core model (TREK-16, TREK-72): an entry record maps to a Spundee transaction with an
  external Spendee id; a payment source maps to a Spundee wallet (bank account, card or cash);
  `joint` maps to a shared wallet with members (ADR-0002 wallet membership); attachments map to
  transaction attachments. TREK-16 stays free to design these; TREK-72 imports the store.

### Privacy

The database and attachments live only under `%APPDATA%\spundee` (or `SPUNDEE_LEDGER_HOME`),
never in the repository. Tests and fixtures use made-up data only. Nicknames, receipts and amounts
are not written to Trekker, logs or git. CLI output shows attachment paths and hashes, never file
contents.

## Consequences

- Nothing the owner chooses to record is lost, and Spendee stays exactly as if entered by hand.
- The ledger CLI depends on a native SQLite library; TREK-83 verifies that the compiled
  `ledger.exe` finds it (bundled by the package's build hook, or a DLL next to the exe).
- Two local stores (journal and records) must stay in step; the repair command and the backfill
  handle drift. Both live in `%APPDATA%\spundee` and are covered by one backup.
- Receipt photos depend on Claude Code saving images to disk, which is internal behaviour. If a
  Claude Code update changes it, the fallback is to attach the photo later from the desktop.
- Joint expenses for the joint-expenses data (TREK-90) come from the payment source plus the
  override, with no share calculation.
- Revisit when: the owner wants line items, dictation text or the payer of joint-account payments
  (for example from a bank API); the store moves to the hosted backend (TREK-92); or Spundee
  becomes the ledger target (TREK-72).

Follow-up tasks (EPIC-12): TREK-82 (owner: payment sources), TREK-83 (store core), TREK-84
(record and payment source commands), TREK-85 (attachments), TREK-86 (payment source registry),
TREK-87 (create, undo and backfill integration), TREK-88 (entry skill), TREK-89 (export), TREK-90
(joint-expenses data), TREK-91 (backup), TREK-92 (hosted store and migration).
