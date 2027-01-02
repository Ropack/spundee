# Entry workspace (`entry/`)

The `entry/` folder is the working directory for Claude sessions that record Spendee
transactions from dictation or receipt photos
([ADR-0006](decisions/0006-claude-chat-as-entry-engine.md)). It holds only what those sessions
need and is isolated from the app-development setup of this repository.

| File | Purpose |
|---|---|
| `entry/CLAUDE.md` | Instructions for entry sessions: the account mode and the `Real account:` lock line (ADR-0012; `unlocked` since TREK-38), hard rules (ordinary entries on a confirmed account are written without asking, everything else needs an explicit yes, ledger only through `..\tool\ledger.cmd`, no development work). |
| `entry/CLAUDE.local.md` | **Owner only, gitignored.** The account mode of this PC: `Mode` (`test` or `real`) and the expected accounts (`userId`, `email`). Template: `entry/CLAUDE.local.example.md`. |
| `entry/.claude/skills/spendee-entry/SKILL.md` | The entry procedure: extract, duplicate check (±2 days, three groups), dry run with the record data, preview and explicit yes when needed (ADR-0026), write, batch id, undo; entry records (payment source, joint, payee, receipts, foreign currency, shared-expense apps); preferences and the guided setup. |
| `entry/preferences.md` | **Gitignored.** Preferences of this PC's Spendee account: default and cash wallets, words and shops to categories, words and shops to payment sources, other defaults ([Preferences](#preferences)). Template: `entry/preferences.example.md`. |
| `entry/.claude/settings.json` | Isolation settings (below) and permissions: read-only ledger commands allowed, `create` allowed (the CLI refuses an unconfirmed account), `confirm-account` and all other writes (Spendee and the local record store) always asked, `login` and `logout` denied. |
| `entry/.tmp/` | Temporary `create` input files (gitignored). |

## Using it

