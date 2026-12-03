# ADR-0016: Labels (tags) in Claude entry, new labels only after the owner's yes

- **Status**: Accepted (owner, 2026-12-03)
- **Date**: 2026-12-03
- **Trekker**: TREK-98

## Context

The owner's real Spendee account went live on 2026-12-03 (TREK-38), and the owner needs tags
when entering transactions through Claude (ADR-0006). Spendee calls tags **labels**. A label is
its own document (`users/{u}/labels/{id}`, a `text`), and a transaction carries a label through a
link document in its `transactionLabels` subcollection. The shapes were read from the owner's
account (read only) on 2026-12-03 and are recorded in `docs/research/spendee-api.md`.

The ledger CLI must therefore resolve label names to ids, write link documents, and maybe create
labels. Creating a label is a change to the account that outlives the transaction: it shows up in
every label picker of the Spendee apps. Label names are free text, and the owner's account already
has two labels that differ only in letter case, so a guessed or misspelled name would add clutter
that the owner must clean up by hand.

Deleting a transaction document in Firestore does not delete its subcollections, so `delete` and
`undo-batch` must remove the link documents explicitly.

The owner does not want extra locks or friction (ADR-0012, ADR-0015).

## Related decisions

- ADR-0005 (Spendee via Firestore) — consistent with; labels are written in the web app's document
  shape, in the same commit as the transaction, and nothing outside that shape is stored.
- ADR-0006 (Claude chat as entry engine) — refines; labels are part of the preview, and a new
  label needs its own explicit yes in addition to the yes for the write.
- ADR-0009 (ledger batch journal) — consistent with; the journal record keeps the label names of
  each transaction and the names of created labels. Undo finds the links in Spendee, so the
  journal does not need link ids.
- ADR-0011 (entry record store) — consistent with; records do not keep labels (see Decision).
- ADR-0012 (entry account mode) — consistent with; the account check before every write does not
  change, and no new lock is added.
- ADR-0015 (local entry preferences) — refines; the local preferences file may map words, shops
  or wallets to default labels, like it maps them to categories.

## Options considered

1. **Use only existing labels** — no clutter possible; but every new label means a detour to the
   Spendee app in the middle of an entry.
2. **Create a new label after an explicit yes** — the preview names the new label, the owner
   confirms it, and the CLI creates it in the same commit. Small risk of clutter, guarded by the
   yes and by the CLI refusing unknown names that were not named as new.
3. **Create unknown labels silently** — least friction, but typos and case variants become
   permanent labels.

## Decision

Option 2, chosen by the owner on 2026-12-03:

- Claude uses existing labels by id or name. The CLI refuses an unknown label (`unknown_label`)
  unless the same name is passed with `create --new-label`. Claude passes `--new-label` only after
  the owner said yes to that label in the chat; the preview lists it as new.
- New labels, transactions and their label links are written in one commit.
- `delete` and `undo-batch` delete the transactions' label links with the transactions. They never
  delete a label, also not one the batch created: other transactions may use it by then. The
  owner removes an unwanted label in the Spendee app.
- The entry record store does not keep label names. Labels live in Spendee, which can show and
  filter them, and the journal keeps the names per batch. If exports need labels later, the
  recording on `create` (TREK-87) can add them.

## Consequences

- The owner can tag transactions by dictation, including new tags, with one extra confirmation
  for a new label.
- `labels` is a new read-only command, allowed in the entry workspace without a prompt; `create`,
  `delete` and `undo-batch` keep their ask rules.
- `list` does not show labels (that would need one extra read per transaction). Add it when a
  task needs it.
- The first REST write of a label and of a link is checked by the owner in the web app; until
  then the write shape rests on the read documents. Revisit if Spendee rejects the write.
