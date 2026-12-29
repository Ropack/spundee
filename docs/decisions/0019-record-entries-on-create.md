# ADR-0019: Recording entries on create, transfer records, and repair from the journal

- **Status**: Accepted (owner, 2026-12-04)
- **Date**: 2026-12-04
- **Trekker**: TREK-87 (EPIC-12)

## Context

ADR-0011 defined the local entry record store and how the ledger CLI writes it in the same flow
as a Spendee batch (section *Service shape*). Until TREK-87 `create` wrote only to Spendee and
the batch journal (ADR-0009); the store held only the payment source registry (ADR-0018).
TREK-87 connects `create`, `undo-batch` and `delete` to the store and fills it from the journal.
Several details are not settled by the earlier records:

1. **Transfers.** ADR-0017 (TREK-99) added transfers between own wallets and proposed one record
   of a third entry type `transfer` per transfer. The ADR-0011 schema allows only `expense` and
   `income` and requires a category, which a transfer does not have.
2. **ADR-0018 entry fields** (original currency, original amount, exchange rate; paid amount and
   settlement source) need columns, input fields and validation rules.
3. **The `record` input of `create`**: its field names, what the dry run checks, and what the
   journal keeps.
4. **Failure handling** beyond ADR-0011's write order: the error code when the store fails before
   the Spendee commit, and how a failure after the commit is reported.
5. **Repair and backfill**: which journal batches become records, what happens to records the
   owner deleted (`record delete`, a soft delete that leaves Spendee as it is), and to batches
   whose outcome is still unknown.

The owner's journal holds batches from before the store existed. Some were undone, some were
written with an older journal format (no `status` field, read as `committed`).

## Related decisions

- ADR-0011 (entry record store) — implements its *Service shape*; refines the schema for
  transfers and adds the repair rules. The write order is kept as written there.
- ADR-0018 (payment sources, foreign currency, shared-expense apps) — implements its entry
  fields; adds input names and the minor units of foreign currencies.
- ADR-0017 (transfers in entry, Proposed) — implements its record store mapping; this record
  states the columns. If ADR-0017 changes, the mapping follows it.
- ADR-0009 (batch journal) — consistent with; the journal stays the source of truth for batches
  and undo, and is the input of repair and backfill. The journal format does not change.
- ADR-0005 (Spendee via Firestore) — consistent with; nothing new is written to Spendee.
- ADR-0006 (Claude chat as entry engine), ADR-0012 (account mode), ADR-0015 (preferences),
  ADR-0016 (labels) — consistent with; the preview and the explicit yes cover the record data
  too, and the account check is unchanged. The entry skill uses this in TREK-88.
- ADR-0001 to ADR-0004, ADR-0007, ADR-0008, ADR-0010, ADR-0013, ADR-0014 — unrelated.

## Options considered

### Transfer records

1. **One record of type `transfer`, keyed by the source leg (chosen, as proposed in
   ADR-0017).** `spendeeWalletId` and `spendeeTransactionId` are the source leg's; new columns
   hold the target leg. Pros: one record per transfer, like the preview and the journal; undo
   and repair match by the source leg id. Cons: a schema rebuild (SQLite cannot change a
   `CHECK` or `NOT NULL` in place).
2. **Two records, one per leg (an expense-like and an income-like record).** Pros: no new type.
   Cons: a transfer would count as spending and income in exports; the two must be kept
   together by hand.

### Failure before the Spendee commit

1. **Fail with `record_write_failed`, write nothing to Spendee, mark the journal batch `failed`
   (chosen).** Same as ADR-0011 says; the batch id can be used again.
2. **Write to Spendee anyway and repair later.** Rejected: the record data the owner gave
   (payment source, receipt) would be lost.

### Which journal batches the backfill turns into records

1. **Only batches that are `committed` and not undone (chosen).** Pros: the store holds what is
   in Spendee; nothing to clean up. Cons: the store has no history of undone batches entered
   before TREK-87 (the journal keeps it).
2. **Every batch, undone ones as deleted `undone` records.** Pros: complete history. Cons:
   clutter that no export needs.

## Decision

### Schema version 3

`entries` is rebuilt (create a new table, copy the rows, drop the old one, rename, recreate the
indexes), with foreign keys off during the migration step and a `PRAGMA foreign_key_check`
before the commit. Changes:

| Field | Meaning |
|---|---|
| `type` | `expense`, `income` or `transfer`. |
| `spendeeCategoryId`, `categoryName` | Empty for transfers, required for the other types. |
| `transferWalletId`, `transferTransactionId`, `transferWalletName` | Transfers only: the target leg's wallet, its Spendee id, and the wallet name snapshot. `spendeeWalletId` and `spendeeTransactionId` are the source leg's. |
| `originalCurrency`, `originalAmount`, `exchangeRate` | ADR-0018: all three or none. |
| `paidAmount`, `settlementSourceId` | ADR-0018: both or none. |

A transfer record has the **positive** amount, no payee, no joint override (it is never joint),
no original currency and no paid amount. A payment source is optional (for example the card used
at the ATM). Attachments are allowed. The target leg id is unique among live records, like
`spendeeTransactionId`.

