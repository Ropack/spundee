# ADR-0013: Let the orchestrator skip the separate review for small, low-impact changes

- **Status**: Accepted
- **Date**: 2026-12-03
- **Trekker**: TREK-96

## Context

[ADR-0003](0003-role-based-sessions-and-review.md) requires a separate reviewer session for
every PR, and [ADR-0007](0007-merge-approved-prs-automatically.md) merges a PR automatically only
after a reviewer session tagged it `approved`. Some tasks turned out so small (a wording fix, a
one-line docs or config tweak) that starting a whole review session costs more time and tokens
than a mistake in the change could ever cost.

On 2026-12-03 the owner decided that the orchestrator may skip the separate review session when
a change is very small and/or a mistake in it would have low impact. The owner explicitly does
not want extra locks or friction around this: the orchestrator decides.

## Related decisions

- ADR-0001: consistent with it. This process decision is recorded as an ADR.
- ADR-0003: refines it. Independent review stays the default for every PR. This adds one
  exception, decided by the orchestrator, for small, low-impact changes.
- ADR-0007: refines it. An orchestrator's `Review: skipped` record takes the place of a
  reviewer session's `approved` tag. All other merge conditions stay, including the rule that
  risky changes go to the owner.
- ADR-0008: consistent with it. A skipped review simply means no review session is launched,
  so no model is chosen for it.

## Options considered

1. **Keep a review session for every PR**: one rule with no judgement calls, but tiny changes
   wait on a full session that adds almost nothing.
2. **Fixed size threshold** (for example docs-only PRs under N lines skip review): predictable,
   but size does not predict impact. A one-line change to permissions or credentials handling
   can matter more than a large docs rewrite.
3. **Orchestrator judgement with a short never-skip list**: the orchestrator, who already reads
   every PR before merging, decides per PR and records why. Light, and the never-skip list
   keeps the sensitive areas under full review.

## Decision

Option 3.

- **Who decides**: the orchestrator. It may note the intent when dispatching a task, but the
  decision is made on the finished PR, after reading its diff. The author session never skips
  its own review.
- **When it fits**: the change is very small and/or a mistake in it would have low impact and
  be easy to spot and undo. Examples: typo or wording fixes, small docs tweaks, trivial config
  changes, a one-line fix with an obvious test.
- **Never skip** the review when the change touches:
  - security, credentials or login;
  - Spendee writes or Spendee account handling;
  - entry permissions (`entry/.claude/settings.json`, the account line in `entry/CLAUDE.md`);
  - the data model or migrations;
  - personal data.

  When in doubt, start a review session.
- **Record**: one Trekker comment by the orchestrator,
  `Review: skipped by orchestrator at <full head SHA>. Reason: <why>.`, and the task is tagged
  `approved`. This record takes the place of a reviewer session's `approved` tag in the merge
  conditions of ADR-0007.
- **Before merging** the orchestrator still checks what ADR-0007 requires: it has read the
  diff, CI is green on the PR head, and the PR is mergeable and up to date with `main` (`CLEAN`).
  The head must be the recorded SHA or that commit followed only by clean merges of `main`.
  Any other new commit needs a new decision: a new skip record or a normal review.

## Consequences

- Tiny changes land faster and cheaper; review sessions go to changes where they pay off.
- For skipped PRs the orchestrator's diff read and CI are the only quality gate, so the skip
  stays reserved for changes where a mistake is cheap.
- `docs/WORKFLOW.md` and the `orchestrate` skill describe the rule.
- Revisit if a PR merged without a review causes a problem that a reviewer would have caught.
