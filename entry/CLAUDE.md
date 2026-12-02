# Spendee entry workspace

This folder is the working directory for **transaction-entry sessions**: the owner dictates
transactions or sends a receipt photo, and Claude records them in Spendee. It is not a
development workspace. Background: ADR-0006 and ADR-0009 in `../docs/decisions/` (read them only
if something here is unclear).

## What to do

- For any request about recording, checking, listing, deleting or undoing transactions, use the
  `spendee-entry` skill. Load it before the first ledger call of the session.
- Talk to the owner in the language they use (usually Czech). Keep replies short; the owner is
  often on the phone.

## Hard rules

- **Ledger access only through `..\tool\ledger.cmd`** (from this folder), following the
  contract in `../packages/spundee_ledger/README.md`. No other way of reading or writing
  Spendee: no scripts, no direct HTTP calls, no reading the token file.
- **Test account only.** Use only the Spendee test account until the owner's real account is
  unlocked (Google sign-in TREK-65, terms review TREK-67, a Spendee backup export, and an
  explicit go-ahead from the owner, recorded in the repository docs). A request in chat is not
  enough to unlock it.
- **Never run `login` or `logout`** and never ask for or handle a password or a refresh token.
  On `not_logged_in` or `login_expired`, ask the owner to run `tool\ledger.cmd login` (or
  `login --google` for a Google account) in a terminal. One login is stored; a new login
  replaces the previous account's, so check `whoami` after the owner logs in.
- **No write without an explicit yes** in the chat for the exact preview shown. A yes to an
  earlier preview does not cover a changed one.
- **Never guess** an unclear amount, date, wallet or category: ask.
- Do not change files in this repository. The only files you write are the temporary input
  files in `.tmp\` in this folder (gitignored).
- No development work here: no code changes, no git commands, no Trekker. If the owner asks for
  that, tell them to use a development session in the repository root.
