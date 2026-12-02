# ADR-0012: Explicit account mode for the entry workspace

- **Status**: Accepted (owner, 2026-12-02)
- **Date**: 2026-12-02
- **Trekker**: TREK-77

## Context

Entry sessions in `entry/` record Spendee transactions through the ledger CLI (ADR-0006). Until
now `entry/CLAUDE.md` and the `spendee-entry` skill hard-code "test account only", and the only
account check is that Claude looks at `whoami` and stops if the account "looks like" the real
one. That is a negative check based on a guess.

The owner wants to use the entry workspace with the real Spendee account once the TREK-38 gates
are passed (Google sign-in TREK-65, terms review TREK-67, a Spendee backup export, and the
owner's explicit go-ahead). After that, the owner will still use the test accounts for checks
of new ledger features. So the workspace has to work with either account, and the two must not
be mixed up: a write meant for the test account must never land in the real account, and the
other way round.

Facts that shape the design:

- The ledger CLI stores **one login** (ADR-0010). A new `login` replaces it, possibly in the
  middle of an entry session, because the owner runs `login` in their own terminal.
- `whoami` returns `account: {userId, email, signInProvider}`. `userId` is the stable Spendee
  user id; `email` is what a person recognises.
- `entry/CLAUDE.local.md` is gitignored and is loaded automatically in entry sessions (the
  `claudeMdExcludes` patterns of `entry/.claude/settings.json` do not match files in `entry/`).
- Claude never handles passwords or refresh tokens and never runs `login` or `logout`
  (ADR-0006, ADR-0010; `login` and `logout` are denied in `entry/.claude/settings.json`).

## Related decisions

- ADR-0006 (Claude chat as entry engine) — refines its rule "development and testing use the
  Spendee test account only": the account is now chosen explicitly per PC and checked before
  every write. The TREK-38 gate stays as it is, and it is now enforced in a committed file.
- ADR-0009 (ledger batch journal) — consistent with; batches record the account, and
  `undo-batch` already refuses batches of another account (`wrong_account`).
- ADR-0010 (Google sign-in by refresh token handover) — consistent with; one stored login,
  switched only by the owner in a terminal. This record adds what an entry session does after
  such a switch.
- ADR-0011 (entry record store) — consistent with; records keep `spendeeUserId`, so records of
  both accounts can live in one store.
- ADR-0001 to ADR-0005, ADR-0007, ADR-0008 — unrelated (process, scope, Flutter version, Spendee
  access path, PR merging, session models).

## Options considered

### Where the expected account is kept

1. **Gitignored `entry/CLAUDE.local.md` (chosen).** Pros: loaded into every entry session without
   a tool call; not in git, so the real account's email and user id stay off GitHub; the owner
   edits a plain text file. Cons: Claude can technically edit it (see below).
2. **A config file read by the ledger CLI, which refuses writes to another account.** Pros: a
   hard check in code, not in instructions. Cons: a CLI change for a rule that belongs to the
   entry workspace; the CLI has other users (tests, a later MCP server). Can be added later as
   a further layer.
3. **Committed `entry/CLAUDE.md`.** Cons: the real account's identity would be in git.

### How the real mode is unlocked

1. **Two keys (chosen).** The committed `entry/CLAUDE.md` has a line `Real account: locked`. The
   PR of TREK-38 changes it to `unlocked` once all gates are passed. The real mode works only
   when that line says `unlocked` **and** the local file says `Mode: real`. Pros: the TREK-38
   gate is part of the repository history and cannot be skipped by a local edit. Cons: one more
   step for the owner.
2. **Local file only.** Pros: simpler. Cons: the gate lives only in the owner's head and a
   Trekker task.

### How the account is compared

1. **`userId` and `email` must both match (chosen).** `userId` is stable and exact; `email` lets
   the owner read the file and the previews.
2. **`email` only.** Simpler to fill in, but a weaker identifier.

### What happens when the account does not match

1. **Reads allowed, writes blocked (chosen by the owner).** Claude can still show wallets,
   categories, transactions and batches of the logged-in account, but runs no command that
   writes and no dry run that prepares a write.
2. **Stop every ledger call except `whoami`.** Stricter: no data of an unexpected account reaches
   the chat. Not chosen; the owner prefers to be able to look at data.

### Protecting the local file

1. **Rule in the instructions only (chosen by the owner).** `entry/CLAUDE.md` and the skill say
   Claude never creates or edits `entry/CLAUDE.local.md` and never offers to.
2. **Rule plus `permissions.deny` for `Edit` and `Write` on the file.** Not chosen; a shell
   command could still write the file, and the rule already covers it.

## Decision

**Local file.** `entry/CLAUDE.local.md` (gitignored) declares the account mode of this PC. A
committed template, `entry/CLAUDE.local.example.md`, shows the format:

```markdown
# Spendee account for entry sessions

Owner only. Claude never edits this file.

- Mode: test
- Accounts:
  - userId: `<userId from whoami>`, email: `<email from whoami>`
```

`Mode` is `test` or `real`. In `test` mode the list may hold several test accounts (for example
the email test account and the Google test account). In `real` mode it holds exactly one
account.

**Lock.** The committed `entry/CLAUDE.md` holds the line `Real account: locked`. Only the PR of
TREK-38 changes it to `Real account: unlocked`, after all its gates are passed.

**Check.** Claude reads `entry/CLAUDE.local.md` from disk (not only the copy loaded at session
start, which can be stale) and runs `whoami` at the start of the session and again right before
every command that writes or prepares a write: `create` (dry run and real), `delete` (dry run and real) and
`undo-batch` (dry run and real), and later any record store command that writes. The account is
**expected** only when all of these hold:

- the local file exists and has a valid `Mode` and account list;
- the mode is `test`, or the mode is `real` and `entry/CLAUDE.md` says `Real account: unlocked`;
- `whoami` succeeds and its `userId` and `email` both match one listed account.

Otherwise Claude writes nothing and tells the owner what does not match (mode, lock, file or
account). Read-only commands (`whoami`, `wallets`, `categories`, `list`, `batches`, `record list`,
`record show`) still work. A yes or any other request in the chat never unlocks a write; only the
owner's change of the files does.

**Visible account.** Every preview and every write report starts with the account line, for
example `Účet: TEST – test@example.com` or `Účet: REAL – owner@example.com`.

**Switching.** Only the owner switches accounts: they run `tool\ledger.cmd login` (or
`login --google`) in their own terminal and edit `entry/CLAUDE.local.md`. Because the file is
read again before every write, the change takes effect in a running session too. Claude never runs `login` or `logout`, never creates or edits
`entry/CLAUDE.local.md`, and never offers to.

**Safeguards that stay.** The duplicate check, the dry-run preview and the explicit yes for the
exact preview (ADR-0006). `entry/.claude/settings.json` keeps `login` and `logout` denied and adds
`permissions.ask` rules for `create`, `delete` and `undo-batch`, so the tool-permission prompt
stays a second safeguard after the chat yes even if the owner once clicked "don't ask again".

## Consequences

- The real and test accounts cannot be mixed up silently: a login switch in the middle of a
  session is caught by the `whoami` before the next write, and every preview names the account.
- The TREK-38 gate is enforced by a committed line; unlocking the real account is a reviewed PR.
- Each write costs one more `whoami` call (one token refresh, well under a second).
- The check is an instruction to Claude, not code. A mistake by the model is caught by the
  preview's account line and the permission prompt, not by the CLI. Revisit with option 2 of
  "Where the expected account is kept" (a CLI-side check) if the instructions turn out not to be
  enough, or when the remote MCP server (TREK-71) needs the same check on the server.
- Reads of an unexpected account are allowed, so data of that account can appear in the chat.
  The owner accepted this.
- Accepted exposure (owner's decision, 2026-12-02, TREK-77 review): there are no permission
  rules (`ask` or `deny`) on `entry/CLAUDE.local.md` or `entry/CLAUDE.md`. In the `acceptEdits`
  or auto permission mode, Claude could edit the local file or the `Real account:` line without
  a prompt; only the instruction stops it. The owner chose this because the tool is mainly for
  their own use and they do not want more locks. A CLI-side account check (for example an
  expected-user option on write commands) was also not wanted now.
- A fresh clone or a new PC has no local file, so nothing can be written until the owner creates
  it from the template. That is the intended safe default.
