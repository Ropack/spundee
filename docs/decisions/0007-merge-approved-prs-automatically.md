# ADR-0007: Merge approved PRs automatically when nothing needs the owner

- **Status**: Accepted
- **Date**: 2026-11-30
- **Trekker**: TREK-75

## Context

[ADR-0003](0003-role-based-sessions-and-review.md) introduced an independent review session for
every PR. `docs/WORKFLOW.md`, which ADR-0003 refers to, said that the orchestrator merges an
approved PR, and the `orchestrate` skill required the owner's go-ahead before every merge
("Merge only with green CI and the user's go-ahead"). Once a separate reviewer has approved and
CI is green, that question adds a wait without adding a check: the owner had nothing to decide.

On 2026-11-30, after PR #7 (TREK-74) was approved, the owner decided that approved PRs should be
merged automatically when nothing needs their attention, and that the rule must live in the repo
docs so every session follows it.

## Related decisions

- ADR-0001 — consistent with; this process decision is recorded as an ADR.
- ADR-0002 — not affected; scope decisions still go to the owner (they are owner decisions,
  which block automatic merge).
- ADR-0003 — refines; keeps the independent review and the merge-commit rule, and adds the
  conditions for an automatic merge. They replace the merge step of `docs/WORKFLOW.md` and the
  owner go-ahead of the `orchestrate` skill.
- ADR-0004 — not affected; a Flutter upgrade PR follows the same rule, but changes the shared
  SDK and so counts as a risky change.

## Options considered

1. **Keep asking the owner before every merge** — the owner sees every change land, but each PR
   waits on them even when there is nothing to decide, and the review session's verdict is
   checked twice.
2. **Merge automatically when the review approved and nothing needs the owner** — PRs land as
   soon as they are ready; the owner is asked only when there is a real decision or a problem.
   Relies on the reviewer session and CI as the quality gate.
3. **GitHub auto-merge on the PR** — merges as soon as checks pass, but GitHub does not know
   about the Trekker review verdict or open owner decisions, so it could merge unreviewed work.

## Decision

Option 2. A PR is merged without asking the owner when all of these hold:

- A reviewer session other than the author tagged the Trekker task `approved`
  (and no later `Rework:` comment is waiting for review).
- The PR head is the approved commit: the full SHA recorded in the `Review:` comment, or that
  commit followed only by clean merges of `main`.
- CI is green on the PR head (`gh pr checks <n>`).
- The PR is mergeable: no conflicts, and the branch is up to date with `main` (branch
  protection is strict).
- The task has no open TBDs and no owner decision waiting (for example an open
  `Decision:` question or a task blocked on the owner).
- The change is not risky (see below).

Research and design documents follow the same rule. Owner or orchestrator acceptance does not
replace the reviewer's `approved` tag. A document that needs the owner's acceptance, or leaves
a decision to the owner, counts as an open owner decision. This matches ADR-0003 (every PR is
reviewed by a reviewer session) and removes the earlier exception in `docs/WORKFLOW.md`.

When the branch is behind `main` (`BEHIND`), the merging session runs
`gh pr update-branch <n>` and waits for CI. A merge of `main` with no other changes (no
conflict resolution, no extra edits) keeps the approval. Any other new commit needs a new
review.

Then the session that sees the approval (usually the orchestrator) runs
`gh pr merge <n> --merge --match-head-commit <head-sha>`, sets the Trekker task `completed`
with a short `Merged:` comment, and removes the task's worktree and branch. The worktree's
`.trekker` junction is removed first (see *Worktrees and Trekker* in `docs/WORKFLOW.md`).

The owner is asked only when:

- a `changes-requested` loop stalls (for example a second rework is still not approved, or the
  author and reviewer disagree),
- CI fails and the fix is not obvious or not within the task,
- the PR has conflicts that need a judgement call,
- an owner decision or TBD is open, or
- the change is risky: destructive data migrations, security or credentials handling, the
  shared Flutter SDK, repository or CI settings, or anything else hard to undo.

## Consequences

- Approved work lands without waiting on the owner; the owner's attention goes to decisions
  and problems only.
- The reviewer session and CI are the only quality gate for ordinary changes, so reviews must
  stay thorough and verdicts honest.
- Approval covers a specific commit. A fix pushed after approval, however small, costs another
  review. Updating a branch from `main` does not.
- `docs/WORKFLOW.md` and the `orchestrate` skill describe the rule. The broader skill rework
  for role-based sessions stays in TREK-15.
- Revisit if an automatically merged PR causes a problem that the owner would have caught.
