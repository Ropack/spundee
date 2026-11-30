# Entry workspace (`entry/`)

The `entry/` folder is the working directory for Claude sessions that record Spendee
transactions from dictation or receipt photos
([ADR-0006](decisions/0006-claude-chat-as-entry-engine.md)). It holds only what those sessions
need and is isolated from the app-development setup of this repository.

| File | Purpose |
|---|---|
| `entry/CLAUDE.md` | Instructions for entry sessions: hard rules (test account only, no write without an explicit yes, ledger only through `..\tool\ledger.cmd`, no development work). |
| `entry/.claude/skills/spendee-entry/SKILL.md` | The entry procedure: extract, duplicate check (±2 days, three groups), dry-run preview, explicit yes, write, batch id, undo. |
| `entry/mapping.md` | Hints: the owner's usual wallets and Czech words to categories. Editable by the owner. |
| `entry/.claude/settings.json` | Isolation settings (below) and permissions for the read-only ledger commands. |
| `entry/.tmp/` | Temporary `create` input files (gitignored). |

## Using it

1. The owner signs in once in a terminal: `tool\ledger.cmd login` (test account).
2. Start a Claude Code session with `entry\` as the folder (desktop app: new session, choose the
   `entry` folder; terminal: `cd entry` then `claude`). For the phone, enable Remote Control on
   that session.
3. Dictate or send a photo. Claude shows a duplicate report and a preview, writes only after an
   explicit yes, and reports the batch id. "Vrať to" undoes the batch.

Read-only ledger commands (`whoami`, `wallets`, `categories`, `list`, `batches`) are allowed
without a prompt. `create`, `delete` and `undo-batch` still ask for tool permission, which is a
second safeguard after the chat yes. `login` and `logout` are denied.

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
