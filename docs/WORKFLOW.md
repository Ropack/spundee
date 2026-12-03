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
3. Start a review session for every finished PR, unless it decides the PR is small and
   low-impact enough to skip review (see *Skipping review for small changes*), and a rework
   session when the review requests changes. Merge approved PRs automatically when nothing needs the owner (see step 4 of
   *Review and handoff*), close their tasks and clean up their worktrees and branches.
4. Never implement feature code itself. Small doc/backlog edits are fine.

### Task session (own worktree, own branch)

Uses `task-start` at the beginning and `task-finish` at the end. Each task session works in
exactly **one role** ([ADR-0003](decisions/0003-role-based-sessions-and-review.md)):

| Role | Does | Typical output |
|---|---|---|
| Researcher | Spikes, API investigation, option comparison | `docs/research/*.md`, ADR draft |
| Designer | UX flows, screen specs, visual design | Spec in `docs/`, mockups |
| Backend | Data model, DB, repositories, sync, integrations, server code | Code + tests |
| Frontend | Screens, widgets, state, navigation | Code + widget tests |
| Reviewer | Reviews one PR; writes no feature code | Review comment, verdict |

A piece of work that needs several roles is not one task: the orchestrator splits it into one
task per role, linked with dependencies (for example design, then backend, then frontend).
No large task is done in a single session.

1. `task-start <TREK-id>`: read the task and its comments, set status `in_progress`,
   create branch `<type>/<trek-id>-<slug>` (e.g. `feat/trek-12-add-transaction-form`).
   It also marks the session for the task's cost (see *Cost per task*).
2. Implement only what the task describes. Found extra work? Create a new Trekker task
   (linked to the epic, with a dependency if needed) instead of expanding scope.
3. Write/adjust tests. Run format, analyze, test.
4. `task-finish`: commit, push, open PR (`Closes TREK-<id>` in body), add a Trekker handoff
   comment (what changed, decisions, follow-ups, how to verify) and a `Cost:` comment, and
   leave the task `in_progress`. It becomes `completed` when the approved PR is merged (step 4
   of *Review and handoff*).

### Choosing the model

Not every session needs Opus. Whoever launches a session or subagent (task, review, rework)
picks its model from the task ([ADR-0008](decisions/0008-choose-model-per-session.md)):

| Model | Use for |
|---|---|
| Opus | Deeper analysis or complex tasks: research, architecture, data model, sync, integrations, tricky bugs, reviews of complex or risky changes |
| Sonnet | Straightforward implementation with clear acceptance criteria; routine reviews and rework |
| Haiku | Really simple tasks: mechanical edits, renames, config or docs tweaks, lookups |

When unsure, pick the stronger model. Record the model in the dispatch comment. A session that
finds its task harder than expected writes a `Checkpoint:` comment and asks to be relaunched on
a stronger model.

## Review and handoff

Code is always reviewed by a different session than the one that wrote it. The one exception
is a small, low-impact PR for which the orchestrator skips the review (see *Skipping review for
small changes* below).

1. **Implement** — the author session opens the PR, writes a `Handoff:` comment and tags the
   task `needs-review`.
2. **Review** — a new session in the reviewer role reads the task, its comments and the PR
   diff (and runs `/code-review`), then writes a `Review:` comment with the findings and the
   full SHA of the reviewed PR head (`gh pr view <n> --json headRefOid`), and sets the tag to
   `approved` or `changes-requested`. The reviewer does not fix the code.
   Every PR gets a new reviewer session: never send a PR to an existing reviewer session of
   another task. A re-review after rework of the same task may reuse that task's reviewer
   session. This keeps cost attributable per task (the session marks only one task, see
   *Cost per task*), keeps the context small and keeps each review independent.
3. **Rework** — on `changes-requested`, a new session takes the task, addresses the relevant
   findings on the same branch, writes a `Rework:` comment (what was fixed, what was declined
   and why) and tags `needs-review` again. Repeat from step 2.
4. **Merge** — approved PRs are merged automatically, without asking the owner, when nothing
   needs their attention ([ADR-0007](decisions/0007-merge-approved-prs-automatically.md)).
   All of these must hold:
   - a reviewer session (not the author) tagged the task `approved`, with no later rework
     waiting for review, or the orchestrator recorded `Review: skipped` for the PR (see
     *Skipping review for small changes*);
   - the PR head is the approved commit: the SHA in the `Review:` comment (or the skip
     record), or that commit followed only by clean merges of `main`;
   - CI is green on the PR head (`gh pr checks <n>`);
   - the PR is mergeable: no conflicts, and the branch is up to date with `main` (branch
     protection is strict);
   - the task has no open TBDs and no owner decision waiting;
   - the change is not risky (destructive data migrations, security or credentials handling,
     the shared Flutter SDK, repository or CI settings, anything else hard to undo).

   When the branch is behind `main` (`mergeStateStatus` is `BEHIND`), run
   `gh pr update-branch <n>` and wait for CI. A merge of `main` with no other changes (no
   conflict resolution, no extra edits) keeps the approval. Any other new commit, including a
   CI fix or a conflict resolution, needs a new review: tag the task `needs-review`. The
   `orchestrate` skill lists the commands that check this.

   Then the session that sees the approval (usually the orchestrator) runs
   `gh pr merge <n> --merge --match-head-commit <head-sha>` with the head it has just checked,
   sets the task `completed` with a `Merged:` comment, posts the final `Cost:` comment (see
   *Cost per task*), and removes the task's worktree
   (junction first, see *Worktrees and Trekker*) and branch.

   Ask the owner only when a `changes-requested` loop stalls, CI fails and the fix is not
   obvious, the PR has conflicts that need a judgement call, an owner decision or TBD is open,
   or the change is risky.

