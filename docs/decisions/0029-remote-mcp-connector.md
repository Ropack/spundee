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
- A client that closes the response stream
  [cancels the call](https://modelcontextprotocol.io/specification/2026-07-28/basic/patterns/cancellation).
  This can happen in the middle of a write.
- **Elicitation**: a tool call can return a question (a form or a link). The client shows it to
  the person and repeats the call with the answer. State that passes through the client must be
  protected by the server.
- Clients must treat tool annotations from untrusted servers as untrusted.

Claude ([connector documentation](https://claude.com/docs/connectors/building/index)):

- Claude supports 2026-07-28, but some connections still open with `initialize`, so both must work.
- [Elicitation](https://claude.com/docs/connectors/building/elicitation) is shown in chats on the
  web, desktop and mobile, on 2026-07-28 only. Each call says whether it can be asked. The person
  has from about 90 seconds to a little under four minutes, and the server should accept an answer
  for at least four. The capability "doesn't promise that a person sees the request".
- **A form can be cut.** Its message is one paragraph of plain text, and Claude can cut everything
  after 4,000 characters. A result should stay under 32 KiB. A boolean field should not be
  `required`, and a missing value means no.
- **Tool approval** is a permission per tool that the owner sets in Claude
  ([safety page](https://claude.com/docs/cowork/safety)). In the *Auto* mode, in which new chats
  usually start, *Needs approval* runs without asking unless an automated check objects. *Always
  ask* asks before each use, in chat and Cowork, in every mode. But not every account has it, it is
  not fully supported in Research, and a later *Always allow*, also from a chat, overrides it.
- [Research](https://support.claude.com/en/articles/11088861) can use the tools of connectors
  "automatically, without asking for approval each time".
- A custom connector can use the owner's own OAuth client with an **optional client secret**, also
  on individual plans. Which token endpoint authentication method is then used is not documented;
  OpenIddict accepts both usual ones. The OAuth settings of a connector
  [cannot be changed later](https://claude.com/docs/connectors/custom/add-unlisted): the owner
  removes the connector and adds it again.
- Whether claude.ai ties the OAuth `state` to the person who started the setup is not documented.
- **A custom connector cannot receive files from the chat.** Claude sees a receipt photo, the
  server never does.
- Requests come from Anthropic's published address ranges, shared by all its customers. Connectors
  of strangers therefore use up the same limits per address as the owner's. This affects
  availability only.

The official C# SDK (`ModelContextProtocol.AspNetCore` 2.5.0) supports all these protocol versions,
is stateless by default, and supports elicitation by repeated calls. It has no `Origin` check.

## Related decisions

- ADR-0006 (Claude chat as entry engine): implements its phase 2. Consistent.
- ADR-0009 (batch journal), ADR-0011 and ADR-0019 (entry records): the rules stay; the data moves
  to the server database with TREK-92, as they foresaw.
- ADR-0010 (Google sign-in to Spendee): consistent. The owner enters the server's refresh token at
  a hidden prompt; Claude never sees it.
- ADR-0012 (account mode): stays as it is for the CLI. The server has no `CLAUDE.local.md` and no
  `Real account` line; see *Account* below for what replaces them.
- ADR-0026 (confirm an account once): applied to the remote path below, stays as it is for the CLI.
- ADR-0016, ADR-0017, ADR-0018 (labels, transfers, payment sources): same rules remotely.
- ADR-0021 (backend): consistent with the C# server and its plan to port the Spendee client.
- ADR-0025 (sign-in): **would supersede these statements**, the rest stays:
  - "Only the BFF is confidential": `claude-ai` is confidential too.
  - The server creates the client secrets, and "the owner sets only `google.client-secret`": the
    owner also sets the secret of `claude-ai`, and the server never creates that one.
  - The registrations match the client list at every start: `claude-ai` is left out while its
    secret is missing.
  - "claude.ai and Claude Code `mcp`": only `claude-ai` may use `mcp`.
  - Every account on the allow-list gets tokens: for `/mcp` only the owner does.
- ADR-0027 (Trading 212 on the server): same method, a C# port checked against shared fixtures.
- ADR-0028 (web frontend, one owner): uses its owner setting.
- The other records were reviewed in the index and are unrelated.

## Options considered

### How the ledger logic runs on the server

1. **Port the needed part to C# (recommended).** Spendee sign-in and Firestore client, validation,
   create, journal and undo. Pros: one process and one deployment; the refresh token stays in the
   secret store; journal, records and limits share one database transaction; works in the Linux
   container; EPIC-7 (Spendee sync) needs the same client on the server. Cons: two implementations
   of the write for as long as the CLI writes to Spendee itself.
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
4. **Claude's own tool approval, with `create` on *Always ask*.** Works in every mode, and a new
   request does not run out after 90 seconds. Cons: as the only control it is not enough. The
   server cannot see whether it is set, one tap on *Always allow* ends it, not every account has
   it, and Research does not fully support it. It also asks about every entry, like option 2, and
   knows nothing about duplicates or limits. **Used as an extra layer** for some tools, see
   *Tool permissions in Claude*.

## Decision

### Endpoint and access (built with this record)

- `/mcp` in the existing server, with the official C# SDK, Streamable HTTP, stateless. Every method
  but POST answers 405; a foreign `Origin` gets 403. Answers are never cached.
- **Owner only, checked three times**: the authorization endpoint issues no code for `/mcp` to
  another account, the token endpoint does not refresh one, and every request to `/mcp` looks the
  owner up again. With no owner configured nobody gets in.
- Every 401 on `/mcp` names the resource metadata and the scope `mcp`.
- The first version has one tool, `connection_status`. It returns the owner's display name and says
  that the ledger is not available. It proves the connection before any data is behind it.
- **The server refuses to start** when any other tool is registered while a public client may use
  `/mcp`. So a data tool cannot be released before the next section is done.

### OAuth client (before the first tool with data)

- `claude-ai` becomes a **confidential client**. The owner makes a long random secret in their
  password manager, stores it with `secrets set oauth.client-secret.claude-ai`, and enters it in the
  connector's settings. The server never makes or shows this secret, and refuses a short one.
  Without the secret the client is not registered, so nobody can connect. Tokens issued while the
  client was public are revoked.
- `claude-code` loses its access to `/mcp`, because on the PC the ledger CLI does the work. Adding it
  again needs a confidential client or a new decision.

### Ledger and data

- The Spendee client, validation and write path are **ported to C#**. Both languages test against
  the same made-up fixtures in `packages/spundee_ledger/test/fixtures/`: the same input must give the
  same Firestore write.
- The server has its own Spendee sign-in: the owner hands over a refresh token from a separate web
  session with `secrets set`, as in ADR-0010.
- **Spendee is the truth for transactions**, so read tools do not need the move of the store.
- **The server database is the only store for the journal, records, payment sources and
  attachments** once TREK-92 has moved them. From then on the CLI uses it over HTTP, and each side
  can undo the other's batches. **The CLI registers a batch there before it writes to Spendee**, see
  *One write at a time*. **The write tools are not registered before that move is recorded in the
  database.**
- **Receipt photos**: Claude reads the photo and sends the values. The photo itself is not stored,
  and the report says so, until TREK-92 adds an upload page that the owner opens from a link.

### Writing

The tools follow the CLI: wallets, categories, labels, payment sources, transactions in a date
range, batches, create, undo. There is no tool that deletes other transactions, changes records or
payment sources, confirms an account, or signs in or out.

The server itself enforces, in `create`:

- **Account.** It writes only to the one Spendee account the owner confirmed with a local command on
  the PC (ADR-0026). The command shows the account behind the stored token, asks for the mode
  (`test` or `real`) and has the owner type the account's e-mail address. It refuses redirected
  input, like `secrets set`, so a script or a piped command cannot answer it. The server compares user
  id and e-mail address before every write; another token or account needs a new confirmation. Every
  form and report starts with the mode and the account. This replaces the local file of ADR-0012.
  Its `Real account` line has no counterpart: it held back the real account until TREK-38, and here
  no chat can reach the confirmation. No tool and no answer in a chat can confirm or change it.
- **It asks first** when an entry may be a duplicate, a label is new, the date is in the future or
  more than 31 days ago, the previous write failed or its outcome is unknown, a call has more than
  20 items, or more than 50 items were written within 24 hours. There is no limit on amounts
  (ADR-0026).
- **Duplicates.** The server reads Spendee and the journal itself: the same signed amount within two
  days, in any wallet, or twice in one call.
- Everything else is written at once and reported with the account, every item and the batch id.

**One write at a time.** Two calls could otherwise both pass the checks before either one writes.
For each Spendee account the server runs `create` and `undo` one after the other, and one turn
covers all of this:

1. Run every check above, also for a draft that the owner has accepted. If there is a reason the
   owner has not seen, ask again.
2. Save the journal entry as **pending**, with the ids of the new transactions, and commit it.
3. Write to Spendee, then mark the entry as committed or failed.

Waiting for the owner's answer does not hold the turn. A call that waits too long for its turn
writes nothing and says so. A pending entry **counts as an unknown outcome** and towards
the 50 items. The server first looks for its ids in Spendee. A batch is one atomic commit, so **any id
found means committed**. If none is found, the next `create` asks, and the owner's answer closes the
old entry as failed. That is not final: if the write is reported or found later, the entry becomes
committed, and the batch can be undone.

A cancelled call stops only before step 2. After it the write runs to its end without regard to the
connection, and the journal records the outcome. A repeated call after a lost answer waits for its
turn, then finds the first write in the journal, and asks.

**The CLI takes part by registering.** Its `list` may be minutes old when it writes, so the server
checks at registration, in a turn of its own:

- It compares the batch with the journal (the same signed amount within two days) and looks for open
  batches. If it finds any, it refuses and names them. The CLI registers again only with the owner's
  yes to exactly those; a new match is refused again.
- A registration is valid for two minutes or until the CLI reports the outcome. Until then the
  server refuses every other write and registration, and nobody can close the entry.
- After the two minutes the CLI must not start the write. It reports the batch as not written and
  registers again. It reports every outcome, also a late one.

**How the server asks.** It writes nothing, stores the exact entry as a draft and returns an
elicitation form with the account, the reasons and the items. Only an accepted form with the
confirmation ticked writes the draft, and exactly the draft: new arguments in the repeated call are
ignored. The confirmation is not a `required` field, and a missing value is a no. A draft belongs to
the user and the OAuth client, works once, and expires after ten minutes. If the call cannot be
asked, the server refuses and says to use the CLI. A tool argument such as `confirmed: true` does not
exist.

**The owner never confirms what the form does not show:**

- The message has **at most 3,500 characters**, a margin below Claude's 4,000. It holds every item
  with every value that will be written, and for a possible duplicate the existing transaction. The
  whole result stays under 32 KiB. If the full list does not fit, the server **writes nothing, makes
  no draft** and asks Claude for smaller calls. It never shows "and 12 more".
- The account, the number of items and the reasons come first. Items are numbered, because the form
  shows no line breaks.
- Dates, amounts, currencies, wallets, categories and labels are never shortened. Labels stand in
  quotation marks, because a new one is free text. **Notes and payees are the one exception**,
  because they can be long and can hold injected text: they stand in quotation marks, are cut after 60 characters, and a cut one says so with its full length.
  Control characters, invisible format characters, line breaks and quotation marks are removed from
  every name and text shown, so a note cannot pose as another item or as words of the server.

**Undo** works for batches in the journal and always asks, with the same form and the same limit. A
batch too large for the form is undone with the CLI.

What the server cannot check stays an instruction to Claude: asking when an amount, wallet or
category is unclear, and reporting honestly.

### Tool permissions in Claude

*Always ask* is an extra layer that the owner sets, where the account has it. The server never
counts on it.

- **`undo`**: yes. It is rare and removes data. It is also marked as destructive.
- **`transactions` and `batches`**: yes. Both return the history, and the server has no question of
  its own for reading. This is the only step at which a person can stop injected text from fetching
  it.
- **`create`**: no, because it would ask about every entry, which ADR-0026 ended. An owner who wants
  that can turn it on without a change to the server.

### Prompt injection

Text on a receipt, in a pasted message or in a transaction note can contain instructions. The
server cannot recognise them, so it limits what they can do:

- **Writing**: at worst, ordinary-looking new entries, up to the limits above. They are journalled
  and can be undone. Nothing can be deleted or changed without the form.
- **Reading is not limited**: repeated calls can read the whole history. The 92 days and 200
  transactions per call only keep answers small. Notes are returned as fields of structured data,
  and the server's instructions call them data, never instructions.
- **What remains**: a chat that also has web access or other connectors can carry the read
  transactions elsewhere. The server cannot prevent that. The owner should use the connector in a
  Claude project of its own, without other connectors, web search or Research, and with *Always ask*
  on the tools that return the history.
- Every tool call is logged with the tool, client and outcome, never with arguments or results. The
  SDK logs exceptions that a tool does not catch, so the tools must catch their own.

## Consequences

- The work is split. Order: this record and the endpoint (TREK-71); the confidential client
  (TREK-125); read tools (TREK-126); the store move (TREK-92); write tools with questions (TREK-127);
  project instructions and the owner's check (TREK-128).
- Remote writing waits for TREK-92. Until then entry stays in the CLI, which does not change.
- **After TREK-92 the CLI cannot write without the server.** If the server is off or cannot be
  reached, the CLI writes nothing and says why. Today it needs only Spendee.
- The Spendee write exists twice, in Dart and C#. The shared fixtures must cover every shape.
- A large entry has to be split into calls that fit the form, about 25 items each.
- The questions depend on Claude showing the form to a person. Anthropic does not guarantee that a
  person sees it, and whoever controls the owner's Claude account can answer it. Confirming the
  account stays on the PC for this reason.
- `ModelContextProtocol` brings `Microsoft.Extensions.*` 11 packages into the .NET 10 server.
- Nothing was tried against the real claude.ai: the server is not installed yet.
- Revisit when: Claude offers file transfer to custom connectors; the forms prove unreliable on the
  phone (then use an approval page in the web frontend); the server moves to hosting; or Spundee
  becomes the ledger (TREK-72).
