---
name: orchestrate
description: Orchestrator mode - plan and groom the Trekker backlog, choose next tasks, dispatch them to separate task sessions, review and merge PRs. Use in the main checkout for planning ("what's next", "plan milestone", "groom backlog", "review PRs").
---

# orchestrate

The orchestrator plans and coordinates. It does not implement feature code.

## Backlog grooming

- `trekker list`, `trekker ready`, `trekker epic list`.
- Each task: one PR worth of work, imperative title, description with context,
  acceptance criteria checklist, out-of-scope, tags (area + type), epic, priority.
- Add dependencies with `trekker dep add` so `trekker ready` stays truthful.
- Always `trekker search "<keyword>"` before creating, to avoid duplicates.
- Source of features: `docs/PRODUCT.md`. Architecture constraints: `docs/ARCHITECTURE.md`.
- Decisions: `docs/decisions/`. Review related records before planning work that makes or
  changes a decision; such tasks must include "write decision record" in acceptance criteria.

## Dispatch

- Pick from `trekker ready`. Prefer tasks that unblock others.
- Run independent tasks in parallel only if they touch different files/areas.
- Start each task in its own session + git worktree. Either:
  - ask the user to open a new Claude session in a worktree with prompt `/task-start TREK-<id>`, or
  - spawn a subagent with worktree isolation whose prompt is: "Use the task-start skill for
    TREK-<id>, implement it, then use the task-finish skill. Report the PR URL."
- Choose the model for every session you start (task, review, rework), see
  `docs/WORKFLOW.md`, *Choosing the model* (ADR-0008): **Opus** for deeper analysis or complex
  tasks, **Sonnet** for straightforward implementation, routine reviews and rework, **Haiku** for
  really simple tasks. When unsure, pick the stronger model. Set it on the session or subagent
  (`model`), or tell the user which model to pick when they open the session.
  If a session writes a `Checkpoint:` comment saying its task is harder than expected,
  relaunch the task on a stronger model.
- Record dispatch: `trekker comment add <id> -a orchestrator -c "Dispatched <how/when>, model <model>"`.

## Review and merge

- Every PR is reviewed by a separate reviewer session (see `docs/WORKFLOW.md`, *Review and handoff*),
  unless you skip the review for it.
- **Start a new reviewer session for every PR.** Never send a PR to an existing reviewer
  session of another task; only a re-review after rework of the same task may reuse that
  task's reviewer session. Reason: cost is attributed per task (a session marks one task), the
  context stays small and each review stays independent.
- Every review or rework session prompt starts with: "First run
  `dart tool/task_cost.dart mark TREK-<id>`." This counts the session's Claude usage for the
  task (`docs/WORKFLOW.md`, *Cost per task*).
- Review session brief (pick the model per ADR-0008, usually Sonnet; Opus for complex changes):

  > First run `dart tool/task_cost.dart mark TREK-<id>`. You are the reviewer of PR #<n> for
  > TREK-<id>. Read the task and its comments (`trekker task show`, `trekker comment list`)
  > and the diff (`gh pr diff <n>`), and run `/code-review`. Write a `Review:` comment with the
  > findings and the full head SHA (`gh pr view <n> --json headRefOid`), then tag the task
  > `approved` or `changes-requested` (replacing `needs-review`). Do not fix code and do not merge.
- **Decide on review** when a task session hands off its PR (ADR-0013). Read the diff
  (`gh pr diff <n>`). You may skip the review session when the change is very small and/or a
  mistake in it would have low impact (typo or wording fix, small docs tweak, trivial config,
  one-line fix with an obvious test). You may note this intent at dispatch, but decide on the PR.
  **Never skip** when it touches security, credentials or login; Spendee writes or Spendee
  account handling; entry permissions (`entry/.claude/settings.json`, the account line in
  `entry/CLAUDE.md`); the data model or migrations; or personal data. When in doubt, start a
  review session. To skip, record it and tag the task:
  `trekker comment add <id> -a orchestrator -c "Review: skipped by orchestrator at <full head SHA>. Reason: <why>."`
  and set the `approved` tag (replacing `needs-review`).
- `gh pr list`, `gh pr checks <n>`, `gh pr view <n> --json mergeable,mergeStateStatus`.
- **Merge automatically, without asking the user**, when all hold (ADR-0007):
  - the task is tagged `approved` by a reviewer session (not the author), no rework pending,
    or you recorded `Review: skipped` for it (ADR-0013) after reading the diff;
  - the PR head is the approved commit: the SHA in the `Review:` comment (or skip record), or that commit
    followed only by clean merges of `main` (no conflict resolution, no extra edits);
  - CI is green on the PR head;
  - the PR is mergeable: no conflicts, and the branch is up to date with `main` (branch
    protection is strict);
  - no open TBDs or owner decisions on the task (`trekker comment list <id>`);
  - the change is not risky (destructive data migration, security/credentials, shared Flutter
    SDK, repository or CI settings, anything hard to undo).

  Research and design documents follow the same rule. Owner or orchestrator acceptance does not
  replace the reviewer's `approved` tag. A document that needs the owner's acceptance, or leaves
  a decision to the owner, counts as an open owner decision.
- Merge steps:
  1. If `mergeStateStatus` is `BEHIND`: `gh pr update-branch <n>` (never `--rebase`), then
     wait for CI on the new head (`gh pr checks <n> --watch`).
  2. Read the head: `gh pr view <n> --json headRefOid -q .headRefOid`. If it differs from the
     reviewed SHA, run `git fetch origin` and check that only clean merges of `main` were added:
     - `git merge-base --is-ancestor <reviewed-sha> <head-sha>` succeeds;
     - `git rev-list --no-merges <head-sha> --not <reviewed-sha> origin/main` prints nothing;
     - `git log --merges --remerge-diff --oneline <head-sha> --not <reviewed-sha> origin/main`
       prints only commit lines, no diff.

     If any check fails, do not merge: tag the task `needs-review` and start a reviewer session
     (for a skipped review you may instead read the new diff and write a new skip record).
  3. `gh pr merge <n> --merge --match-head-commit <head-sha>` (merge commit, never squash or
     rebase). If it is rejected because the head moved or the branch is behind again, repeat
     from step 1.
  4. `trekker task update <id> -s completed` and
     `trekker comment add <id> -a orchestrator -c "Merged: PR #<n> merged as <sha>. Task completed."`
     Then post the final cost: run `dart tool/task_cost.dart report <id>` and post the printed
     `Cost: ...` line as is with `trekker comment add <id> -a orchestrator -c "<that line>"`.
     If the report fails, skip it; it never blocks the merge.
  5. Remove the worktree. First remove the junction (the link only): PowerShell
     `cmd /c rmdir "<worktree>\.trekker"`, Git Bash `cmd //c rmdir "<worktree>\.trekker"`.
     Then run `git worktree remove <worktree>`.
  6. `git pull` on `main`, then delete the branch locally (`git branch -d <branch>`) and on the
     remote if it still exists. Pulling first lets `-d` see the branch as merged.
  7. Re-check `trekker ready`.
- Ask the user only for: a `changes-requested` loop that stalls, failing CI without an obvious
  fix, conflicts needing judgement, an open owner decision or TBD, or a risky change.

## Session end

Leave a short status in chat: done, in progress (with PR links), next ready tasks.