Validation rules of the ADR-0018 fields: `originalCurrency` is an ISO 4217 code different from
`currency`; `originalAmount` has the sign of `amount` and is not zero; `exchangeRate` is a
positive decimal text with at most 12 decimals, kept as given. `paidAmount` is only for
expenses, has the sign of `amount` and is larger in absolute value; `settlementSourceId` names a
different source than the payment source. Minor units follow ISO 4217: 0 decimals for currencies
such as JPY or KRW, 3 for BHD, JOD, KWD, OMR and TND, 2 for the rest. The CLI does not check
that `originalAmount` times `exchangeRate` equals `amount`: the owner chose the CZK amount.

### `record` input of `create`

Every created transaction (and transfer) gets one record, also without a `record` object. The
optional object per item:

| Field | Meaning |
|---|---|
| `paymentSource` | Source id or nickname; must be active. |
| `jointOverride` | `true`, `false` or `null` (default: follows the source). Not for transfers. |
| `payee` | Text, trimmed, non-empty. Not for transfers. |
| `attachments` | File paths (Claude Code's upload or temp path), checked like `record attach`. |
| `originalCurrency`, `originalAmount`, `exchangeRate` | All three or none. `originalAmount` is positive like `amount`; the sign comes from the type. Not for transfers. |
| `paidAmount`, `settlementSource` | Both or none; expenses only. `paidAmount` is positive, in the wallet currency; `settlementSource` is an active source of kind `other`. |

The dry run checks everything (sources, files: exists, type, size) and shows the resolved record
in each preview line, so the owner sees it before the yes. The journal keeps the transactions as
before, without the `record` object: attachment source paths are transient and never kept
(ADR-0011), and the store holds the record data.

### Write order and failures

As ADR-0011: validate; journal `pending`; store records `pending`, copy and link attachments;
Spendee commit; journal `committed`; store `committed`.

- Store failure before the commit: error `record_write_failed` (`details.code` is the store's
  code), nothing is written to Spendee, the journal batch becomes `failed` and records already
  added become `failed`.
- Spendee refuses the write: the journal batch and its records become `failed`.
- `write_unknown`: both stay `pending`. When `list --batch` finds all transactions, it sets the
  journal and the records to `committed`.
- Store failure after the commit, in `undo-batch` or in `delete`: the command succeeds and adds
  `warnings: [{code: "record_update_failed", message}]`. After `create`, `undo-batch` and
  `list --batch`, `record repair` brings the store in step from the journal. `delete` does not
  change the journal, so repair cannot see it: its warning lists the Spendee ids that key the
  records (`transactions`; a transfer by its source leg) and says to run
  `record delete --transaction T` for each one that still has a live record.
- `undo-batch` sets the batch's live `pending` and `committed` records to `undone` and
  soft-deletes them; `delete` does the same for the records of the deleted transactions
  (a transfer's record is found by either leg).

### `record repair`

`ledger record repair [--batch B] [--dry-run]` reads only the journal and the store (no Spendee,
no login) and is idempotent. For every transaction or transfer of every journal batch (or of
batch `B`), matched by its Spendee id (a transfer by its source leg):

| Journal batch | No record | Live record | Only deleted records |
|---|---|---|---|
| `committed`, not undone | **create** a `committed` record without payment source (backfill) | `pending` becomes `committed` | skip |
| undone (`undoneAt` set) | skip | `pending`, `committed` or `undone` becomes `undone` and deleted | skip |
| `failed` | skip | `pending` becomes `failed` | skip |
| `pending` (outcome unknown) | skip, reported; run `list --batch B` first | unchanged, reported | skip |

Any other combination is left alone and reported as a mismatch. Records whose transaction is not
in the journal are not touched. A journal entry that cannot be read (missing field, unknown
currency) is reported and skipped. A soft-deleted record means the owner removed it on purpose,
so repair never recreates it. The result lists the actions with ids only, plus counts per action;
a dry run shows the same without writing.

The journal does not know about transactions deleted later with `ledger delete` or in the
Spendee app, so the backfill creates a `committed` record for them too. Before the owner's first
real run on an existing journal, compare the `created` actions of `record repair --dry-run` with
`list --batch B` (ids missing in Spendee) and remove the extra records afterwards with
`record delete --transaction T`. Checking Spendee from repair would need a login, which repair
avoids on purpose.

## Consequences

- Every transaction entered through Claude gets a record with what the owner said about it, in
  the same flow and under the same yes.
- The store can lag behind Spendee only after a failure that the command reports as a warning;
  `record repair` fixes it from the journal, offline.
- Older batches enter the store without payment sources; the owner can set them with
  `record update`.
- `record update` can set and clear the ADR-0018 fields with the same rules as `create`
  (TREK-101). Not yet: changing a transfer's target with `record update`, checking the rate
  against `amount`, and records of undone batches from before TREK-87. Revisit when the owner needs them, or when the hosted store (TREK-92) replaces
  the journal.
