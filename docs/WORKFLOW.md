# Workflow

Work is done by Claude sessions that each focus on **one task**. A single *orchestrator*
session plans and dispatches; *task sessions* implement. Everything is recorded in Trekker so
any new session can pick up without chat history.

## Roles

### Orchestrator session (main checkout, `main` branch)

Uses the `orchestrate` skill. Responsibilities:

1. Keep the backlog healthy: epics per feature area, small tasks (≤ ~half a day of work, one PR),
   clear descriptions with acceptance criteria, dependencies (`trekker dep add`).
2. Decide what is next (`trekker ready`), and start task sessions — one per task, each in its own
   git worktree (Claude desktop "new session in worktree", or a subagent with worktree isolation).
3. Review finished PRs (or run `/code-review`), merge, and confirm tasks are closed.
4. Never implement feature code itself. Small doc/backlog edits are fine.

### Task session (own worktree, own branch)

Uses `task-start` at the beginning and `task-finish` at the end.

1. `task-start <TREK-id>`: read the task and its comments, set status `in_progress`,
   create branch `<type>/<trek-id>-<slug>` (e.g. `feat/trek-12-add-transaction-form`).
2. Implement only what the task describes. Found extra work? Create a new Trekker task
   (linked to the epic, with a dependency if needed) instead of expanding scope.
3. Write/adjust tests. Run format, analyze, test.
4. `task-finish`: commit, push, open PR (`Closes TREK-<id>` in body), add a Trekker handoff
   comment (what changed, decisions, follow-ups, how to verify), set status to `completed`
   once the PR is merged (or leave `in_progress` with a "PR open: <url>" comment until merged).

## Decision records

Every important decision (library/backend choice, data model, sync, app-wide conventions,
scope, process) is documented as a decision record in [`docs/decisions/`](decisions/README.md).

- **Before deciding**, review the decision index and all related previous records. The new
  record lists them under *Related decisions* and stays consistent with them or explicitly
  supersedes them. Never contradict an accepted record silently.
- Accepted records are not rewritten; a changed decision gets a new record that supersedes the old one.
- The record is committed in the same PR as the change it justifies and mentioned in the PR body
  and the Trekker handoff comment.

## Task conventions

- **Title**: imperative, specific. "Add transaction form with amount + category".
- **Description**: context, acceptance criteria (checklist), out-of-scope notes, links to docs.
- **Priority**: 0 = critical … 5 = someday. Default 2.
- **Tags**: area (`data`, `sync`, `ui`, `infra`, `docs`) and type (`feat`, `fix`, `chore`, `refactor`, `test`).
- **Epics**: one per feature area or milestone (e.g. `M0 Setup`, `M1 MVP: Transactions`).
- **Comments**: every session leaves at least one comment on its task before it ends —
  progress checkpoint or final handoff. Before context compaction, add a checkpoint comment.

## Git

- `main` is protected; all changes go through PRs. Squash-merge.
- Branch names: `<type>/<trek-id>-<slug>`.
- Commits: Conventional Commits (`feat:`, `fix:`, `chore:`, `docs:`, `refactor:`, `test:`),
  referencing the task: `feat: add transaction form (TREK-12)`.
- CI (GitHub Actions) must be green before merge.

## Upgrading Flutter

The Flutter version is pinned in `pubspec.yaml` (`environment.flutter`) and CI reads it from
there ([ADR-0004](decisions/0004-pin-flutter-version.md)). New stable releases do not reach CI
by themselves. To upgrade, create a Trekker task and in its session:

1. `flutter upgrade` (or `git -C C:\dev\flutter checkout <version>` for a specific release).
   This changes the SDK shared by all worktrees.
2. Set `environment.flutter` in `pubspec.yaml` to the new exact version (`flutter --version`).
3. `flutter pub get`, then fix everything `flutter analyze` and `flutter test` report
   (deprecations, breaking changes; see the Flutter release notes).
4. Open the PR as usual. After it merges, other open branches rebase onto `main`.

## Worktrees and Trekker

The Trekker DB lives only in the main checkout (`C:\dev\spundee\.trekker`, gitignored).
Worktrees get a directory junction `.trekker` pointing to it, created by
`.claude/hooks/session-start.ps1`. So all sessions share one DB.

- Before removing a worktree, remove the junction first: `cmd /c rmdir <worktree>\.trekker`
  (removes the link only). Never run a recursive delete on a worktree's `.trekker`.
- The DB is not in git. Backups: `trekker` state can be exported with
  `trekker --toon list` into `docs/` if a snapshot is ever needed.

## Communication style

Chat in caveman mode (full) by default. Written artifacts (code, docs, commits, PRs, Trekker
text) in normal English.