The Trekker task is the only handoff channel. A session must be able to continue from the task
description, its comments, the PR and the docs alone, never from another session's chat.
Comments start with their kind (`Handoff:`, `Review:`, `Rework:`, `Checkpoint:`, `Decision:`, `Merged:`, `Cost:`)
and state the current state of the task and the next step.

Research and design tasks follow the same loop: a reviewer session reviews the document. Owner
or orchestrator acceptance does not replace the `approved` tag. A document that needs the
owner's acceptance, or leaves a decision to the owner, counts as an open owner decision and
blocks automatic merge.

### Skipping review for small changes

The orchestrator may skip the separate review session for a PR that is very small and/or where
a mistake would have low impact ([ADR-0013](decisions/0013-skip-review-for-small-changes.md)).
No extra process: the orchestrator decides.

- **Who and when**: only the orchestrator, after reading the finished PR's diff. It may note the
  intent at dispatch, but decides on the PR. The author session never skips its own review.
- **Fits**: typo or wording fixes, small docs tweaks, trivial config changes, a one-line fix
  with an obvious test.
- **Never skip** when the change touches security, credentials or login; Spendee writes or
  Spendee account handling; entry permissions (`entry/.claude/settings.json`, the account line
  in `entry/CLAUDE.md`); the data model or migrations; or personal data. When in doubt, review.
- **Record**: one comment,
  `Review: skipped by orchestrator at <full head SHA>. Reason: <why>.`, and tag the task
  `approved`.
- **Merge**: the conditions of step 4 still apply. The orchestrator has read the diff, CI is
  green and the PR is `CLEAN`. A new commit other than a clean merge of `main` needs a new
  decision (a new skip record or a normal review).

### Cost per task

What a task cost in Claude usage is recorded automatically
([ADR-0014](decisions/0014-track-claude-usage-cost-per-task.md)). It is the theoretical API price
(as `/cost` shows it), summed over all sessions of the task, not the subscription bill.

- **Recording**: a quiet, asynchronous `Stop` hook (`.claude/settings.json`) runs
  `dart tool/task_cost.dart record` after every turn. It keeps token totals per session and
  model (subagents included) in a ledger outside git, `~/.claude/spundee-cost/`. Nothing to do.
- **Attribution**: a session counts for the task named by its `trek-<n>` branch. Every session
  that works on a task also runs `dart tool/task_cost.dart mark TREK-<id>` at its start
  (`task-start` does it; the orchestrator puts it first in every review and rework prompt), so
  sessions in the main checkout or on another branch count too.
- **Report**: `dart tool/task_cost.dart report TREK-<id>` prints one line,
  `Cost: $X.XX (N sessions; <model> $Y.YY, ...). Theoretical API price.` (`-v` lists sessions).
  `task-finish` posts it as a `Cost:` comment when the PR opens, and the orchestrator posts the
  final figure after merge.
- **Prices**: `tool/task_cost/pricing.json` (USD per million tokens per model). A model missing
  there shows as "price unknown"; add it from Anthropic's pricing page.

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
- **Tags**: area (`data`, `sync`, `ui`, `infra`, `docs`) and type (`feat`, `fix`, `chore`, `refactor`, `test`),
  plus the review state while a PR is open (`needs-review`, `changes-requested`, `approved`).
- **Unknowns**: a feature-level task may carry *TBD* items. They are settled with the owner and
  the task is split into implementation-sized tasks before any session implements it.
- **Epics**: one per feature area or milestone (e.g. `M0 Setup`, `M1 MVP: Transactions`).
- **Comments**: every session leaves at least one comment on its task before it ends —
  progress checkpoint or final handoff. Before context compaction, add a checkpoint comment.

## Git

- `main` is protected; all changes go through PRs, merged with a **merge commit**
  (`gh pr merge --merge`). No squash and no rebase merge: the branch's atomic commits stay in
  history, grouped under the merge commit of their PR.
- Branch names: `<type>/<trek-id>-<slug>`.
- Commits: Conventional Commits (`feat:`, `fix:`, `chore:`, `docs:`, `refactor:`, `test:`),
  referencing the task: `feat: add transaction form (TREK-12)`.
- Commits are **atomic**: one logical change per commit, which builds and passes tests on its
  own. Keep refactors, formatting, generated code and behavior changes in separate commits.
  The message says why, not only what.
- Every change to the project is recorded: code in git, decisions in ADRs, state and context
  in Trekker, lasting knowledge in `docs/`.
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

- Before removing a worktree, remove the junction first (this removes the link only):
  - PowerShell: `cmd /c rmdir "<worktree>\.trekker"`
  - Git Bash: `cmd //c rmdir "<worktree>\.trekker"`. With a single slash, Git Bash rewrites
    `/c` as a path: the junction stays and the command still exits with code 0.

  Never run a recursive delete on a worktree's `.trekker`.
- The DB is not in git. Backups: `trekker` state can be exported with
  `trekker --toon list` into `docs/` if a snapshot is ever needed.

## Communication style

Chat in caveman mode (full) by default. Written artifacts (code, docs, commits, PRs, Trekker
text) in normal English.
