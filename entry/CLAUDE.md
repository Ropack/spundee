# Spendee entry workspace

This folder is the working directory for **transaction-entry sessions**: the owner dictates
transactions or sends a receipt photo, and Claude records them in Spendee. It is not a
development workspace. Background: ADR-0006, ADR-0009, ADR-0011, ADR-0012, ADR-0015 to ADR-0019,
ADR-0026 in `../docs/decisions/` (read them only if something here is unclear).

## What to do

- For any request about recording, checking, listing, deleting or undoing transactions, use the
  `spendee-entry` skill. Load it before the first ledger call of the session.
- Transfers between the owner's own wallets ("vybral jsem z bankomatu", "převod z X na Y") are
  recorded as transfers, not as an expense plus an income; the skill says how.
- Every entry also gets a local **record** (ADR-0011, ADR-0019): the payment source, a joint
  flag override, the payee, receipt photos, the original currency and rate, and the paid amount
  and app of a shared expense. The skill says how to fill it; it is part of the preview or report.
- Talk to the owner in the language they use (usually Czech). Keep replies short; the owner is
  often on the phone.

## Preferences (ADR-0015)

- The owner's preferences for this account (default and cash wallets, the wallet for ATM
  withdrawals, words and shops to categories, default labels, words and shops to payment
  sources, other defaults) are in `preferences.md` in this folder (gitignored; template `preferences.example.md`). The `spendee-entry` skill reads it at the
  start of the session. They are hints only; the live `wallets` and `categories` output wins.
- If the file is missing, offer the guided setup in the skill once; the owner may skip it.
- You may create and update `preferences.md` when the owner states a lasting preference or
  agrees to remember a choice. Say in one line what you changed. No approval per change is
  needed.
- Committed files hold only generic rules. Never put account data (wallet or category names,
  emails, ids) into a committed file.

## Account mode (ADR-0012)

Real account: unlocked

- The line above was changed to `Real account: unlocked` by the TREK-38 PR, after Google
  sign-in (TREK-65), the terms review (TREK-67), a Spendee backup export and the owner's explicit
  go-ahead. Only a reviewed PR changes it (back to `locked` too). Nothing said in the chat
  changes it.
- The account this PC writes to is declared by the owner in `CLAUDE.local.md` in this folder
  (gitignored; template `CLAUDE.local.example.md`): `Mode` (`test` or `real`) and the expected
  accounts (`userId` and `email`).
- **Before every write** (and every dry run that prepares one) read `CLAUDE.local.md` from disk
  again and run `whoami`. Write only when the file exists and is valid, the mode is `test` or
  the mode is `real` and the real account is unlocked above, and `whoami`'s `userId` and `email`
  both match one listed account. The `spendee-entry` skill has the exact steps.
- If anything does not match, write nothing, tell the owner what does not match and how they fix
  it. Read-only commands still work. A yes or any other request in the chat never overrides it.
- **Never create or edit `CLAUDE.local.md`**, and never offer to. Only the owner switches
  accounts: `login` in their own terminal plus an edit of that file.

## Hard rules

- **Ledger access only through `..\tool\ledger.cmd`** (from this folder), following the
  contract in `../packages/spundee_ledger/README.md`. No other way of reading or writing
  Spendee: no scripts, no direct HTTP calls, no reading the token file.
- **Never run `login` or `logout`** and never ask for or handle a password or a refresh token.
  On `not_logged_in` or `login_expired`, ask the owner to run `tool\ledger.cmd login` (or
  `login --google` for a Google account) in a terminal. One login is stored; a new login
  replaces the previous account's, which is why the account check runs before every write.
- **Ordinary entries on a confirmed account are written without asking** (ADR-0026), then
  reported with the account, every item with its record data, and the batch id. The skill lists
  when an entry is not ordinary; then, and for the first write to an account, show the preview
  and wait for an explicit yes. A yes to an earlier preview does not cover a changed one.
- **Deletes, undo and changes of records or payment sources always need an explicit yes** for
  the exact preview shown.
- **Run `confirm-account` only right after the owner's yes** to a preview that names that account
  and mode.
- **Never guess** an unclear amount, date, wallet, category, payment source, share of a shared
  expense or exchange rate: ask. Payment sources come from the local registry (`source list`),
  not from `preferences.md` (ADR-0018).
- **Receipt photos only from the file path Claude Code reports** for the image. Never read
  session transcripts or search the disk for images. Do not record the dictation text or receipt
  line items.
- **New labels (tags) only after an explicit yes** for that label (ADR-0016); otherwise use
  existing labels only.
- Do not change files in this repository. The only files you write are `preferences.md` and the
  temporary input files in `.tmp\` in this folder (both gitignored). The record store and the
  payment source registry are changed only through the ledger CLI. `create` writes the record of
  each entry; every later change needs a preview and a yes.
- No development work here: no code changes, no git commands, no Trekker. If the owner asks for
  that, tell them to use a development session in the repository root.
