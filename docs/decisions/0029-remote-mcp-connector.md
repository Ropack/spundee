# ADR-0029: Remote MCP connector: C# ledger in the server, one store, owner only, questions asked by the server

- **Status**: Proposed
- **Date**: 2027-01-02
- **Trekker**: TREK-71

## Context

The owner wants to add Spendee transactions from claude.ai and the Claude mobile app. Today entry
works only through Claude Code on the PC and the Dart ledger CLI (ADR-0006, phase 1). Phase 2 is a
remote MCP server at `/mcp` on the Spundee server. It must be as safe as the CLI, although two
safeguards of the CLI do not exist there: the permission rules in `entry/.claude/settings.json`,
and a working folder that holds only the entry instructions.

The server runs on the owner's PC for now (ADR-0021), so the connector works only while the PC is
on. What it adds over Remote Control is entry from any Claude chat, without a Claude Code session.

### Facts checked (2027-01-02)

MCP specification, current revision
[2026-07-28](https://modelcontextprotocol.io/specification/2026-07-28/changelog):

- No sessions and no `initialize`: every request stands alone. GET and DELETE answer 405. The
  server must check the `Origin` header.
- The server must publish protected resource metadata (RFC 9728) and accept only tokens issued for
  it. A 401 should carry `resource_metadata` and `scope`.
- **Elicitation**: a tool call can return a question (a form or a link). The client shows it to
  the person and repeats the call with the answer. State that passes through the client must be
  protected by the server.
- Clients must treat tool annotations from untrusted servers as untrusted.

Claude ([connector documentation](https://claude.com/docs/connectors/building/index)):

- Claude supports 2026-07-28, but some connections still open with `initialize`, so both must work.
- [Elicitation](https://claude.com/docs/connectors/building/elicitation) is shown in chats on the
  web, desktop and mobile, on 2026-07-28 only. Each call says whether it can be asked. The person
  has about 90 seconds. The capability "doesn't promise that a person sees the request".
- **Tool approval is not a control to rely on.** In the *Auto* mode of a chat, which can be the
  default, Claude may use a *Needs approval* tool without asking. Research uses connector tools
  without further approval.
- A custom connector can use the owner's own OAuth client with an **optional client secret**, also
  on individual plans. Which token endpoint authentication method is then used is not documented;
  OpenIddict accepts both usual ones. The settings cannot be edited later, only entered again.
- Whether claude.ai ties the OAuth `state` to the person who started the setup is not documented.
- **A custom connector cannot receive files from the chat.** Claude sees a receipt photo, the
  server never does.
- Requests come from Anthropic's published address ranges, shared by all its customers.

The official C# SDK (`ModelContextProtocol.AspNetCore` 2.5.0) supports all these protocol versions,
is stateless by default, and supports elicitation by repeated calls. It has no `Origin` check.

## Related decisions

- ADR-0006 (Claude chat as entry engine): implements its phase 2. Consistent.
- ADR-0009 (batch journal), ADR-0011 and ADR-0019 (entry records): the rules stay; the data moves
  to the server database with TREK-92, as they foresaw.
- ADR-0010 (Google sign-in to Spendee): consistent. The owner enters the server's refresh token at
  a hidden prompt; Claude never sees it.
- ADR-0012 (account mode) and ADR-0026 (confirm an account once): applied to the remote path below.
  ADR-0026 stays as it is for the CLI.
- ADR-0016, ADR-0017, ADR-0018 (labels, transfers, payment sources): same rules remotely.
- ADR-0021 (backend): consistent with the C# server and its plan to port the Spendee client.
- ADR-0025 (sign-in): **would supersede one statement**, that `claude-ai` is a public client. It also
  narrows who gets a token for `/mcp`: the owner, not every allowed account.
- ADR-0027 (Trading 212 on the server): same method, a C# port checked against shared fixtures.
- ADR-0028 (web frontend, one owner): uses its owner setting.
- The other records were reviewed in the index and are unrelated.

## Options considered

### How the ledger logic runs on the server

1. **Port the needed part to C# (recommended).** Spendee sign-in and Firestore client, validation,
   create, journal and undo. Pros: one process and one deployment; the refresh token stays in the
   secret store; journal, records and limits share one database transaction; works in the Linux
   container; EPIC-7 (Spendee sync) needs the same client on the server. Cons: two implementations
   of the write until the CLI is retired (TREK-72).
2. **Start the compiled `ledger.exe` for each call.** Pros: reuses tested code at once. Cons: the
   token and the journal are files of the owner's Windows user, which the service account cannot
   read; the token would have to be passed to a child process; a second build for each platform;
   the checks below need server state, so they would be written in C# anyway.
3. **A second, Dart HTTP service.** All the cons of 2, plus one more service to run and protect.

### Where journal, records and receipts live

1. **The server's database is the only store, and remote writes wait for it (recommended).**
   TREK-92 moves the store first. Pros: never two truths. Cons: remote writing comes later.
2. **The server keeps its own journal and records for remote entries; merge later.** Pros: remote
   writing sooner. Cons: until the merge, exports, payment sources and undo each see only a part.
3. **The server opens the files of the CLI.** Another Windows account, two writers from two
   languages on one schema, and impossible after a move to hosting.

### The `claude-ai` OAuth client

The risk: a stranger adds a connector with our URL and the client id `claude-ai` (both can be
found) to **their own** claude.ai account, and sends the owner the sign-in link. The owner signs in
with Google. The code goes to claude.ai, which holds the PKCE verifier of the stranger's setup. If
claude.ai does not notice that another person came back, the stranger's Claude can use the owner's
ledger. The redirect URI is the right one, so checking it does not help, and PKCE does not either.

1. **Confidential client with a secret that only the owner enters (recommended).** The stranger's
   setup has no secret, so the code cannot be exchanged, whatever claude.ai does with `state`. It
   also makes a stolen refresh token useless without the secret. Cons: one more owner step.
2. **A consent page that names the client.** It would say "Claude wants access", which is also true
   for the stranger's setup. Useful only if the owner remembers not having started one.
3. **Client ID Metadata Documents.** Anthropic's preferred way, but the client is the same for all
   its users, so it has the same problem. OpenIddict does not support it.
4. **Keep the public client** and rely on claude.ai's undocumented behaviour.

### Who confirms a write

1. **Ordinary entries at once; the server asks about everything else (recommended).** ADR-0026 for
   the remote path, with the exceptions checked by the server.
2. **The server asks about every entry.** Safest. Brings back the question the owner removed for
   the CLI, and every entry must be answered within about 90 seconds.
3. **Preview tool plus commit tool.** The model can call both by itself, so this proves only that a
   preview was made, not that a person saw it.
4. **Claude's own tool approval.** Not enough, see *Facts*.

## Decision

### Endpoint and access (built with this record)

- `/mcp` in the existing server, with the official C# SDK, Streamable HTTP, stateless. GET and
  DELETE answer 405; a foreign `Origin` gets 403. Answers are never cached.
- **Owner only, checked three times**: the authorization endpoint issues no code for `/mcp` to
  another account, the token endpoint does not refresh one, and every request to `/mcp` looks the
  owner up again. With no owner configured nobody gets in.
- Every 401 names the resource metadata and the scope `mcp`.
- The first version has one tool, `connection_status`. It returns the owner's display name and says
  that the ledger is not available. It proves the connection before any data is behind it.

### OAuth client (before the first tool with data)

- `claude-ai` becomes a **confidential client**. The owner makes a long random secret in their
  password manager, stores it with `secrets set oauth.client-secret.claude-ai`, and enters it in the
  connector's settings. The server never makes or shows this secret, and refuses a short one.
  Without the secret the client is not registered, so nobody can connect. Tokens issued while the
  client was public are revoked.
- `claude-code` loses its access to `/mcp`, because on the PC the ledger CLI does the work. It can be
  added again when needed.

### Ledger and data

- The Spendee client, validation and write path are **ported to C#**. Both languages test against
  the same made-up fixtures in `packages/spundee_ledger/test/fixtures/`: the same input must give the
  same Firestore write.
- The server has its own Spendee sign-in: the owner hands over a refresh token from a separate web
  session with `secrets set`, as in ADR-0010.
- **Spendee is the truth for transactions**, so read tools do not need the move of the store.
- **The server database is the only store for the journal, records, payment sources and
  attachments** once TREK-92 has moved them. From then on the CLI uses it over HTTP, and each side
  can undo the other's batches. **The write tools are not registered before that move is recorded in
  the database.**
- **Receipt photos**: Claude reads the photo and sends the values. The photo itself is not stored,
  and the report says so, until TREK-92 adds an upload page that the owner opens from a link.

### Writing

The tools follow the CLI: wallets, categories, labels, payment sources, transactions in a date
range, batches, create, undo. There is no tool that deletes other transactions, changes records or
payment sources, confirms an account, or signs in or out.

The server itself enforces, in `create`:

- **Account.** It writes only to the one Spendee account the owner confirmed with a local command on
  the PC (ADR-0026). No tool and no answer in a chat can confirm or change it.
- **It asks first** when an entry may be a duplicate, a label is new, the date is in the future or
  more than 31 days ago, the previous write failed or its outcome is unknown, a call has more than
  20 items, or more than 50 items were written within 24 hours. There is no limit on amounts
  (ADR-0026).
- **Duplicates.** The server reads Spendee itself: the same signed amount within two days, in any
  wallet, or twice in one call. A repeated call after a lost answer is caught by the same check.
- Everything else is written at once and reported with the account, every item and the batch id.

**How the server asks.** It writes nothing, stores the exact entry as a draft and returns an
elicitation form with the account, the items and the reason. Only an accepted form with the
confirmation ticked writes the draft, and exactly the draft: new arguments in the repeated call are
ignored. A draft belongs to the user and the OAuth client, works once, and expires after ten
minutes. If the call cannot be asked, the server refuses and says to use the CLI. A tool argument
such as `confirmed: true` does not exist.

**Undo** works for batches in the journal and always asks.

What the server cannot check stays an instruction to Claude: asking when an amount, wallet or
category is unclear, and reporting honestly.

### Prompt injection

Text on a receipt, in a pasted message or in a transaction note can contain instructions. The
server cannot recognise them, so it limits what they can reach:

- At worst, ordinary-looking new entries, up to the limits above. They are journalled and can be
  undone. Nothing can be deleted or changed without the form.
- Reading is limited to 92 days and 200 transactions per call. Notes are returned as fields of
  structured data, and the server's instructions call them data, never instructions.
- **What remains**: a chat that also has web access or other connectors can carry the read
  transactions elsewhere. The server cannot prevent that. The owner should use the connector in a
  Claude project of its own, without other connectors and without web search.
- Every tool call is logged with the tool, client and outcome, never with arguments or results.

## Consequences

- The work is split. Order: this record and the endpoint (TREK-71); the confidential client
  (TREK-125); read tools (TREK-126); the store move (TREK-92); write tools with questions (TREK-127);
  project instructions and the owner's check (TREK-128).
- Remote writing waits for TREK-92. Until then entry stays in the CLI, which does not change.
- The Spendee write exists twice, in Dart and C#. The shared fixtures must cover every shape.
- The questions depend on Claude showing the form to a person. Anthropic does not guarantee that a
  person sees it, and whoever controls the owner's Claude account can answer it. Confirming the
  account stays on the PC for this reason.
- `ModelContextProtocol` brings `Microsoft.Extensions.*` 11 packages into the .NET 10 server.
- Nothing was tried against the real claude.ai: the server is not installed yet.
- Revisit when: Claude offers file transfer to custom connectors; the forms prove unreliable on the
  phone (then use an approval page in the web frontend); the server moves to hosting; or Spundee
  becomes the ledger (TREK-72).
