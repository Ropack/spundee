# ADR-0006: Claude chat as the engine for voice and photo entry

- **Status**: Accepted
- **Date**: 2026-11-30
- **Trekker**: TREK-68

## Context

The product scope includes AI-assisted entry: dictate a transaction, or photograph a receipt and
get it categorized and split (EPIC-9, TREK-44, TREK-45). The original plan (TREK-43) was an LLM
called by the app through an API, probably via a backend proxy that keeps the key off the device.
That costs money per entry, needs the backend first, and needs speech-to-text with good Czech.

The owner already has a Claude subscription and uses Claude on the phone (Claude mobile app,
including Remote Control of Claude Code sessions on the PC) and on the desktop. Claude already
does Czech dictation, reads photos, and can follow written instructions and call tools.

The Spundee app is not usable yet, but the owner tracks everything in Spendee today. Spendee has no
public API. The spike on a test account (TREK-33, TREK-34, ADR-0005) found that the Spendee
clients read and write the user's data directly in Google Cloud Firestore: Firebase sign-in, then
`v3/auth/login`, then token refresh, then Firestore REST. Reading and creating transactions this
way were verified; update and delete are not verified yet (TREK-66, TREK-69). Using this
unofficial access path was already decided by the owner (TREK-33 comment, 2026-11-13).

The owner also wants to dictate a list of transactions that should exist (for example the cash
payments of the last week) and have Claude check which are already recorded and add only the
missing ones.

## Related decisions

- ADR-0001 — consistent with; this decision is recorded as required there.
- ADR-0002 (product scope) — refines; AI-assisted entry stays in scope, this record
  decides how the first version is delivered.
- ADR-0003 (role-based sessions) — consistent with; entry sessions are a new, separate
  kind of session that does no development work and is not part of the task workflow.
- ADR-0004 (pin Flutter version) — unrelated.
- ADR-0005 (Spendee integration via Firestore) — consistent with; the ledger tools use the
  Spendee access path decided there.

## Options considered

1. **LLM API called by the app (original TREK-43 plan)** — best in-app experience; but pay per
   entry, needs a backend proxy for the key, needs speech-to-text, and needs the app to be
   usable first. Nothing usable before the backend and the core app exist.
2. **Claude chat as the engine, with a skill and ledger tools** — no per-entry cost (subscription),
   Claude handles dictation, photos and Czech; works today against Spendee. Needs Claude to be
   reachable (PC on for phase 1), and the experience is a chat, not a native form.
3. **Browser automation of the Spendee web app** — no API work; but slow, fragile, and still
   needs the chat as the engine, so it is a worse variant of option 2.

## Decision

Option 2. Voice and photo entry is done in a Claude chat. Claude gets written instructions (a
skill) and a small set of ledger tools. The app does not call any LLM for now.

**Components**

- **Ledger tools**: a Dart client for Spendee's Firestore access (ADR-0005) plus a small CLI with JSON output:
  list wallets, list categories, list transactions in a date range, create (single or batch,
  with dry run), delete, undo a batch. The client sits behind a *ledger adapter* interface so the
  same commands can later target Spundee (TREK-69).
- **Skill `spendee-entry`**: how to turn dictation or a receipt photo into transactions; mapping
  to the owner's real wallets and categories; splitting a receipt by category; the duplicate
  check; the confirm-before-write rule (TREK-73).
- **Isolated entry workspace**: a nested folder `entry/` in this repository. Entry sessions are
  started with `entry/` as the working directory. It contains only what entry needs: its own
  `CLAUDE.md`, the skill, mapping notes and a wrapper to call the ledger tools. It must not load
  the app's development instructions, skills or hooks, so the context stays small and focused.
  Claude Code loads `CLAUDE.md` files from parent folders by default; TREK-73 verifies the
  isolation and uses a setting such as `claudeMdExcludes` in `entry/.claude/settings.json` if
  needed. The ledger tool code itself lives with the rest of the code, outside `entry/`.

**Phases**

1. **Local (now)**: a Claude Code session in `entry/` on the PC, used from the phone over Remote
   Control or directly on the desktop. Nothing hosted. Verified in TREK-70.
2. **Remote MCP connector (later)**: the same tools served by a remote MCP server added as a
   custom connector in claude.ai, so entry works from the Claude mobile app without the PC.
   Hosting follows the backend decision (TREK-13). Task TREK-71.
3. **Spundee as the target (later)**: a Spundee implementation of the ledger adapter; Spundee
   then pushes to Spendee through the EPIC-7 sync. Task TREK-72.

**Rules for writing data**

- Claude shows a preview of every transaction and writes only after an explicit yes in chat.
- Duplicate check before every write: list transactions within two days of the date and match by
  amount, date and payee; report three groups: already there, missing, unsure. Unsure items are
  asked about, never guessed.
- Every created transaction carries a batch marker, so a whole batch can be found and undone.
  The marker must fit the document shape the web app expects (ADR-0005: `modelVersion: 1`, fail
  safe on an unknown shape). Delete and batch undo depend on a Firestore delete that is not
  verified yet (TREK-69); until it is, there is no undo and the preview is the only safeguard.
- Unclear fields are asked about, never filled in silently.
- Development and testing use the Spendee test account only. The owner's real account is used
  only after all of these: Google sign-in is supported (the real account uses it, TREK-65), the
  terms of service are reviewed (TREK-67), a Spendee export is taken as a backup, and the owner
  gives an explicit go-ahead. This is the same gate as TREK-38; the entry tools must not open a
  shorter path to the real account.

**Credentials**

The owner runs the Spendee sign-in interactively (email and password on the test account; Google
sign-in for the real account once TREK-65 adds it); Claude never handles the password or the
Google account. Only the refresh token is stored, outside git (for example under `%APPDATA%\spundee\`). Phase 2 stores it
server side.

## Consequences

- Voice and photo entry into Spendee is possible long before the Spundee app is usable.
- No LLM cost per entry and no LLM API key to protect. TREK-43 narrows to the question whether
  in-app AI entry (TREK-44, TREK-45) is still needed later, and with which provider.
- The ledger tools are a first, write-capable Spendee client; EPIC-7 (import and push) can reuse
  it instead of starting from scratch.
- Phase 1 needs the PC to be running. Sending photos over Remote Control from the phone is not
  verified yet (TREK-70); if it does not work, photos go through the desktop app until phase 2.
- Risk: Spendee's Firestore data shape or access rules can change, or the account can be
  blocked for unofficial use (ADR-0005, TREK-67). Mitigation: small, readable client that fails
  safe on an unknown shape; batch undo once delete is verified; backup export before using the
  real account.
- Risk: a wrong entry in the real account. Mitigation: preview, explicit yes, duplicate check,
  batch undo.
- Revisit when the Spundee app becomes the main ledger, or if Remote Control turns out to be too
  limiting before phase 2 is available.

Follow-up tasks: TREK-69 (ledger client and CLI), TREK-73 (entry workspace and skill),
TREK-70 (verify from the phone), TREK-71 (remote MCP connector), TREK-72 (Spundee as target).
