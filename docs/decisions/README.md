# Decision records

Every important decision is written down as a decision record (ADR) in this folder.
Decision records explain *why* the project is the way it is, so later sessions do not
re-argue settled questions or silently contradict them.

## What counts as important

Write a record when a decision is hard or costly to reverse, or shapes later work. Examples:

- Choosing or replacing a library, package, backend or service.
- Data model, storage, sync or migration strategy.
- App-wide conventions (state management, navigation, error handling, money handling).
- Product scope decisions (what is deliberately in or out).
- Process and tooling decisions (workflow, CI, task tracking).

Not needed for local implementation details that are easy to change and affect one feature.

## Process

1. **Review previous decisions first.** Before making a new decision, read this index and
   every record related to the topic. The new record must list them under *Related decisions*
   and either stay consistent with them or explicitly supersede them.
2. **Write the record** by copying [`0000-template.md`](0000-template.md) to
   `NNNN-short-title.md` (next free number, kebab-case title). Fill in all sections.
3. **Status**: `Proposed` while under discussion, `Accepted` once agreed with the user,
   `Superseded by ADR-NNNN` or `Deprecated` later. Never delete or rewrite an accepted record;
   supersede it with a new one and update the old record's status line only.
4. **Update this index** and any docs that summarise the decision (e.g. the stack table in
   `docs/ARCHITECTURE.md`, linking to the record).
5. **Commit the record in the same PR** as the change it justifies. Mention it in the PR body
   and the Trekker handoff comment.

## Index

| ADR | Title | Status |
|---|---|---|
| [0001](0001-record-decisions-as-adrs.md) | Record important decisions as ADRs | Accepted |
| [0002](0002-product-scope.md) | Product scope after the owner brainstorm | Accepted |
| [0003](0003-role-based-sessions-and-review.md) | Role-based sessions with independent review | Accepted |
| [0004](0004-pin-flutter-version.md) | Pin the Flutter version and upgrade it explicitly | Accepted |
| [0005](0005-spendee-integration-via-firestore.md) | Integrate with Spendee through its Firestore backend | Accepted |
| [0006](0006-claude-chat-as-entry-engine.md) | Claude chat as the engine for voice and photo entry | Accepted |
| [0007](0007-merge-approved-prs-automatically.md) | Merge approved PRs automatically when nothing needs the owner | Accepted |
| [0008](0008-choose-model-per-session.md) | Choose the model for each session by task | Accepted |
| [0009](0009-ledger-batch-journal.md) | Record ledger batches in a local journal, not in Spendee | Accepted |
| [0010](0010-google-sign-in-by-refresh-token-handover.md) | Google sign-in by handing over a web session's refresh token | Accepted |
| [0011](0011-entry-record-store.md) | Local entry record store for transactions entered through Claude | Accepted |
| [0012](0012-entry-account-mode.md) | Explicit account mode for the entry workspace | Accepted |
| [0013](0013-skip-review-for-small-changes.md) | Let the orchestrator skip the separate review for small, low-impact changes | Accepted |
| [0014](0014-track-claude-usage-cost-per-task.md) | Track Claude usage cost per Trekker task | Accepted |
| [0015](0015-local-entry-preferences.md) | Account-specific entry preferences in a local file, with a guided setup | Accepted |
| [0016](0016-labels-in-entry.md) | Labels (tags) in Claude entry, new labels only after the owner's yes | Accepted |
| [0017](0017-transfers-in-entry.md) | Transfers between own wallets in Claude entry | Proposed |
| [0018](0018-payment-source-registry.md) | Payment source registry, foreign currency and shared-expense apps in entry records | Accepted |
| [0019](0019-record-entries-on-create.md) | Recording entries on create, transfer records, and repair from the journal | Accepted |
| [0020](0020-trading212-import-cli.md) | Local read-only Trading 212 import CLI before the backend | Accepted |
| [0021](0021-backend-and-sync.md) | Backend on the home PC: ASP.NET Core with SQLite, HTTPS tunnel with OAuth, hand-written sync | Accepted |
| [0022](0022-realised-gains-report.md) | Realised gains report for the Czech tax year (FIFO, ČNB rates, time test) | Accepted |
| [0023](0023-web-frontend-stack.md) | Web frontend in React with TypeScript, served by the ASP.NET server behind a cookie BFF | Accepted |
| [0024](0024-server-backups.md) | Server backups: VACUUM INTO snapshots, encryption to an owner-held RSA key, 14/8/12 rotation | Accepted |
| [0025](0025-sign-in-implementation.md) | Sign-in implementation: Google through the ASP.NET Core handler, server-made keys, one audience per resource | Accepted |
| [0026](0026-confirm-account-once.md) | Confirm an account once, then write ordinary entries without asking | Accepted |
| [0027](0027-trading212-server-import.md) | Trading 212 import as a server job, with a one-time copy of the CLI store | Accepted |
| [0028](0028-web-frontend-implementation.md) | Web frontend implementation: `frontend/` folder, in-memory sessions, own token requests over loopback, one owner | Accepted |
| [0029](0029-remote-mcp-connector.md) | Remote MCP connector: C# ledger in the server, one store, owner only, questions asked by the server | Proposed |
