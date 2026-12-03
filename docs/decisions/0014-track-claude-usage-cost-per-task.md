# ADR-0014: Track Claude usage cost per Trekker task

- **Status**: Accepted
- **Date**: 2026-12-03
- **Trekker**: TREK-78

## Context

Work runs in many single-task Claude sessions ([ADR-0003](0003-role-based-sessions-and-review.md)):
a task session, one or more review sessions, sometimes rework sessions, each on a model chosen
for the task ([ADR-0008](0008-choose-model-per-session.md)). The owner wants to see what each
task cost in Claude usage, summed over all of its sessions, as the theoretical API price that
`/cost` shows. This shows which kinds of tasks are expensive and whether the model choice pays
off. It must add no friction and cost no model tokens.

Facts that shape the design:

- Claude Code writes a transcript per session (`~/.claude/projects/<project>/<session>.jsonl`).
  Every assistant message carries `model` and `usage` (input, output, cache writes split into
  5 minute and 1 hour, cache reads). One API response is written as several lines, one per
  content block, all with the same message id and usage, so lines must be de-duplicated by
  message id. Subagent transcripts live in `<session>/subagents/*.jsonl`.
- A `Stop` hook runs after every turn and gets the session id and transcript path on stdin.
  `SessionEnd` does not fire reliably in the desktop app. Hooks can run `async`, so they do not
  delay the session.
- Claude Code sets `CLAUDE_CODE_SESSION_ID` for the commands a session runs, so a session can
  name itself.
- The repository is public. Transcripts and anything derived from their content must stay out
  of it.

## Related decisions

- ADR-0001: consistent with it. This process and tooling decision is recorded as an ADR.
- ADR-0003: consistent with it. The cost of review and rework sessions is counted for the task
  they work on, so the price of independent review becomes visible.
- ADR-0007: refines it. The merge step adds a final `Cost:` comment; merge conditions are
  unchanged.
- ADR-0008: consistent with it. The per-model breakdown shows what each model choice cost and
  feeds the "revisit" check of that record.
- ADR-0013: consistent with it. A skipped review simply adds no review session to the total.

## Options considered

1. **Ask the owner to read `/cost` in each session**: no code, but manual, easy to forget, and
   `/cost` covers one session only.
2. **Sum transcripts on demand at report time**: no hook, but every report scans all
   transcripts of all projects, and transcripts that Claude Code cleans up later are lost.
3. **A quiet `Stop` hook keeps per-session token totals in a ledger outside git; a report
   script prices them per task**: automatic, cheap (only new transcript lines are read), and the
   ledger survives transcript cleanup. Needs a way to attribute sessions to tasks.

## Decision

Option 3, implemented in Dart with only `dart:` imports (`tool/task_cost.dart`,
`tool/task_cost/usage.dart`), so it runs with plain `dart` in any checkout without `pub get`,
and is tested by `flutter test` in CI.

- **Recording**: an `async` `Stop` hook in `.claude/settings.json` runs
  `dart tool/task_cost.dart record`. It prints nothing and always exits 0; any failure (missing
  file, changed transcript format) is swallowed. It reads only transcript lines added since the
  last run (a byte offset per file), counts each API response once (by message id), includes
  subagent transcripts, and overwrites one record per session. Running it again changes nothing.
- **Ledger**: outside git, default `~/.claude/spundee-cost/` (`SPUNDEE_COST_DIR` overrides it):
  `sessions/<session id>.json` with token totals per model, the last git branch and read
  offsets, and `markers/<session id>` with a task id. It stores token counts only, never
  transcript text.
- **Tokens, not dollars**: prices are applied at report time from `tool/task_cost/pricing.json`
  (USD per million tokens per model id: input, output, cache write 5m, cache write 1h, cache
  read). A model missing from the table is reported as "price unknown" with its token count and
  left out of the total. Fast mode is recorded as `<model>:fast` and stays "price unknown"
  until the table lists it.
- **Session to task**: a session counts for the task in its marker; without a marker, for the
  task named by the last `trek-<n>` branch it worked on (`feat/trek-12-...`). `task-start` and
  every review or rework session run `dart tool/task_cost.dart mark TREK-<n>` early, so sessions
  in the main checkout or on another branch are attributed too. Sessions with neither (the
  orchestrator) are not counted for any task.
- **Report**: `dart tool/task_cost.dart report TREK-<n>` (with `-v` per session) first brings the
  calling session up to date, then prints one line, for example
  `Cost: $3.10 (2 sessions; claude-opus-5-5 $2.90, claude-sonnet-5-5 $0.20). Theoretical API price.`
  `task-finish` posts it as a Trekker comment when the PR opens (a snapshot) and the orchestrator
  posts it again after merge (the final figure).
- **Pricing table maintenance**: update `pricing.json` from Anthropic's pricing page when a new
  model is used or prices change (a "price unknown" in a `Cost:` comment is the signal). Past
  reports are re-priced with the current table; this is accepted, since the ledger keeps tokens.

## Consequences

- Each task gets a cost figure without anyone reading `/cost`, and the per-model breakdown shows
  what review, rework and model choice cost.
- The figure is the theoretical API price at first-party rates, not the subscription bill. It
  ignores tiered prices (for example Claude Haiku 5.5 above 100K prompt tokens) and fast mode
  unless the table lists it. The orchestrator's own planning sessions are not counted.
- Only sessions that run with this hook are recorded: sessions started before this change, or on
  a branch without it, are missing from the total. A forked session whose transcript copies its
  parent's messages would count them again; forks are rare here.
- A change in the transcript format can break the parsing silently; a `Cost:` line that is
  suspiciously low or "no recorded sessions" is the signal to check `tool/task_cost/usage.dart`.
- The hook adds about one second of background work per turn (Dart start-up), off the critical
  path because it is `async`.
- Revisit if Claude Code offers per-session cost data directly, or if the numbers turn out not to
  be used.
