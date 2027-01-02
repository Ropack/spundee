# spundee_ledger

Ledger tools for Claude chat entry sessions ([ADR-0006](../../docs/decisions/0006-claude-chat-as-entry-engine.md)):
a `LedgerAdapter` interface, its Spendee implementation over Firestore REST
([ADR-0005](../../docs/decisions/0005-spendee-integration-via-firestore.md),
[research](../../docs/research/spendee-api.md)) and the `ledger` CLI. Pure Dart, no Flutter.

- `lib/spundee_ledger.dart`: interface, models, Spendee client. No `dart:io`, so the app (TREK-72)
  and a remote MCP server (TREK-71) can use it.
- `lib/cli.dart`: the CLI and its file-based token store and batch journal (`dart:io`). The
  `record` commands use the entry record store of
  [`spundee_records`](../spundee_records/README.md) (ADR-0011).
- `bin/ledger.dart`: entry point.

Tests: `dart test` in this folder (CI runs it). They use recorded Firestore responses in
`test/fixtures`; nothing talks to Spendee.

## Running it

Call the wrapper [`tool/ledger.cmd`](../../tool/ledger.cmd) from anywhere, for example from the
`entry/` workspace:

```bat
..\tool\ledger.cmd wallets
```

The wrapper builds a native bundle with `dart build cli` (`build/cli/bundle/bin/ledger.exe` plus
`build/cli/bundle/lib/sqlite3.dll`, gitignored) when the sources of this package or of
`spundee_records` changed (messages on stderr) and runs it (about 0.4 s per call). Every build
starts with `dart pub get`, so a missing or stale package configuration needs no manual step.
`dart compile exe` is not used: an exe built with it cannot load SQLite
([spundee_records README](../spundee_records/README.md#native-sqlite-in-a-compiled-program)). Callers need to
know only the wrapper path and this contract.

## Command contract

Every call prints **exactly one line of JSON on stdout**, also for unexpected failures (code
`internal`). Non-ASCII characters are escaped as `\u` plus four hex digits (`ě` becomes
`\u011b`), so the output is safe in any console code page. Exit code `0` = success, `1` = error,
`2` = usage error.

```json
{"ok": true, ...command result...}
{"ok": false, "error": {"code": "unknown_category", "message": "...", "details": ...}}
```

Add `--pretty` to any command for indented output. `help` prints the usage text.

Dates are `YYYY-MM-DD` and times `HH:mm` in **Europe/Prague**. Wallets and categories can be
given by **id or by name** (case-insensitive, must be unique; only active categories).

| Command | Result |
|---|---|
| `login [--email E]` | **Owner only**, in a terminal. Signs in with email and password, stores the refresh token. `account`, `tokenStore`, `replacedPreviousLogin` |
| `login --google` | **Owner only**, in a terminal. Google accounts: stores the pasted refresh token of a web session (see [Google accounts](#google-accounts)). Same result as `login`. |
| `logout` | Forgets the stored login. |
| `whoami` | `account: {userId, email, signInProvider}`, `tokenStore`. `signInProvider` is `password` or `google.com`. `confirmation: {mode, confirmedAt}`, or `null` when `create` would refuse this account (see [Confirmed account](#confirmed-account)). |
| `confirm-account --user-id U --mode test\|real` | `confirmed: {userId, email, mode, confirmedAt}`. Remembers that the owner confirmed writing to the signed-in account. |
| `wallets` | `wallets: [{id, name, currency, type, status, writable}]` |
| `categories [--all]` | `categories: [{id, name, type: expense\|income, state, color, image}]`; active only unless `--all` |
| `labels` | `labels: [{id, name}]`, sorted by name. Spendee calls tags labels. |
| `list --from D --to D [--wallet W]` | `transactions: [Transaction]`, both days inclusive, sorted by time |
| `list --batch B` | Current state of a created batch: `status`, `undoneAt` (if undone), `transactions` that still exist, `missing` refs |
| `batches [--limit N]` | Recent batches from the journal (default 20, newest first), each with `status` |
| `create --file F [--wallet W] [--batch B] [--new-label L ...] [--dry-run]` | `batch`, `transactions: [Transaction \| Transfer]` (with `record` when the input had one), `newLabels: [name]` (only when labels are created), `warnings` (see [Recording entries](#recording-entries)), see [Labels](#labels) and [Transfers](#transfers) |
| `delete --wallet W --id T [--id T2 ...] [--dry-run]` | `deleted: [{wallet, id}]`; all ids must exist and be safe to delete. Label links go too. A transfer leg takes its other leg along: `otherTransferLegs: [Transaction]` lists the added legs. `recordsUndone`, `warnings` (not in a dry run). |
| `undo-batch --batch B [--dry-run]` | `deleted: [Transaction]` (both legs of each transfer), `alreadyGone: [{wallet, id}]`. Label links go too; labels stay. `recordsUndone`, `warnings` (not in a dry run). |
| `record list --from D --to D [filters]` | Entry records in a date range, see [Entry records](#entry-records) |
| `record list --batch B [filters]` | Entry records of one batch |
| `record show --id R`, `record show --transaction T` | `record: Record` with `attachments` |
| `record update --id R [changes] [--dry-run]` (or `--transaction T`) | `before: Record`, `record: Record` |
| `record delete --id R [--dry-run]` (or `--transaction T`) | `deleted: Record` (soft delete; Spendee is not touched) |
| `record attach --id R --file F [--file F2 ...] [--dry-run]` (or `--transaction T`) | `record`, `transaction`, `attached: [Attachment]`, see [Receipt attachments](#receipt-attachments) |
| `record detach --id R --attachment A [--dry-run]` (or `--transaction T`) | `record`, `transaction`, `detached: Attachment` |
| `record repair [--batch B] [--dry-run]` | `counts`, `actions`: brings the records in step with the journal and backfills committed batches, see [Recording entries](#recording-entries) |
| `source list [--all] [--wallet W]` | Payment sources and wallet defaults, see [Payment sources](#payment-sources) |
| `source add --nickname N --kind K [options] [--dry-run]` | `source: Source`, `previousDefault` when the wallet default moved |
| `source update --source S [changes] [--dry-run]` | `before: Source`, `source: Source`, `previousDefault` when the wallet default moved |
| `source retire --source S [--dry-run]` | `source: Source` |
| `backup run --to DIR` | `snapshot`, `database` (row counts), `batches`, `attachments: {total, copied}`, `removedSnapshots`, see [Backup](#backup) |
| `backup restore --from DIR --into HOME [--dry-run]` | `snapshot`, `into`, `createdAt`, `database`, `batches`, `attachments`, `warnings` |

**Transaction** (output):

```json
{"id": "8bfc...", "wallet": "f40c...", "walletName": "Peněženka", "type": "regular",
 "category": "052e...", "categoryName": "Food & Drink", "amount": "-123.5", "currency": "CZK",
 "date": "2026-11-30", "time": "18:30", "madeAt": "2026-11-30T17:30:00.000Z", "note": "Oběd"}
```

`amount` is a decimal string in the wallet currency, negative for expenses. `type` is `regular`
or `transfer` (transfers have no category). `note` is left out when empty. Dry runs have no `id`.
`create` adds `labels: [name]` to transactions that have labels (`list` does not read labels).
A transfer leg (in `list`, `list --batch`, `undo-batch` and `otherTransferLegs`) adds
`transfer: {direction: out|in, otherWallet, otherWalletName, otherId}`; `create` shows a
transfer as one **Transfer** entry instead, see [Transfers](#transfers).

### create input

`--file path` reads a UTF-8 JSON file, `--file -` reads stdin. Prefer a file: Windows consoles
can mangle non-ASCII text on stdin. Accepted shapes:

```json
{"wallet": "Peněženka", "transactions": [
  {"category": "Food & Drink", "amount": 123.5, "date": "2026-11-30", "time": "18:30", "note": "Oběd"},
  {"category": "Salary", "amount": "25000", "date": "2026-11-30"}
]}
```

or a JSON array of transactions, or a single transaction object. Fields per transaction:

| Field | Required | Meaning |
|---|---|---|
| `category` | yes | Category id or name (active). Its type decides the sign. |
| `amount` | yes | **Positive** number or string, at most 2 decimals, in the wallet currency (`"150,50"` is accepted). |
| `date` | yes | `YYYY-MM-DD` |
| `time` | no | `HH:mm`; default `12:00` |
| `note` | no | Text; leading/trailing spaces are trimmed |
| `wallet` | no* | Wallet id or name; *required unless given at the top level or with `--wallet` |
| `labels` | no | Array of label ids or names, see [Labels](#labels) |
| `type` | no | `regular` (default) or `transfer`, see [Transfers](#transfers) |
| `record` | no | What Spendee cannot hold (payment source, payee, receipts, ...), see [Recording entries](#recording-entries) |

Unknown fields are an error (Spendee has no payee field: put the payee in `note`, and in `record.payee` for the record store). All items are
validated first (including the wallet currency's exchange rate, also in a dry run); if any is
invalid, nothing is written and `error.details` lists `[{index, code, message}]` for every
invalid item. A valid batch is written in **one atomic
commit** (at most 400 transactions; a transfer counts as two). Bank wallets
(`writable: false`) are refused. Foreign currency amounts and recurring transactions are not
supported yet.

### Transfers

A transfer moves money between two wallets of the account (for example a cash withdrawal from
an account wallet to the cash wallet). In the input it is an item with `"type": "transfer"`,
in the same list as regular transactions:

```json
{"type": "transfer", "from": "Účet", "to": "Peněženka", "amount": 2000, "date": "2026-12-04",
 "time": "10:15", "note": "Bankomat"}
```

| Field | Required | Meaning |
|---|---|---|
| `type` | yes | `transfer` |
| `from`, `to` | yes | Wallet ids or names; two different writable wallets with the **same currency** (otherwise `invalid_transfer`, `wallet_read_only` or `currency_mismatch`) |
| `amount` | yes | Positive; it leaves `from` and arrives in `to` |
| `date`, `time`, `note` | | As for transactions |
| `record` | no | See [Recording entries](#recording-entries); a transfer record has only `paymentSource` and `attachments` |

A transfer has no category and no labels (the web app does not attach labels to transfers);
`category`, `labels` and `wallet` are refused. `create` writes two documents, one leg per
wallet, in the batch's single commit (the web app's shape, see
[ADR-0017](../../docs/decisions/0017-transfers-in-entry.md)): `type: transfer`, amount
`-X` in `from` and `X` in `to`, each with `linkedTransactionPath` naming the other leg. The
output and the journal show the transfer as **one** entry:

```json
{"type": "transfer", "from": {"id": "1c2d...", "wallet": "f40c...", "walletName": "Účet"},
 "to": {"id": "9a8b...", "wallet": "77e1...", "walletName": "Peněženka"}, "amount": "2000",
 "currency": "CZK", "date": "2026-12-04", "time": "10:15", "madeAt": "2026-12-04T09:15:00.000Z",
 "note": "Bankomat"}
```

`delete` and `undo-batch` delete both legs together. A leg whose other leg is missing or does not
link back is refused with `unpaired_transfer` (delete it in the Spendee app).

### Recording entries

Every transaction and transfer that `create` writes also gets one **entry record** in the local
record store ([ADR-0011](../../docs/decisions/0011-entry-record-store.md),
[ADR-0019](../../docs/decisions/0019-record-entries-on-create.md)), with or without a `record`
object in the input. The optional `record` object per item:

| Field | Meaning |
|---|---|
| `paymentSource` | Payment source id or nickname (see [Payment sources](#payment-sources)); must be active (`payment_source_inactive`). |
| `jointOverride` | `true`, `false` or `null` (default: joint follows the source). Not for transfers. |
| `payee` | Non-empty text, trimmed. Not for transfers. |
| `attachments` | Array of file paths (receipt photos or PDFs), checked and copied like `record attach`. |
| `originalCurrency`, `originalAmount`, `exchangeRate` | All three or none (else `missing_field`). The currency the owner really paid in (ISO 4217, not the wallet's), the **positive** amount in it (the sign comes from the type; decimals follow ISO 4217: none for JPY, three for KWD), and the rate used, CZK per unit, kept as decimal text (`"25,12"` becomes `"25.12"`). `amount` stays what Spendee gets. Not for transfers. |
| `paidAmount`, `settlementSource` | Both or none; expenses only. What the payment source really paid (positive, wallet currency, larger than `amount`, which is the owner's share), and the active source of kind `other` (a shared-expense app) that holds the difference (else `invalid_settlement_source`). |

```json
{"wallet": "Peněženka", "category": "Food & Drink", "amount": 370.35, "date": "2030-11-30",
 "record": {"paymentSource": "test-card", "payee": "Example Shop",
            "attachments": ["C:\\Users\\me\\.claude\\uploads\\abc\\1-image.jpg"],
            "originalCurrency": "EUR", "originalAmount": 14.74, "exchangeRate": "25.125",
            "paidAmount": 740.70, "settlementSource": "test-app"}}
```

The dry run checks the record data too and shows it as `record` in each preview line that had
one: `paymentSource: {id, nickname, kind}`, `jointOverride`, `joint`, `payee`,
`attachments: [{sha256, mediaType, sizeBytes, originalName, path}]` (`path` is where the copy
will be stored; the source path is never kept), `original: {currency, amount, exchangeRate}`,
`paidAmount`, `settlementSource: {id, nickname}`. Invalid record data fails like invalid
transactions: `invalid_input` with `details: [{index, code, message}]`; store rule violations
have the code `invalid_record`. The journal keeps the transactions without the `record` object.

Write order: journal `pending`, records `pending` (and attachments copied), Spendee commit,
journal `committed`, records `committed`.

- If the records cannot be written before the commit, `create` fails with
  **`record_write_failed`** (`details: {batch, code}` with the store's code): nothing was
  written to Spendee and the batch is `failed`, so its id can be used again.
- If Spendee refuses the write, the records become `failed` with the batch. After
  `write_unknown` they stay `pending` until `list --batch` confirms the batch.
- If the store fails **after** a successful Spendee change (`create`, `undo-batch`, `delete`,
  `list --batch`), the command still succeeds and adds
  `warnings: [{code: "record_update_failed", message}]`. After `create`, `undo-batch` and
  `list --batch`, run `record repair`: the journal knows the change. `delete` does not touch the
  journal, so repair cannot fix it there: the warning also has `transactions` (the Spendee ids
  that key the records; a transfer by its source leg) and the message says to run
  `record delete --transaction T` for each of them that still has a live record.
- `undo-batch` sets the batch's `pending` and `committed` records to `undone` and soft-deletes
  them; `delete` does the same for the records of the deleted transactions (a transfer's record
  goes with either leg). `recordsUndone` says how many records changed.

**`record repair [--batch B] [--dry-run]`** reads only the journal and the store (no Spendee, no
login) and is safe to repeat. For each transaction of each journal batch (or of `B`), matched by
its Spendee id (a transfer by its `from` leg):

| Journal batch | No record | Live record | Only deleted records |
|---|---|---|---|
| `committed`, not undone | `created`: a `committed` record without payment source (backfill) | `pending` becomes `committed` | `skipped_deleted` |
| undone | `unchanged` | `pending`, `committed` or `undone` becomes `undone` and deleted | `skipped_deleted` |
| `failed` | `unchanged` | `pending` becomes `failed` | `skipped_deleted` |
| `pending` | `skipped_pending` (run `list --batch B` first) | `skipped_pending` | `skipped_deleted` |

Other combinations are reported as `mismatch` and left alone; a journal entry that cannot be read
is `invalid`. A record the owner deleted with `record delete` is never recreated. Result:
`batches` (how many were read), `counts: {created, committed, failed, undone, unchanged,
skipped_deleted, skipped_pending, mismatch, invalid}` and `actions: [{batch, transaction,
action, record}]` (all but `unchanged`; ids only). A dry run shows the same and writes nothing.

The journal does not know about transactions deleted later with `ledger delete` or in the
Spendee app. The backfill therefore creates a `committed` record for every transaction of a
committed, not-undone batch, also for one that no longer exists in Spendee. Before the first
real run on an existing journal, compare the `created` actions of `record repair --dry-run` with
`list --batch B` of each batch (ids missing in Spendee), and after the run remove the extra
records with `record delete --transaction T`.

### Labels

Spendee calls tags **labels**. A label reference in `labels` is a label id, the exact label name,
or a case-insensitive name that matches only one label; otherwise `ambiguous_label` (use the
id) or `unknown_label`. A transaction gets each label once.

An unknown name becomes a **new label** only when it is also given with `--new-label L`
(repeatable; matched case-insensitively, spaces trimmed). Entry sessions pass it only after the
owner said yes to that new label
([ADR-0016](../../docs/decisions/0016-labels-in-entry.md)). A `--new-label` that names an
existing label uses that label; one that no transaction uses is not created. The result and the
journal record list the created labels in `newLabels`.

New labels, transactions and their label links are written in the same commit, like the web
app (at most 500 writes in all, otherwise `batch_too_large`). `delete` and `undo-batch` delete
the transactions' label links in the same commit as the transactions; they never delete a
label, also not one the batch created.

### Confirmed account

`create` writes only to an account the owner has confirmed once
([ADR-0026](../../docs/decisions/0026-confirm-account-once.md)); otherwise it fails with
`account_not_confirmed` before anything is written. A dry run works without the confirmation.
`confirm-account` refuses with `wrong_account` when `--user-id` is not the signed-in account.

One confirmation is stored, in `%APPDATA%\spundee\confirmed-account.json`; confirming another
account replaces it. It holds until then, also across a new `login` of the same account. A
missing or unreadable file means not confirmed. `mode` is only reported back by `whoami`, so the
caller can notice a change; the CLI does not know the mode of the PC. `delete`, `undo-batch` and
the local commands do not check the confirmation.

### Batches

Every `create` belongs to a batch: `--batch B` or a generated id like `b20261130-194652-1a2b`.
A batch id has letters, digits and `_.-`, at most 64 characters, does not start with `.` and has
no `..`; otherwise `invalid_batch`. Spendee does not store the batch
([ADR-0009](../../docs/decisions/0009-ledger-batch-journal.md)); the CLI records it in a local
journal, `%APPDATA%\spundee\batches\<batch>.json`.

The journal record is written **before** the write to Spendee, with a `status`:

| `status` | Meaning |
|---|---|
| `pending` | Recorded; the write has not finished or its outcome is unknown. |
| `committed` | The write succeeded. |
| `failed` | Spendee refused the write; nothing was written. The batch id may be used again. |

If `create` fails with **`write_unknown`** (network error, timeout or server error during the
write), the transactions may or may not exist. **Do not create them again.** Run
`list --batch B`: it shows which transactions exist and sets the status to `committed` when all
of them do. Remove a partial result with `undo-batch --batch B`. `error.details.batch` names the
batch.

`undo-batch` deletes the batch's transactions that still exist and is safe to repeat (`undoneAt`
keeps the time of the first undo). Batches created in another account are refused
(`wrong_account`).

### Entry records

The `record` commands read and edit the local entry record store
([ADR-0011](../../docs/decisions/0011-entry-record-store.md)): one record per Spendee transaction
created through the CLI, with what Spendee cannot hold (payment source, joint flag, payee,
attachments, batch id). They work offline: they never call Spendee and need no login. Every
result has `store`, the database path. Records of every Spendee account are listed; `account`
says which one a record belongs to. `create`, `undo-batch` and `delete` keep the records in step
(see [Recording entries](#recording-entries)).

**Record** (output):

```json
{"id": "6f1c...", "status": "committed", "account": "user-1", "batch": "b20301130-194652-1a2b",
 "wallet": "f40c...", "walletName": "Test Wallet", "transaction": "8bfc...", "type": "expense",
 "category": "052e...", "categoryName": "Food & Drink", "amount": "-123.5", "currency": "CZK",
 "date": "2030-11-30", "time": "18:30", "payee": "Example Shop", "note": "Lunch",
 "paymentSource": {"id": "0a7d...", "nickname": "test-card", "kind": "card", "joint": false,
                   "active": true},
 "jointOverride": null, "joint": false,
 "createdAt": "2030-11-30T17:46:52.000Z", "updatedAt": "2030-11-30T17:46:53.000Z"}
```

- `id` is the record id; `transaction` is the Spendee transaction id; `account` is the Spendee
  user id.
- `status` is `pending`, `committed`, `failed` or `undone` (relative to the Spendee batch).
- `type` is `expense`, `income` or `transfer`. A transfer record is keyed by its source leg
  (`wallet`, `transaction`), has a positive `amount`, no `category`, and adds
  `transfer: {wallet, walletName, transaction}` for the target leg. It is never joint.
- `amount` is a decimal string, negative for expenses (as in Transaction). `walletName` and
  `categoryName` are snapshots from entry time. `time`, `payee`, `note`, `category` and the
  snapshots are left out when empty.
- `original: {currency, amount, exchangeRate}` appears when the owner paid in another currency;
  `paidAmount` and `settlementSource` (like `paymentSource`) appear for a shared-expense payment
  ([ADR-0018](../../docs/decisions/0018-payment-source-registry.md)).
- `paymentSource` is `null` when unknown. `active` is `false` for a retired or deleted source;
  its `nickname`, `kind` and `joint` are missing if the source no longer exists in the store.
- `jointOverride` is `null` (joint follows the source), `true` or `false`. `joint` is the result:
  the override when set, otherwise the source's `joint`, otherwise `false`.
- `deletedAt` appears only on deleted records.

**Selecting one record** (`show`, `update`, `delete`, `attach`, `detach`): `--id R` (record id)
or `--transaction T` (Spendee transaction id), exactly one of them. `show` also finds deleted
records; the other commands refuse them with `record_deleted`.

**Payment sources** (`S`) are given by id or nickname (case-insensitive). Active sources are
matched first, then retired ones; deleted sources only by id. They are managed with the
[`source` commands](#payment-sources).

`record list` options:

| Option | Meaning |
|---|---|
| `--from D --to D` | Entry date range, both days inclusive. Required unless `--batch` is given; can be combined with it. |
| `--batch B` | Only records of this batch. |
| `--source S` | Only records paid from this source (retired sources allowed). |
| `--joint` | Only joint records (see `joint` above). |
| `--status X` | Only records with this status. |
| `--deleted` | Include deleted records. |

Result: `count`, `records: [Record]` (by date, time, then creation), plus the filters used.

`record show` adds `attachments: [Attachment]` (live links only, oldest first; never file
contents), see [Receipt attachments](#receipt-attachments).

`record update` changes only these fields, at least one per call:

| Option | Effect |
|---|---|
| `--source S`, `--no-source` | Set (active sources only, else `payment_source_inactive`) or clear the payment source. |
| `--joint yes`, `no`, `auto` | Set `jointOverride` to `true`, `false` or empty. |
| `--payee P`, `--no-payee` | Set (trimmed, non-empty) or clear the payee. |
| `--original-currency C --original-amount A --exchange-rate X`, `--no-original` | Set all three foreign currency fields together (missing one: `missing_field`) or clear all three. Same rules as `create`: `A` is positive and the sign follows the record's type, in the minor units of `C`; `C` differs from the wallet currency and `X` is a positive decimal (`invalid_record` otherwise). |
| `--paid-amount A --settlement-source S`, `--no-paid` | Set both shared-expense fields together or clear both. Same rules as `create`: expenses only, `A` is positive and larger than the amount, `S` is an active source of kind `other` (`invalid_settlement_source`) and differs from the payment source. |

`--dry-run` returns the changed record without saving it. Amount, date, category and the other
Spendee fields are never changed here: they mirror Spendee. A transfer record takes no payee,
no joint override, no foreign currency and no paid amount (`invalid_record` or `invalid_input`,
also in a dry run). Use the foreign currency and shared-expense options to correct backfilled
records or ones entered without them.

`record delete` soft-deletes one record (`deletedAt` is set, the status stays). It does **not**
delete the Spendee transaction; use `delete` or `undo-batch` for that.

### Payment sources

The `source` commands manage the payment source registry in the same local store
([ADR-0018](../../docs/decisions/0018-payment-source-registry.md)): the bank accounts, cards, cash
and other sources (shared-expense apps, meal voucher cards, prepaid memberships) that really
pay, each mapped to the Spendee wallet it is recorded in. Like `record`, they work offline and
never call Spendee; `--wallet W` takes a **Spendee wallet id** as listed by `wallets`. Every
result has `store`, the database path.

**Source** (output):

```json
{"id": "0a7d...", "nickname": "test-card", "kind": "card",
 "funding": {"id": "5c2e...", "nickname": "test-account"}, "joint": false,
 "wallet": "f40c...", "walletDefault": true, "currency": null, "active": true,
 "createdAt": "2030-11-30T17:46:52.000Z", "updatedAt": "2030-11-30T17:46:53.000Z"}
```

- `kind` is `bank_account`, `card`, `cash` or `other`.
- `funding` is the source a card draws from, or `null`. Cards are optional: a bank account alone
  is a valid source for its card payments; register a card only when it must be told apart. Only
  a card may have `funding`, and it must be an active `bank_account` or `other` source; a credit
  card has none.
- `joint` says whether the source belongs to the joint account (records follow it unless
  overridden).
- `wallet` is the Spendee wallet id or `null`. `walletDefault` marks the source the entry skill
  proposes for that wallet; each wallet has at most one active default.
- `currency` is an ISO 4217 code when the source holds money in another currency than its wallet
  (for example euro cash), else `null`.
- `active` is `false` for a retired source, which then also has `retiredAt`.
- Nicknames are 1 to 60 characters, unique among active sources ignoring case. A nickname with
  six or more digits in a row (spaces and dashes ignored) is refused: the registry never holds
  account or card numbers.

`source list`: active sources sorted by nickname; `--all` adds retired ones, `--wallet W` keeps
the sources of one wallet. Result: `count`, `sources: [Source]`, and
`defaults: {walletId: sourceId}` for the active wallet defaults.

`source add` options: `--nickname N` and `--kind K` (required), `--funding S`, `--joint`,
`--wallet W`, `--currency C`, `--default` (needs `--wallet`).

`source update --source S` changes only the given fields, at least one per call: `--nickname N`,
`--kind K`, `--funding S` or `--no-funding`, `--joint yes|no`, `--wallet W` or `--no-wallet`,
`--currency C` or `--no-currency`, `--default yes|no`. Retired sources cannot be changed.

Setting a wallet default (`--default` on add, `--default yes`, or moving a default source to
another wallet) replaces the wallet's previous default; the result shows it as
`previousDefault`.

`source retire --source S` sets `retiredAt` and clears the wallet default. Old records keep their
link; `record update --source` refuses a retired source. A source that active cards draw from is
refused with `payment_source_in_use` until the cards are retired or moved. To use a retired
source again, add it anew. `--dry-run` on add, update and retire shows the result and stores
nothing.

### Receipt attachments

`record attach` stores receipt photos with a record (ADR-0011, Receipt photos). `--file F` is
the path Claude Code reports for an image sent into the session (Remote Control:
`%USERPROFILE%\.claude\uploads\<session>\<id>-image.jpg`; desktop app:
`%TEMP%\claude\<hash>\<session>\images\<n>.png`). Those paths are transient, so the file is
**copied at once** into `%APPDATA%\spundee\records\attachments\<first 2 hex>\<sha256>.<ext>`
and the source path is never kept (only its file name, as `originalName`).

- Accepted: JPEG, PNG, HEIC, WebP and PDF, at most 20 MB (20 971 520 bytes) per file. The type
  is detected from the file content, not the extension; the stored file gets the extension of
  the detected type.
- Every `--file` is checked before anything is copied: one bad file fails the call, and nothing
  is stored or linked.
- The same content is stored once. Attaching a photo that is already stored reuses its
  attachment (`"attachment": "existing"`), so a receipt split into several transactions is
  linked to each record but kept once. Attaching it again to the same record changes nothing
  (`"link": "existing"`).
- If storing or linking a later file fails (for example `attachment_write_failed` or
  `store_busy`), the files before it stay attached. The error keeps the failure's code and its
  `details` are `{"failedFile": "<path>", "attached": [<attachment>, ...]}` with what was
  attached, so the call can be retried (already linked files report `"link": "existing"`).
- `--dry-run` checks the files and returns what would happen, without copying or linking; a new
  attachment has `"id": null` there.

**Attachment** (output):

```json
{"id": "3e0b...", "sha256": "ab12...ef", "mediaType": "image/jpeg", "sizeBytes": 3404417,
 "originalName": "a1b2c3d4-image.jpg",
 "path": "C:\\Users\\...\\spundee\\records\\attachments\\ab\\ab12...ef.jpg",
 "attachment": "new", "link": "new"}
```

`attachment` and `link` appear only in `attach` results. `path` is the stored copy. Output never
contains file contents.

`record detach --attachment A` removes the link between the record and one attachment, given by
its `id` or `sha256` (as `record show` lists them); otherwise `attachment_not_linked`. The stored
file stays: other records may share it, and backups keep it.

### Backup

`backup run` and `backup restore` back up the local state
([ADR-0030](../../docs/decisions/0030-local-ledger-backup.md)). They work offline and need no
login.

**What is copied**, and nothing else:

| Data | How |
|---|---|
| `records\entries.db` | A `VACUUM INTO` snapshot, consistent while the store is in use. |
| `records\attachments\` | The files the snapshot lists; each is copied once. |
| `batches\*.json` | Every readable batch record, in each snapshot. |

**Never copied:** the stored login (`spendee-auth.json`), `confirmed-account.json`, the Trading
212 data and key under `invest\`, and any other file. After a restore on a new PC the owner logs
in and confirms the account again. `entry\preferences.md` and `entry\CLAUDE.local.md` live in the
repository folder and are not covered either.

**The backup is not encrypted.** It holds receipts and spending data, so keep it on a local or
external disk, or on a drive that encrypts on this PC before it syncs (for example a Cryptomator
vault). `run` refuses folders it recognises as cloud-synced (`unencrypted_cloud_target`):
OneDrive, Dropbox (also `Dropbox (Personal)`), Google Drive (`My Drive`) and iCloud Drive, also
through a junction or symbolic link. The check is a guard, not a guarantee: it does not find
other clients, renamed folders or ordinary folders a client is set to back up, so check the one
you choose.

**Backup folder:**

```text
spundee-ledger-backup.json            marks the folder
snapshots\<yyyyMMddTHHmmssZ>\         manifest.json (hashes, row counts), entries.db, batches\
attachments\<2 hex>\<sha256>.<ext>    shared by all snapshots, never removed
```

Use a folder of its own (not the server's backup folder). `run` keeps the newest snapshot of
each of the last 14 days, 8 weeks and 12 months (UTC) and removes the others. If a file is
missing or unreadable, the snapshot is still written, but the command fails with
`backup_incomplete`, lists the `problems` and removes no old snapshot. Restoring such a snapshot
warns with `attachments_missing` or `batches_missing`.

#### Scheduled task (owner)

Choose the folder, then run this once in PowerShell (no administrator rights needed). It uses
the main checkout's wrapper, so the task follows `git pull`.

```powershell
$repo = 'C:\dev\spundee'              # your main checkout
$backup = 'E:\SpundeeLedgerBackup'    # your backup folder, no trailing backslash
$log = "$env:APPDATA\spundee\backup-last.log"
$action = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument "/c `"`"$repo\tool\ledger.cmd`" backup run --to `"$backup`" > `"$log`" 2>&1`""
$trigger = New-ScheduledTaskTrigger -Daily -At 12:00
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 30)
Register-ScheduledTask -TaskName 'Spundee ledger backup' -Action $action -Trigger $trigger -Settings $settings
```

The task runs while you are signed in; a run missed while the PC was off starts later. After a
`git pull` the wrapper rebuilds the CLI first, which needs `dart` on `PATH`. Try it once and
check the result (`0` is success; the log holds the command's JSON line):

```powershell
Start-ScheduledTask -TaskName 'Spundee ledger backup'
```

```powershell
Get-ScheduledTaskInfo -TaskName 'Spundee ledger backup' | Select-Object LastRunTime, LastTaskResult
```

```powershell
Get-Content "$env:APPDATA\spundee\backup-last.log"
```

Nothing tells you when a run fails, so look at these from time to time. Remove the task with
`Unregister-ScheduledTask -TaskName 'Spundee ledger backup'`.

#### Restore

`--from` is the backup folder (its newest snapshot) or one folder under `snapshots\`. Before
anything is written, the command checks the database (hash, `integrity_check`, row counts) and
the hash of every batch record and attachment; a failed check is `backup_damaged`. It never
overwrites: `--into` must hold no record store and no batch records
(`restore_target_not_empty`). A login already there stays.

If a restore is interrupted, remove what it wrote (`records` and `batches` in `--into`) before
you repeat it. The newest snapshot is chosen by its name, which comes from the PC clock: after a
wrong clock, name the snapshot folder you want in `--from`.

Check the backup from time to time (writes nothing):

```powershell
C:\dev\spundee\tool\ledger.cmd backup restore --from E:\SpundeeLedgerBackup --into $env:TEMP\spundee-restore-check --dry-run
```

To restore after a loss:

1. Close entry sessions.
2. Move what is left of the old data aside (skip what does not exist):

   ```powershell
   Rename-Item "$env:APPDATA\spundee\records" records.old
   ```

   ```powershell
   Rename-Item "$env:APPDATA\spundee\batches" batches.old
   ```

3. Restore:

   ```powershell
   C:\dev\spundee\tool\ledger.cmd backup restore --from E:\SpundeeLedgerBackup --into $env:APPDATA\spundee
   ```

4. Check with `record list --from D --to D` and `batches`. Entries made after the snapshot are
   still in Spendee; their records and batches are not in the backup.
5. Delete `records.old` and `batches.old` once you are satisfied.

### Delete safety

`delete` and `undo-batch` delete only regular transactions and transfers between two wallets
in the known document shape (`type: regular` or `type: transfer` with `linkedTransactionPath`,
`modelVersion: 1`). Otherwise they fail with `unsafe_delete` and delete nothing;
`error.details` lists `[{wallet, id, type, modelVersion}]`. A transfer without
`linkedTransactionPath` moved money in or out of Spendee and is left to the app; an unknown
shape means Spendee changed its schema (ADR-0005: fail safe). Both legs of a transfer are
always deleted together (see [Transfers](#transfers)).

### Error codes

`usage`, `internal`, `network_error`, `not_logged_in`, `login_expired`, `login_needs_terminal`,
`login_failed`, `invalid_refresh_token`, `token_store_corrupt`, `token_store_write_failed`, `file_not_found`,
`file_read_failed`, `invalid_json`, `invalid_input`, `unknown_field`, `missing_field`, `invalid_amount`,
`invalid_date`, `invalid_time`, `invalid_range`, `invalid_batch`, `batch_exists`,
`unknown_wallet`, `ambiguous_wallet`, `unknown_category`, `ambiguous_category`,
`unknown_label`, `ambiguous_label`, `invalid_label`, `invalid_transfer`, `currency_mismatch`,
`unpaired_transfer`,
`wallet_read_only`, `not_found`, `unsafe_delete`, `unknown_batch`, `wrong_account`,
`account_not_confirmed` (nothing written), `confirmation_write_failed`, `journal_write_failed`, `journal_corrupt`, `batch_too_large`,
`unknown_currency`, `invalid_decimal`, `read_failed`, `query_failed`, `write_failed`
(refused, nothing written), `write_unknown` (outcome unknown, see Batches),
`token_refresh_failed`,
`spendee_login_failed`, `unexpected_response`, `build_failed` (wrapper).

`create` adds `record_write_failed` (store failure before the Spendee write; nothing written)
and `invalid_settlement_source`; the warning code `record_update_failed` (in `warnings`) marks a
store failure after a successful Spendee change.

Backup commands add: `nothing_to_back_up`, `invalid_backup_target`, `unencrypted_cloud_target`,
`backup_busy` (another run), `backup_source_damaged` (the record store fails its check; no
snapshot is written), `backup_incomplete`, `backup_write_failed`, `no_backup_found`,
`backup_damaged`, `restore_target_not_empty`, `restore_failed` and `store_busy`.

Record commands add: `unknown_record`, `ambiguous_record`, `record_deleted`,
`unknown_payment_source`, `ambiguous_payment_source`, `payment_source_inactive`,
`payment_source_in_use` (active cards draw from it), `invalid_funding_source`, `nickname_taken`,
`wallet_default_taken` (only on a race with another process),
`attachment_not_linked`, the attachment codes `attachment_not_found` (no such file),
`attachment_too_large` (over 20 MB), `attachment_type_unsupported` (not JPEG, PNG, HEIC, WebP
or PDF by content, or empty), `attachment_read_failed`, `attachment_write_failed`, and the record
store codes (`spundee_records`): `store_open_failed`, `schema_too_new`, `store_busy` (another
process holds the database; safe to retry), `constraint_failed`, `storage_failed`,
`invalid_record`, and `record_not_found` (a record, payment source or attachment the store
cannot find; the store's own code is `not_found`, renamed so it is not confused with the
ledger's `not_found` for missing Spendee transactions).

On `not_logged_in`, `login_expired` or `token_store_corrupt`, stop and ask the owner to run
`tool\ledger.cmd login` (or `login --google` for a Google account) in a terminal. `network_error` is safe to retry; `write_unknown` is
not (see Batches).

## Credentials and local state

- `login` uses `SPENDEE_TEST_EMAIL` and `SPENDEE_TEST_PASSWORD` only when both are set and
  `--email` is not given. Otherwise it takes the email from `--email` or a prompt and the
  password from a prompt without echo (prompts go to stderr). The owner runs it;
  Claude never handles the password. Use only the Spendee **test account** until the owner
  decides otherwise (ADR-0006).
- Only the refresh token is stored: `%APPDATA%\spundee\spendee-auth.json`. Each call exchanges
  it for a one-hour ID token; nothing else is cached. The refresh token has no fixed lifetime
  and no inactivity timeout by default; Firebase revokes it when the Spendee user is deleted
  or disabled, when its tokens are revoked on Spendee's side, and for email accounts when the
  password changes. For a Google account, changing the Google password or signing out of
  Google does not reach Firebase, so the token keeps working. Then calls fail with
  `login_expired` and the owner logs in again.
- The entry record store is `%APPDATA%\spundee\records\entries.db` (SQLite), next to the
  token and the journal; attachments go to `%APPDATA%\spundee\records\attachments\`
  (ADR-0011). The file is created on the first `record` command. Nothing there is ever written
  to the repository.
- **One login is stored.** A `login` of another account (for example the Google test account
  after the email test account) **replaces** the stored token; the result says
  `replacedPreviousLogin: true`. Check `whoami` (`email`, `signInProvider`) to see which account
  the CLI uses. Batches of the other account cannot be undone until it is logged in again
  (`wrong_account`).

### Google accounts

Spendee's Google OAuth client allows no local redirect, so the CLI cannot open the Google
sign-in itself ([ADR-0010](../../docs/decisions/0010-google-sign-in-by-refresh-token-handover.md)).
Instead the owner hands over the Firebase refresh token of a signed-in web session:

1. Run `tool\ledger.cmd login --google` in a terminal. It prints these steps and a one-line
   console snippet, then waits for the token (input is not shown).
2. Open a **private** browser window and sign in at <https://app.spendee.com> with Google.
3. Press F12, open the **Console** tab and run the snippet (Chrome may ask you to type
   `allow pasting` first). It copies `stsTokenManager.refreshToken` of the signed-in user to
   the clipboard and prints only the account email. If it prints
   `Now run: copy(spendeeRefreshToken)`, run that as a second command (the DevTools `copy`
   helper does not always work after the snippet's asynchronous IndexedDB read).
   Without the snippet: **Application** tab, IndexedDB, `firebaseLocalStorageDb`,
   `firebaseLocalStorage`, entry `firebase:authUser:...`, value `stsTokenManager.refreshToken`.
4. Close the private window **without signing out**, so the CLI's session is separate from your
   everyday browser session.
5. Paste the token into the terminal and press Enter. Then copy something else to clear the
   clipboard.

The CLI checks the token with a refresh, completes the Spendee login if needed and stores the
rotated token. There is no environment-variable or file input for it. A pasted ID token
(`eyJ...`) or a value with spaces is refused with `invalid_refresh_token`; a revoked or
incomplete token with `login_failed`. Neither changes the stored login.
- `SPUNDEE_LEDGER_HOME` overrides the `%APPDATA%\spundee` directory (token, confirmed account,
  journal and record store).
