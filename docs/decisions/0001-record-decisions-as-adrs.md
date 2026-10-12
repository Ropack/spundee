# ADR-0001: Record important decisions as ADRs

- **Status**: Accepted
- **Date**: 2026-10-12
- **Trekker**: —

## Context

Work is split across many single-task Claude sessions with no shared chat history.
Reasons behind choices (libraries, data model, sync, conventions) get lost, and a later
session may unknowingly reverse or contradict an earlier decision.

## Related decisions

None (first record).

## Options considered

1. **Trekker comments only** — already used for handoffs, but scattered per task and not in git.
2. **Sections in `docs/ARCHITECTURE.md`** — central, but mixes current state with history and
   rationale; superseded reasoning gets overwritten.
3. **One decision record (ADR) file per decision in `docs/decisions/`** — versioned in git,
   reviewed in PRs, history preserved via superseding.

## Decision

Use option 3. Every important decision gets a record in `docs/decisions/` following
[the process](README.md). Before making a new decision, previous related decisions must be
reviewed and referenced in the new record.

## Consequences

- Sessions read the decision index as part of loading context (`task-start`, `orchestrate`).
- Decisions currently marked *(proposed)* in `docs/ARCHITECTURE.md` get a record when they are
  confirmed in their own task.
- Small overhead per decision; outweighed by not re-litigating settled questions.
