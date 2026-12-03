---
name: task-start
description: Start work on one Trekker task in this session - load context, mark in progress, create branch. Use at the beginning of every task session ("start TREK-12", "pick next task").
---

# task-start

Argument: a Trekker task id (e.g. `TREK-12`). If missing, run `trekker ready` and pick the
highest-priority unblocked task; tell the user which one.

1. **Check environment**
   - `git status` must be clean. If not, stop and report.
   - If this checkout is a worktree, `.trekker` must exist (junction from the SessionStart hook).
     If missing, create it: `cmd /c mklink /J .trekker <main checkout>\.trekker`
     (main checkout = parent of `git rev-parse --path-format=absolute --git-common-dir`).
2. **Load context**
   - `trekker task show <id>` and `trekker comment list <id>`.
   - Read its epic, and dependencies. If a dependency is not `completed`, stop and report.
   - Read docs relevant to the task (`docs/ARCHITECTURE.md` always; `docs/PRODUCT.md` for features).
   - Read the decision index `docs/decisions/README.md` and every record related to the task.
     Work must follow accepted decisions; if the task needs a new or changed decision, write a
     record (see the index for the process) after reviewing the related previous ones.
3. **Claim**
   - `trekker task update <id> -s in_progress`
   - `trekker comment add <id> -a claude -c "Started. Plan: <2-4 bullet plan>"`
   - `dart tool/task_cost.dart mark <id>` counts this session's Claude usage for the task
     (`docs/WORKFLOW.md`, *Cost per task*).
4. **Branch**
   - `git fetch origin` then branch from `origin/main`:
     `git switch -c <type>/<id-lowercase>-<short-slug> origin/main`
     (type = feat | fix | chore | docs | refactor | test).
5. Summarize to the user: task, plan, acceptance criteria. Then implement.

Scope rule: implement only this task. New findings become new Trekker tasks
(`trekker task create ... -e <epic>`, plus `trekker dep add` if blocking).
