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
- Record dispatch: `trekker comment add <id> -a orchestrator -c "Dispatched <how/when>"`.

## Review and merge

- `gh pr list`, `gh pr checks <n>`, `gh pr diff <n>`; run `/code-review` for non-trivial PRs.
- Merge only with green CI and the user's go-ahead (merge commit: `gh pr merge --merge`, never squash).
- After merge: `trekker task update <id> -s completed`, pull `main`, re-check `trekker ready`.

## Session end

Leave a short status in chat: done, in progress (with PR links), next ready tasks.
