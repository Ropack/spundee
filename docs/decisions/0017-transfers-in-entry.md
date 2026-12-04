# ADR-0017: Transfers between own wallets in Claude entry

- **Status**: Proposed
- **Date**: 2026-12-04
- **Trekker**: TREK-99

## Context

The owner needs to record transfers between their own Spendee wallets through Claude
(ADR-0006): mostly cash withdrawals from an account wallet to the cash wallet, sometimes a move
between two account wallets. Until now the ledger CLI wrote only regular transactions and
refused to delete transfers (deleting one side would orphan the other).

The document shape was read from the Spendee web app's public JavaScript bundle on 2026-12-04
(`saveTransfer` and `saveTransactionOrTemplate`, details in `docs/research/spendee-api.md`).
No test data was written to any account. In short:

- A transfer between two wallets is two transaction documents, one per wallet, both with
  `type: "transfer"`, no category, and `linkedTransactionPath` naming the other document
  (`users/{u}/wallets/{w}/transactions/{t}`). The source leg has the negative amount, the target
  leg the positive one. `note` is always written (empty string when there is none). Other fields
  are those of a regular transaction (`usdValue`, `madeAt`, time zone, `path`, `author`,
  `modelVersion`, `updatedAt`).
- `targetWallet` is written only on recurring transfer templates, not on transactions. A
  transfer without `linkedTransactionPath` is a one-way transfer (money to or from outside
  Spendee).
- The web app never attaches labels to a transfer.
- The web app writes each leg in its own commit and deletes both legs when the owner deletes a
  transfer.
- Wallets with different currencies use `customCurrencyValue` and an exchange rate.

## Related decisions

- ADR-0005 (Spendee via Firestore) — consistent with; both legs are written in the web app's
  document shape and nothing else. Unknown shapes (one-way transfers, other model versions) are
  still refused on delete.
- ADR-0006 (Claude chat as entry engine) — refines; a transfer is one line of the preview and
  needs the same explicit yes; the create and delete ask rules do not change.
- ADR-0009 (ledger batch journal) — refines; the journal records a transfer as one entry with
  `from` and `to`, each with the leg's id and wallet, so `undo-batch` deletes both legs.
- ADR-0011 (entry record store) — related; how a transfer maps to the store is decided below and
  implemented with the store integration (TREK-87).
- ADR-0012 (entry account mode) — consistent with; the account check before every write is
  unchanged.
- ADR-0015 (local entry preferences) — refines; the preferences file can name the wallet ATM
  withdrawals come from.
- ADR-0016 (labels in entry) — consistent with; transfers carry no labels, like in the web app.

## Options considered

### Writing

1. **Both legs in one commit** — atomic: a failed or unknown write leaves either the whole
   transfer or nothing, so `write_unknown` and `undo-batch` work as for regular transactions.
   Differs from the web app, which uses two commits; Firestore security rules check each
   document of a commit on its own, so the same documents are accepted either way.
2. **Two commits, like the web app** — closer to the app's request pattern, but a failure
   between the commits leaves a half transfer that changes one wallet's balance.

### Deleting

1. **A transfer leg takes its other leg along** — `delete` with the id of either leg deletes
   both, and the output lists the added leg, so the preview shows both. A leg whose other leg is
   missing or does not link back is refused.
2. **Require both ids** — explicit, but the legs are in different wallets and `delete` takes one
   wallet; more work for Claude and the owner for no gain.

## Decision

- `create` accepts a transfer item (`"type": "transfer"`, `from`, `to`, `amount`, `date`,
  optional `time` and `note`) next to regular transactions and writes **both legs in the
  batch's single commit** (writing option 1), in the web app's document shape. Both wallets
  must be writable, different and in the **same currency**; transfers between currencies are
  refused (`currency_mismatch`) until a task needs them. Transfers have no category and no
  labels.
- The output, the preview and the journal show a transfer as **one entry** (`from -> to`), not
  as an expense plus an income. `list` shows both legs, each marked with its direction and the
  other wallet.
- `delete` and `undo-batch` delete **both legs together** (deleting option 1). Deleting one leg
  alone is refused (`unpaired_transfer`); one-way transfers stay refused (`unsafe_delete`).
- **Record store mapping** (for TREK-87, not implemented here): a transfer becomes **one record**
  of a third entry type `transfer`, keyed by its source leg's Spendee id and also holding the
  target leg's id and both wallets, with the positive amount. It has no payee and is never
  joint; a payment source is not needed. Attachments (for example an ATM slip) are allowed. The
  ADR-0009 journal backfill must read transfer entries (`from`/`to`) and create such records.

## Consequences

- The owner can say "vybral jsem 2000 z bankomatu" and get one transfer line in the preview.
- Spendee shows the transfer like one entered in the app, as long as Spendee accepts the REST
  write of the shape read from the bundle. The owner checks the first real transfer in Spendee
  (both wallet balances); if Spendee refuses it, the write fails as `write_failed` and nothing
  is written.
- Journal records with transfers have entries without a top-level `id`; readers of the journal
  (TREK-87 backfill) must handle `from`/`to`.
- Not supported yet: transfers between currencies, one-way transfers, recurring transfers,
  editing a transfer. Revisit when the owner needs one of them.
