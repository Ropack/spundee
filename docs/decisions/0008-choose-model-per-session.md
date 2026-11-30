# ADR-0008: Choose the model for each session by task

- **Status**: Accepted
- **Date**: 2026-11-30
- **Trekker**: TREK-76

## Context

Work runs in many single-task sessions ([ADR-0003](0003-role-based-sessions-and-review.md)):
task, review and rework sessions, plus subagents. Until now every session ran on the default
model, Opus. Many tasks do not need it: a straightforward implementation or a docs-only review
runs as well on Sonnet, and a mechanical edit runs on Haiku, at lower cost and higher speed.

On 2026-11-30 the owner decided that the model is chosen per task when a session is launched.

## Related decisions

- ADR-0001: consistent with it. This process decision is recorded as an ADR.
- ADR-0003: refines it. Roles and independent review stay the same; this adds which model each
  session runs on.
- ADR-0007: consistent with it. Automatic merge still relies on the reviewer session, so
  reviews of complex or risky changes keep a strong model.

## Options considered

1. **Always Opus**: simplest, best quality everywhere, but slow and costly for simple work.
2. **Choose the model per task**: the launcher picks the model from the task's complexity.
   It needs a short rule so the choice is consistent.
3. **Fixed model per role**, for example every reviewer on Sonnet. This is simple, but role
   does not predict difficulty. A data model review needs more than a typo fix review.

## Decision

Option 2. Whoever launches a session (the orchestrator, or any session starting another session
or a subagent) sets its model from the task:

- **Opus**: deeper analysis or complex tasks, such as research, architecture and data model
  decisions, sync and integrations, tricky bugs, and reviews of complex or risky changes.
- **Sonnet**: straightforward implementation with clear acceptance criteria, such as a screen
  following an existing spec, a repository method or tests. Also routine reviews and rework.
- **Haiku**: really simple tasks, such as mechanical edits, renames, config or docs tweaks,
  and lookups.

When unsure, pick the stronger model. A session that finds its task harder than expected writes
a `Checkpoint:` comment and asks for a relaunch on a stronger model instead of guessing.

## Consequences

- Simple work gets cheaper and faster. Opus is used where it pays off.
- The session that launches another (usually the orchestrator) records the chosen model in
  the dispatch comment, so a poor choice can be spotted later.
- Revisit if Sonnet or Haiku sessions often produce rework that a stronger model would have
  avoided.
