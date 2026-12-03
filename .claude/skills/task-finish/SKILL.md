---
name: task-finish
description: Finish the current Trekker task - verify, commit, push, open PR, write handoff comment. Use when implementation of the session's task is done ("finish task", "open PR", "wrap up").
---

# task-finish

1. **Verify** (all must pass; fix and repeat if not):
   - `dart format --set-exit-if-changed .`
   - `flutter analyze`
   - `flutter test`
   - For UI changes, use the `verify-app` skill for a quick run and screenshot.
2. **Check acceptance criteria** from `trekker task show <id>`. List any unmet item; do not
   claim done if something is missing.
3. **Decision records**: if the task made an important decision, make sure a record exists in
   `docs/decisions/` (related previous records reviewed and referenced, index updated).
4. **Commit** with Conventional Commits, referencing the task:
   `feat: add transaction form (TREK-12)`. Include the attribution trailer required by the session.
5. **Push and open PR**:
   - `git push -u origin HEAD`
   - `gh pr create --base main --title "<commit-style title>" --body <body>`
   - Body: summary, `Trekker: TREK-<id>`, decision records added, how to verify, screenshots if UI, follow-ups.
6. **Handoff comment** in Trekker:
   `trekker comment add <id> -a claude -c "PR: <url>. Changed: ... Decisions: ... (ADR-NNNN) Follow-ups: TREK-.. . Verify: ..."`
7. **Cost comment**: `dart tool/task_cost.dart report <id>` prints one `Cost: ...` line (the
   theoretical API price of the task's sessions so far). Post it as is:
   `trekker comment add <id> -a claude -c "<that line>"`. If it fails, skip this step.
8. **Status**: leave `in_progress` until the PR is merged. The session that merges it runs
   `trekker task update <id> -s completed` (`docs/WORKFLOW.md`, *Review and handoff* step 4).
9. Tell the user the PR link and what is next (`trekker ready`).

Worktree cleanup (after merge, done by the session that merges, see the `orchestrate` skill):
first remove the junction (the link only) with PowerShell `cmd /c rmdir "<worktree>\.trekker"`
or Git Bash `cmd //c rmdir "<worktree>\.trekker"`, then remove the worktree.
