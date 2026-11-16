# ADR-0003: Role-based sessions with independent review

- **Status**: Accepted
- **Date**: 2026-11-13
- **Trekker**: TREK-15

## Context

Development is AI-first: Claude sessions do the work, the owner steers. The initial workflow
had one orchestrator and generic task sessions, with review by the orchestrator. The owner
asked for: every change recorded so any new session has full information; no large piece of
work done inside one session; sessions working in a specific role; code always reviewed by a
different session than the one that wrote it; findings fixed in a further session; the task
handed from session to session through its Trekker record; atomic commits.

## Related decisions

- ADR-0001 — consistent with; process decisions are recorded as ADRs.

## Options considered

1. **Keep generic task sessions, orchestrator reviews** — less ceremony, but the reviewer
   shares the planner's assumptions and large tasks tend to grow inside one session.
2. **Role-based sessions and a separate review session per PR, state carried in Trekker** —
   more sessions per task, but each has a narrow focus and a fresh view, and nothing depends
   on chat history.

## Decision

Option 2, as described in `docs/WORKFLOW.md`:

- A task session runs in one role: backend, frontend, designer, researcher or reviewer.
- A task that needs several roles is split into several tasks linked by dependencies.
- Every PR is reviewed by a new session in the reviewer role. Findings go to the Trekker task
  as a comment; a further session reworks them. The author session never approves its own work.
- Handoff state lives on the Trekker task: status, tags `needs-review` / `changes-requested` /
  `approved`, and structured comments.
- Commits are atomic and follow Conventional Commits.
- PRs are merged into `main` with a merge commit, not squashed, so the atomic commits remain
  searchable in history. This replaces the squash-merge rule of the initial workflow.

## Consequences

- More sessions and tokens per task; small tasks keep that affordable.
- Skills (`task-start`, `task-finish`, `orchestrate`) must be updated and a `task-review`
  skill added (TREK-15). Until then sessions follow `docs/WORKFLOW.md` by hand.
- The GitHub repository settings must allow merge commits and should disable squash and
  rebase merging.
