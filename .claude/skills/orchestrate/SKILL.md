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
  tasks, **Sonnet** for straightforward implementation and routine reviews, **Haiku** for
  really simple tasks. When unsure, pick the stronger model. Set it on the session or subagent
  (`model`), or tell the user which model to pick when they open the session.
- Record dispatch: `trekker comment add <id> -a orchestrator -c "Dispatched <how/when>, model <model>"`.

## Review and merge

- Every PR is reviewed by a separate reviewer session (see `docs/WORKFLOW.md`, *Review and handoff*).
- `gh pr list`, `gh pr checks <n>`, `gh pr view <n> --json mergeable,mergeStateStatus`.
- **Merge automatically, without asking the user**, when all hold (ADR-0007):
  - the task is tagged `approved` by a reviewer session (not the author), no rework pending;
  - CI is green;
  - the PR is mergeable (no conflicts);
  - no open TBDs or owner decisions on the task (`trekker comment list <id>`);
  - the change is not risky (destructive data migration, security/credentials, shared Flutter
    SDK, repository or CI settings, anything hard to undo).
- Merge steps:
  1. `gh pr merge <n> --merge` (merge commit, never squash or rebase).
  2. `trekker task update <id> -s completed` and
     `trekker comment add <id> -a orchestrator -c "Merged: PR #<n> merged as <sha>. Task completed."`
  3. Remove the worktree: `cmd /c rmdir <worktree>\.trekker` first (junction only), then
     `git worktree remove <worktree>`; delete the branch locally (`git branch -d <branch>`)
     and on the remote if it still exists.
  4. `git pull` on `main`, re-check `trekker ready`.
- Ask the user only for: a `changes-requested` loop that stalls, failing CI without an obvious
  fix, conflicts needing judgement, an open owner decision or TBD, or a risky change.

## Session end

Leave a short status in chat: done, in progress (with PR links), next ready tasks.
