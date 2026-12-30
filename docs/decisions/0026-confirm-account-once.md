# ADR-0026: Confirm an account once, then write ordinary entries without asking

- **Status**: Accepted (owner, 2026-12-22)
- **Date**: 2026-12-22
- **Trekker**: TREK-118

## Context

Every entry needed up to three confirmations: a permission prompt for `create --dry-run` (the
`ask` rule matches the prefix `create`), a yes in the chat to the preview, and a permission
prompt for the real `create`. After weeks of entries on the real account the owner finds this
tiring. They want to confirm a login once and then have entries written continuously, with a
question only when the setup changes or something is out of the ordinary.

What makes this acceptable: every batch is journalled and can be undone (ADR-0009), the account
is checked before every write (ADR-0012), and the duplicate check runs before every `create`.

## Related decisions

- ADR-0006 (Claude chat as entry engine): **supersedes one rule**, "writes only after an explicit
  yes in chat", for ordinary entries on a confirmed account. The rest stays.
- ADR-0012 (account mode): **supersedes one safeguard**, the explicit yes and the `ask` rule for
  `create`. The two keys, the account check before every write and the owner-only local file
  stay. It listed a CLI-side account check as a later layer; this record adds a small one.
- ADR-0009 (batch journal): consistent with; undo becomes the way to correct a wrong entry.
- ADR-0015 (preferences): **supersedes one statement**, "every Spendee write still needs the
  preview and an explicit yes". Hints are now seen in the report after the write, not before it,
  unless something is unclear.
- ADR-0016 (labels): **supersedes one statement**, that `create` keeps its `ask` rule. A new label
  still needs a yes.
- ADR-0011, ADR-0017, ADR-0018, ADR-0019 (records, transfers, sources): consistent with; record
  data is shown in the report. Local changes to records and sources keep their yes.
- ADR-0010 (Google sign-in): consistent with; Claude still never logs in.

## Options considered

### Where the confirmation is kept

1. **In the ledger CLI, enforced by `create` (chosen).** A new command `confirm-account` stores
   the account outside git and `create` refuses any other. Pros: holds across sessions, does not
   depend on the model following instructions, usable by the later MCP server (TREK-71).
   Cons: a CLI change.
2. **A line in a local file read by Claude.** Pros: no code. Cons: only an instruction, and
   without the permission prompt nothing else would stop a write to the wrong account.
3. **Only change the permission rules.** Pros: smallest change. Cons: the chat yes stays, or
   goes away without any memory of what was confirmed.

### How many accounts are remembered

1. **One (chosen).** Confirming another account replaces the previous one, so switching between
   the test and real accounts always asks again.
2. **A list.** Fewer questions, but a switch back to the real account would pass silently.

## Decision

**First write.** Claude shows the preview and waits for a yes, as before. It then runs
`confirm-account --user-id U --mode M`, which has an `ask` permission rule, and `create`.
The prompt keeps the confirmation the owner's act, not only Claude's.

**Later ordinary entries.** Account check, duplicate check, dry run, account check, `create`, and
a report with the account line, every item with its record data, and the batch id. No question.
`create` moves from `ask` to `allow`.

**Claude asks again** (preview and yes) when:

- `whoami` reports no confirmation, or its mode differs from `CLAUDE.local.md`;
- an item may be a duplicate of an existing transaction or of another new item;
- anything is unclear: amount, date, wallet, category, payment source, share or exchange rate;
- a label is new;
- the date is in the future or more than 31 days ago;
- the previous write failed or its outcome is unknown;
- the owner asks to see the entry first.

There is no limit on the amount: the owner does not want one (2026-12-29).

An account that does not match `CLAUDE.local.md` still blocks every write; no yes overrides it.
Deletes, undo and changes of records and payment sources keep the dry run, the yes and the
permission prompt.

## Consequences

- An ordinary entry needs no interaction after the dictation.
- A misheard item is seen only after it was written. The correction is an undo and a new entry.
- The CLI enforces the account only. The other exceptions, the mode included, are instructions
  to Claude. The CLI does not know the mode of the PC.
- `create` no longer has a permission prompt, so an instruction hidden in a receipt photo has one
  safeguard less. The effect is limited to adding entries, which are reported and can be undone.
- Revisit when wrong entries have to be undone often.