1. The owner signs in once in a terminal: `tool\ledger.cmd login` (email test account) or
   `tool\ledger.cmd login --google` (Google account), then copies
   `entry\CLAUDE.local.example.md` to `entry\CLAUDE.local.md` and fills in the mode and the
   account from `tool\ledger.cmd whoami` (see [Account mode](#account-mode)).
2. Start a Claude Code session with `entry\` as the folder (desktop app: new session, choose the
   `entry` folder; terminal: `cd entry` then `claude`). For the phone, enable Remote Control on
   that session.
3. On the first run Claude offers the guided setup of `entry/preferences.md` (see
   [Preferences](#preferences)); it can be skipped.
4. Dictate or send a photo. The first write to an account shows a preview and needs a yes and one
   permission prompt. After that Claude writes ordinary entries at once and reports the items and
   the batch id; it asks only in the cases listed in
   [ADR-0026](decisions/0026-confirm-account-once.md). "Vrať to" undoes the batch.

## Account mode

Decided in [ADR-0012](decisions/0012-entry-account-mode.md). The ledger CLI stores one login, and
the owner can replace it at any time from their own terminal, so an entry session must never
assume which account it writes to.

- `entry/CLAUDE.local.md` (gitignored, loaded into every entry session) declares the mode of
  this PC and the expected accounts:

  ```markdown
  - Mode: test
  - Accounts:
    - userId: `<userId from whoami>`, email: `<email from whoami>`
  ```

  `test` mode may list several test accounts (email and Google); `real` mode lists exactly one.
- The committed `entry/CLAUDE.md` holds the lock line. It said `Real account: locked` until the
  TREK-38 PR changed it to `unlocked` (2026-12-02), after Google sign-in, the terms review, a
  Spendee backup export and the owner's go-ahead (recorded in TREK-38). Only a reviewed PR changes
  it again. `real` mode works only when both say so (two keys).
- Before every `create`, `delete` and `undo-batch` (dry runs included) Claude reads
  `entry/CLAUDE.local.md` from disk again and runs `whoami`. It writes only when the file is
  valid, the mode is allowed, and `whoami`'s `userId` and `email` both match a listed account.
  Otherwise it writes nothing and says what does not match; read-only commands still work. Every
  preview and write report starts with `Účet: TEST – <email>` or `Účet: REAL – <email>`.
- **Switching accounts is the owner's job**: run `tool\ledger.cmd login` (or `login --google`)
  in a terminal, then edit `entry/CLAUDE.local.md`. The change takes effect at the next write,
  also in a running session. Claude never runs `login` or `logout` and never creates or edits
  `entry/CLAUDE.local.md`.
- No local file (a new PC or a fresh clone) means no writes until the owner creates it.

## Preferences

Decided in [ADR-0015](decisions/0015-local-entry-preferences.md). The repository is public and
every user has their own Spendee account, so committed files in `entry/` hold only generic
rules. Everything specific to one account lives in `entry/preferences.md` (gitignored):

- **What**: the default wallet, the cash wallet, which card goes to which wallet, words, shops
  and receipt items to categories, words and shops to payment sources, other defaults. The
  payment sources themselves, the joint account and the default source per wallet are in the
  registry of the local record store (`ledger source list`,
  [ADR-0018](decisions/0018-payment-source-registry.md)), not in this file. The structure is in the committed template
  `entry/preferences.example.md`, which has placeholders instead of names.
- **How it is used**: the `spendee-entry` skill reads it at the start of a session. It holds
  hints only; the live `wallets` and `categories` output wins, and a hint that names something
  that does not exist is ignored. A `Set up for:` email that differs from `whoami` is pointed out.
- **Guided setup**: when the file is missing, Claude offers it once ("nastav preference" starts
  it any time). It reads the account with `whoami`, `wallets` and `categories` only (no write, no
  dry run, no `login`), plus `labels` and `source list`; asks about wallets, cards and words
  that point to a payment source, names wallets without a default source, proposes
  a mapping of the template's word groups to the account's categories, writes the file and
  shows a short summary.
- **Who edits it**: the owner, and Claude whenever the owner states a lasting preference
  ("zapamatuj si…") or agrees to remember a correction. Claude reports each change in one line;
  there is no approval per change. `entry/CLAUDE.local.md` (the account lock) stays owner-only.

## Entry records

Decided in [ADR-0011](decisions/0011-entry-record-store.md),
[ADR-0018](decisions/0018-payment-source-registry.md) and
[ADR-0019](decisions/0019-record-entries-on-create.md); the skill implements it (TREK-88).
Every entry also gets a record in the local store on the PC (`%APPDATA%\spundee\records`),
filled through the `record` object of each `create` input item:

- **Payment source**: from the dictation, a receipt or a `preferences.md` hint, else the
  wallet's default from `source list`; with no default and no hint Claude asks. The owner can
  leave it empty.
- **Joint**: follows the source; `jointOverride` only when the owner says otherwise. No shares,
  no payer.
- **Payee** and **receipt photos**: the photo path is the one Claude Code reports for the image
  (phone over Remote Control: `%USERPROFILE%\.claude\uploads\...`; desktop app:
  `%TEMP%\claude\...\images\...`). Without a reported path Claude says so and offers to resend
  from the phone or attach later with `record attach`. Claude never reads session transcripts.
- **Foreign currency**: Spendee gets the CZK amount the owner chose; the record keeps the
  original currency, amount and rate. Claude never looks up a rate.
- **Shared-expense apps**: case A (someone paid for the owner) records the owner's share paid
  from the app; case B (the owner paid for others) records the share, the whole `paidAmount` and
  the app as `settlementSource`.
- Not stored: the dictation text and receipt line items.

The dry run resolves the record data, and the preview or write report shows it under each line. Later changes (`record attach`, `record update`, `source add|update|retire`) are
local writes with their own dry run, preview and yes.

## Permissions

`entry/.claude/settings.json` sets three lists for the ledger CLI, each in the PowerShell form
(`..\tool\ledger.cmd ...`) and the Bash form (`../tool/ledger.cmd ...`):

| List | Commands | Why |
|---|---|---|
| `allow` | `whoami`, `wallets`, `categories`, `labels`, `list`, `batches`, `record list`, `record show`, `source list` | Read-only; no prompt. |
| `allow` | `create` | Ordinary entries are written without a prompt. The CLI refuses an account that is not confirmed (ADR-0026). |
| `ask` | `confirm-account` | The owner confirms an account once; stored in `%APPDATA%\spundee\confirmed-account.json`. |
| `ask` | `delete`, `undo-batch`; the local writes `record attach`, `record detach`, `record update`, `record delete`, `record repair`, `source add`, `source update`, `source retire`; `backup run`, `backup restore` | The tool-permission prompt is a second safeguard after the chat yes. |
| `deny` | `login`, `logout` | Only the owner logs in, in their own terminal. |

The `ask` rules are explicit on purpose. Without them, these commands would also prompt (it is not
allowed), but a "don't ask again" click saves an `allow` rule to
`entry/.claude/settings.local.json`, and the prompt would be gone for good. Ask rules take
precedence over allow rules, so the prompt stays even after such a click. To remove the prompt
on purpose, the owner has to change the committed `entry/.claude/settings.json`.
`test/entry_workspace_test.dart` checks that the ask and deny rules are present.

The rules match only the relative forms `..\tool\ledger.cmd` (PowerShell) and
`../tool/ledger.cmd` (Bash), which the skill uses. Another spelling (an absolute path, or
`ledger.exe` directly) is not matched by them; it is not allowed either, so it still prompts,
but a "don't ask again" click on such a form would not be overridden.

## Isolation: what Claude Code loads and how `entry/` stops it

Verified on 2026-11-30 with Claude Code 2.1.330 on Windows, by running `claude -p "/context"`
(works without a model call) in `entry/` with and without `entry/.claude/settings.json`, in
both layouts: the main checkout (repository root folder `spundee`) and a git worktree under
`.claude/worktrees/<name>/`. The main-checkout layout was checked in a throwaway repository
with a root `CLAUDE.md`, `CLAUDE.local.md`, a root skill and a root `SessionStart` hook.

| Item | Default behaviour in `entry/` | Setting in `entry/.claude/settings.json` | Result |
|---|---|---|---|
| Root `CLAUDE.md`, `CLAUDE.local.md` | Loaded: Claude Code reads `CLAUDE.md` files from the working directory up to the git root. | `claudeMdExcludes`: `**/!(entry\|.claude)/CLAUDE.md` and the same for `CLAUDE.local.md` (picomatch globs against absolute paths; they match any such file whose folder is not `entry` or `.claude`). | Only `entry/CLAUDE.md` is loaded. The user's own `~/.claude/CLAUDE.md` would still load (its folder is `.claude`). |
| Root skills (`.claude/skills/*`) | Loaded: project skills are read from every `.claude/skills` from the working directory up to the git root. There is no setting to stop the walk. | `skillOverrides`: `"off"` for each root skill (`orchestrate`, `task-start`, `task-finish`, `verify-app`), which hides it from both the model and the `/` menu. | Root skills are gone; `spendee-entry` is listed. `test/entry_workspace_test.dart` fails when a new root skill is added without an override. |
| Root hooks (`.claude/settings.json` `hooks`) | **Not loaded.** Project settings come only from `<working directory>/.claude/settings*.json`; parent folders' settings are not read. Same for the root permissions and the Trekker plugin enabled there. | None needed. | The root `SessionStart` hook ran in a session at the root and did not run in `entry/`. |
| Auto-memory | Loaded from the project's memory folder (`~/.claude/projects/<repo>/memory/`, which holds development notes). | `"autoMemoryEnabled": false`. | No memory files. |

Not isolated, by design: user-level settings, user skills and plugins (`~/.claude`), and the
skills that ship with Claude Code. They belong to the owner's Claude setup, not to the
repository. To trim them for entry sessions, use `entry/.claude/settings.local.json`
(gitignored), for example `enabledPlugins` with `false` values.

**Re-verify after a Claude Code upgrade**: run `claude -p "/context"` in `entry/` (the desktop
app's `claude.exe` lives under `%LOCALAPPDATA%\Claude-Data\...\claude-code\<version>\`) and
check the *Memory Files* section lists only `entry\CLAUDE.md` and the *Skills* section has no
project skill other than `spendee-entry`.

## End-to-end check (2026-11-30, test account)

Run by following the skill step by step with the CLI from `entry/` (a model-driven session from
the phone is TREK-70):

1. Seed batch with two existing transactions (Albert 189.90 on 28 Nov, "Restaurace" 245 on
   30 Nov).
2. Dictation equivalent: Albert 189.90 yesterday, Lokál 245 today, Bolt 312 the day before
   yesterday. `list` over 26 Nov to 2 Dec gave the three groups: Albert *already there*
   (same amount, payee in the note, 1 day apart), Lokál *unsure* (same amount, different
   payee), Bolt *missing*.
3. Input file with ids, `create --dry-run` preview (Czech notes round-trip correctly), `create`
   reported the batch id, `list --batch` showed both, `undo-batch --dry-run` then `undo-batch`
   deleted both, a repeated undo reported `alreadyGone`.
4. Single `delete --dry-run` then `delete` on a one-off transaction.
5. `create` with the name `Gifts` failed with `ambiguous_category` (it exists as income and
   expense), which is why the skill always uses category ids.

After the PR #10 rework (batch `status`, `undoneAt`, `write_unknown` and the other new error
codes), a short recheck passed: dry run, create, `list --batch` with `status: committed`,
`undo-batch`, then `list --batch` with `undoneAt` and the transaction under `missing`, and
`file_not_found` for a missing input file. `write_unknown` cannot be triggered on purpose; the
skill's handling of it follows the contract in `packages/spundee_ledger/README.md`.

All test transactions were deleted; the test account is back to its previous state.

## Entry record check (2026-12-07, fixtures)

TREK-88 checked the skill's record steps with the ledger CLI against the fake Spendee backend
and a temporary record store and attachment folder (the package test harness, made-up data;
the PC's CLI was logged in to the real account, so nothing ran against Spendee):

1. `source add` of a card (default of the cash wallet), an app (`other`) and a joint account;
   `source list` returned the card under `defaults`.
2. One skill-shaped input file with five items: an expense with source, payee and a JPEG under
   an `uploads` path; case B (`paidAmount` 1200, share 400, `settlementSource` the app); a
   foreign-currency expense (45 EUR × 25.12 = 1 130.40 CZK) with `jointOverride: true` and no
   source; case A (source the app); a transfer with a source. The dry run showed every `record`
   as the preview needs it (`paidAmount` and `original.amount` are signed like `amount`, which
   the skill shows unsigned) and copied no file.
3. `create` wrote the batch; `record list --batch` showed five `committed` records.
4. `record attach` (dry run, then real) linked a PNG from an `images` path later;
   `record update --joint yes --dry-run` showed the change; `record show` listed both files.
5. `undo-batch` reported `recordsUndone: 5`; `record list --batch --deleted` showed them
   `undone`.

**Still to do with the owner** (needs the Spendee test account logged in, which only the owner
can do): the same flow in an entry session from the phone over Remote Control, with a receipt
photo sent from the phone, a dry run, a write, `record show` with the attachment, then
`undo-batch`.
