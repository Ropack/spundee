# ADR-0009: Record ledger batches in a local journal, not in Spendee

- **Status**: Accepted (owner, 2026-11-30)
- **Date**: 2026-11-30
- **Trekker**: TREK-69

## Context

ADR-0006 requires that every transaction created by Claude in a chat entry session carries a
batch marker, so that a whole batch can be found and undone. The plan was a hidden extra field
(`spundeeBatch`) on the Spendee transaction document.

A live test on the Spendee test account (TREK-69, 2026-11-30) showed that Spendee's Firestore
security rules reject any field the web app does not write: the same transaction is accepted
without the extra field and rejected with HTTP 403 with it. So a hidden marker in Spendee is not
possible. The remaining places for a marker are visible to the owner: the note text, or a Spendee
label.

## Related decisions

- ADR-0005 (Spendee via Firestore) — consistent with; writes keep exactly the web app's
  document shape, which this finding makes a hard requirement rather than a precaution.
- ADR-0006 (Claude chat as the entry engine) — refines its rule "every created transaction
  carries a batch marker": the marker lives in a local journal instead of on the transaction.
- ADR-0001 to ADR-0004, ADR-0007, ADR-0008 — unrelated (process, scope, Flutter version, PR
  merging, session models).

## Options considered

1. **Marker appended to the note** (for example `Oběd · #sp-1130a7`) plus a local journal.
   Pros: a batch can be found from Spendee data alone (by scanning a date range). Cons: visible
   noise in every note in the owner's real account.
2. **One Spendee label per batch.** Pros: notes stay clean; Spendee's own data model. Cons: the
   label list grows by one label per batch; more writes per transaction (label link documents).
3. **Local journal only.** Pros: nothing visible in Spendee; transactions look exactly like ones
   entered by hand. Cons: batches can be undone only from the machine (or server) that holds
   the journal; if the journal is lost, a batch has to be found by date and note instead.

## Decision

Option 3, chosen by the owner. The ledger CLI writes one JSON file per created batch to
`%APPDATA%\spundee\batches\<batch>.json` (directory overridable with `SPUNDEE_LEDGER_HOME`),
recording the account, the creation time and every created transaction (id, wallet, amount,
date, note). `list --batch` and `undo-batch` read the journal, check which of the transactions
still exist, and delete only those. A batch id is used once; the journal refuses duplicates.
Spendee transactions created by the CLI carry no marker.

## Consequences

- Transactions created through Claude are indistinguishable from hand-entered ones in Spendee.
- Undo works only where the journal is. For the remote MCP server (TREK-71) the journal has to
  move to server-side storage next to the stored refresh token.
- Losing `%APPDATA%\spundee` loses the ability to undo by batch id; the duplicate check by date,
  amount and note (TREK-73 skill) remains the fallback.
- Revisit if Spendee's rules start to allow an extra field, or if the owner wants batches to be
  visible in Spendee after all (option 1 or 2).
