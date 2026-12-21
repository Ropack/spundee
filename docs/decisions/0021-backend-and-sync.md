# ADR-0021: Backend on the home PC: an ASP.NET Core server with SQLite, an HTTPS tunnel with OAuth, and hand-written sync

- **Status**: Accepted (owner, 2026-12-21)
- **Date**: 2026-12-21
- **Trekker**: TREK-13 (EPIC-5)

## Context

Several planned features wait on a backend: user accounts, shared wallets edited by two people
(EPIC-6), two-way Spendee sync (EPIC-7, TREK-35), bank ingest through a PSD2 aggregator
(TREK-61), moving the entry record store with its attachments to the server (TREK-92), market
data and FX rates (TREK-62), and a remote MCP connector for entry (TREK-71).

Today all data work runs on the owner's Windows PC in pure-Dart CLIs: `packages/spundee_ledger`
(Spendee over Firestore REST, ADR-0005; batch journal, ADR-0009), `packages/spundee_records`
(SQLite entry record store with attachments, ADR-0011, ADR-0019) and `packages/spundee_invest`
(Trading 212 import, key encrypted with DPAPI, ADR-0020). Entry runs in Claude Code sessions
(ADR-0006).

### Requirements

From the product scope (ADR-0002) and the task:

- The device is the primary store: full offline entry, sync when online.
- Two users (the owner on Android, the partner on iPhone), one account each, and shared wallets
  that both edit, so conflicts must be handled.
- Clients: Android first, web, Windows; iOS later.
- Server jobs: Spendee sync, PSD2 polling with the aggregator's private key, Trading 212 import,
  market data, the entry record store with attachments, a remote MCP endpoint.
- Cost for two users near zero; the owner keeps the data.
- No in-app LLM and no LLM proxy: AI entry stays in Claude Code sessions (ADR-0006).

### Owner constraints and answers (2026-12-21, in the TREK-13 session)

- **Hosting**: for now the backend runs on the owner's Windows PC, with no hosting service and
  no cloud account. Moving it to a hosted service or a VPS later must stay possible without a
  rewrite.
- **Server language**: open between Dart and C#. The owner has strong C# and ASP.NET Core
  experience and prefers C#.
- **PC uptime**: the PC is on most days; it sleeps or is off at night and when the owner is
  away.
- **Reaching the server**: the phones must sync away from home. The owner chose a public HTTPS
  tunnel, with **every exposed endpoint protected by OAuth**, over a private VPN on the phones
  and over syncing on home Wi-Fi only. The review of this record added a hybrid (only the
  sign-in, MCP and bank callback paths public, the sync API private on Tailscale). When
  accepting this record the owner chose the **fully public** exposure, because they do not want
  a VPN app on the phones (see *Exposure*).
- **Web frontend**: the owner also plans a separate web frontend for browsing the data the
  backend collects (TREK-106), so the server's auth must serve a browser client too.
- **Remote MCP connector**: no firm need yet ("not sure"). With the public tunnel chosen it can
  be served from the PC under the same OAuth when it is built (TREK-71).

### Facts checked for this record

- A claude.ai custom connector is called from Anthropic's cloud, so the MCP server must be
  reachable from the public internet over HTTPS on port 443. Claude supports OAuth with Client ID
  Metadata Documents (its preferred way), dynamic client registration, or a client registered by
  the server owner ("your own OAuth client") whose redirect URL is
  `https://claude.ai/api/mcp/auth_callback`
  ([custom connectors](https://claude.com/docs/connectors/custom/add-unlisted)). The server must
  publish OAuth protected resource metadata (RFC 9728) whose `resource` equals the MCP URL, and
  support PKCE with `S256`. Claude Code uses loopback redirects instead.
- OpenIddict (the .NET OAuth 2.1 / OpenID Connect server library, releases 7.x, 8.0 in preview)
  supports authorization code with PKCE, refresh token rotation and pre-registered clients, but
  **not** dynamic client registration (openiddict-core issue #2404 is open) or Client ID
  Metadata Documents.
- The official MCP C# SDK reached 1.0 in March 2026 and 2.0 in July 2026; the package
  `ModelContextProtocol.AspNetCore` serves Streamable HTTP and supports the MCP authorization
  spec ([1.0 announcement](https://devblogs.microsoft.com/dotnet/release-v10-of-the-official-mcp-csharp-sdk/),
  [2.0 announcement](https://devblogs.microsoft.com/dotnet/announcing-v20-of-the-official-mcp-csharp-sdk/)).
- Tailscale Funnel publishes one local port on a fixed public HTTPS name
  `<machine>.<tailnet>.ts.net` (ports 443, 8443 or 10000 only), with the certificate managed by
  Tailscale and TLS ending on the PC; it is part of the free Personal plan, which is for
  non-commercial use ([Funnel](https://tailscale.com/kb/1223/), [CLI](https://tailscale.com/kb/1311/funnel)).
  Funnel has bandwidth limits that are not published and cannot be configured. On Windows the
  command runs from an Administrator console. One user reported Funnel shown as active on
  Windows but unreachable from outside (forum report, not confirmed). `tailscale serve`
  publishes a port only inside the tailnet; a port is either private (serve) or public (funnel).
- Cloudflare Tunnel (`cloudflared`, runs as a Windows service) is free but needs a domain whose
  DNS is on Cloudflare. TLS ends at Cloudflare, so Cloudflare can read the traffic (financial
  data and tokens).
- Public HTTPS names of both tunnels appear in Certificate Transparency logs and are scanned
  soon after they are issued.
- Enable Banking redirects the user's browser back to an HTTPS URL after the bank consent;
  whether `localhost` is allowed is not documented, so the public HTTPS name serves as the
  redirect (TREK-58 verifies).
- PowerSync Open Edition (self-hosted, Functional Source License) syncs a Postgres (or MongoDB
  or MySQL) source to SQLite on the device; its service runs as a container and needs its own
  bucket storage. Its Flutter SDK (`powersync` 2.x) is mature and integrates with drift.
- ElectricSQL (the 2024 rewrite) syncs read-only "shapes" from Postgres over HTTP; writes go
  through the app's own API. There is no maintained Dart client.
- `dart_frog` moved from Very Good Ventures to a community organisation in 2025; Serverpod is
  actively developed but needs Postgres (and optionally Redis) and its own code generator.

## Related decisions

- ADR-0002 (product scope) — consistent with; implements the "local-first with background
  sync, one account per person, shared wallets" scope. Drops the LLM proxy, as ADR-0006 did.
- ADR-0005 (Spendee via Firestore) — consistent with; the server's Spendee sync uses the same
  access path. It said where the sync runs is decided with TREK-13: on the server.
- ADR-0006 (Claude chat as entry engine) — consistent with; no LLM in the app or the server.
  Phase 2 (remote MCP connector) gets its hosting here: the same server, behind the tunnel and
  OAuth.
- ADR-0009 (batch journal) — consistent with; the journal stays local to the ledger CLI until
  the entry store moves (TREK-92), when it can merge into the server database as ADR-0009
  foresaw.
- ADR-0010 (Google sign-in token handover) — consistent with; the Spendee refresh token moves
  into the server's encrypted secret store when Spendee sync runs on the server. The rule that
  only the owner enters it, at a hidden prompt, stays.
- ADR-0011 (entry record store) and ADR-0019 (recording entries) — consistent with; the plain
  SQL schema with client UUIDs, UTC timestamps and soft deletes moves to the server database as
  it is (TREK-92). The package boundary ("models and a store interface without `dart:io`")
  is kept on the Dart side: the CLI gets an HTTP implementation of the store interface.
- ADR-0020 (Trading 212 import CLI) — consistent with; it chose a local CLI "until the
  backend exists" and DPAPI for the key. The CLI keeps its DPAPI file. The server protects its
  secrets with Data Protection and a certificate whose private key Windows guards with DPAPI,
  so the key ring can be restored on another machine; the import moves to a server job later
  (TREK-62 and a follow-up).
- ADR-0004 (pin Flutter version) — consistent with; the server adds a pinned .NET SDK.
- ADR-0001, ADR-0003, ADR-0007, ADR-0008, ADR-0012 to ADR-0018 — reviewed; unrelated
  (process, entry details).

## Options considered

### Backend platform

Criteria: runs locally on Windows, path to hosting, auth (including an OAuth authorization
server for MCP), offline sync, Flutter SDK quality, server-side jobs, effort, cost.

1. **Self-hosted Supabase.** Pros: Postgres, auth, storage, realtime; good Flutter SDK; pairs
   with PowerSync. Cons: about ten containers; on Windows it needs Docker Desktop and WSL2 on a
   PC that sleeps; custom jobs (Spendee, PSD2, Trading 212) need a separate runtime anyway
   (Edge Functions in TypeScript); its auth is not an MCP-ready authorization server with
   dynamic client registration. Too heavy for two users on a desktop.
2. **PocketBase.** Pros: one Go binary, SQLite, runs natively on Windows, official Dart SDK,
   realtime, file storage. Cons: custom logic in JavaScript hooks or Go (a third language);
   no offline sync; it is an OAuth client to providers, not an OAuth authorization server, so
   the MCP endpoint needs another service; a pre-1.0 project with breaking changes.
3. **Self-hosted Appwrite.** Pros: auth, database, storage, functions in Dart or .NET.
   Cons: many containers (Docker on Windows); no offline sync in the Flutter SDK; database
   model is document-like, not SQL. Same weight problem as Supabase.
4. **Custom server in Dart** (shelf, dart_frog or Serverpod). Pros: reuses
   `spundee_ledger`, `spundee_records` and `spundee_invest` directly and shares models with the
   app; one language. Cons: no mature OAuth 2.1 authorization server library; background jobs,
   Windows service hosting, rate limiting, OpenAPI and data protection must be assembled by
   hand; Serverpod needs Postgres and its own code generator, dart_frog's future is less certain;
   the owner prefers C#.
5. **Custom server in C#** (ASP.NET Core minimal APIs, EF Core). Pros: the owner's strongest
   stack; mature libraries for everything the server needs: OpenIddict (OAuth 2.1 / OpenID
   Connect authorization server with PKCE and pre-registered clients), Google sign-in,
   `BackgroundService` and Quartz.NET for jobs, built-in rate limiting, OpenAPI generation,
   ASP.NET Core Data Protection, `UseWindowsService` for running as a Windows service, Linux
   containers via `dotnet publish /t:PublishContainer`, EF Core with SQLite and Postgres
   providers, the official MCP C# SDK. Cons: no code sharing with the Dart packages: the Spendee
   Firestore client and the Trading 212 client are ported when their jobs move to the server,
   and the app gets a generated Dart client instead of shared models; a second language and SDK
   in the repository and CI.

### Offline sync

1. **PowerSync (self-hosted Open Edition).** Pros: proven local-first sync with partial
   replication and a strong Flutter SDK. Cons: needs Postgres with logical replication plus the
   PowerSync service and its storage, all as containers; source-available licence; writes still
   go through our own API; heavy for two users on a PC.
2. **ElectricSQL.** Cons: read-path only, Postgres only, no maintained Dart client. Rejected.
3. **CRDTs** (for example `sqlite_crdt` and `crdt_sync` in Dart). Pros: automatic merge with a
   hybrid logical clock. Cons: the server side exists only in Dart; field-level CRDT merge is
   more than two users need; money records want an explicit conflict decision, not a silent
   merge.
4. **Hand-written sync over drift with a change log (chosen).** Every synced table already
   follows the sync-ready rules (client UUID, `createdAt`, `updatedAt`, `deletedAt`). The server
   adds a monotonic change number per row; clients pull changes after their cursor and push
   their dirty rows. Pros: small, testable, no extra service, fits any server and database.
   Cons: we write and test the protocol and conflict handling ourselves.

### Reaching the server from outside

1. **Home Wi-Fi only.** Safest; no sync away from home. Rejected by the owner.
2. **Private VPN (Tailscale) for everything.** Server never public. Cons: a VPN app on both
   phones (one VPN at a time on Android and iOS); the MCP connector and the bank redirect
   cannot work, because they are called from the internet. Rejected: it blocks TREK-71 and
   TREK-61.
3. **Fully public: one HTTPS tunnel for every path, everything behind OAuth (chosen by
   the owner).** Tailscale Funnel (free, fixed `*.ts.net` name, no domain needed) or Cloudflare
   Tunnel (free, needs a domain on Cloudflare). No ports opened on the router, no app on the
   phones. Cons: every sync, attachment and web frontend path is internet-facing, so OAuth,
   rate limiting and updates carry the whole defence of the financial data; scanners find the
   name through Certificate Transparency at once; a flood reaches the PC (no WAF on Funnel);
   attachment sync goes through Funnel's unpublished bandwidth limits.
4. **Hybrid: public only where the internet must call in, the rest on the tailnet (added by the
   review).** Funnel publishes one port with only the OAuth and OpenID endpoints (sign-in,
   token, discovery, the RFC 9728 metadata), `/mcp` and the Enable Banking callback. The sync,
   attachment and web frontend API is on a second port published with `tailscale serve`, so
   only devices in the owner's tailnet reach it; it still requires OAuth tokens. Pros: the bulk
   of the financial data and the largest attack surface (sync writes, uploads) are not on the
   internet; a stolen token alone is not enough to read data from outside; attachment traffic
   goes directly over WireGuard, not through Funnel's relays. Cons: the Tailscale app on both
   phones and on any browser device for the web frontend, signed in to the owner's tailnet (the
   partner can be given only the PC through node sharing); it occupies the single VPN slot on
   Android and iOS, so a work or commercial VPN conflicts with it; sync away from home stops
   while Tailscale is switched off on a phone (the app keeps working offline and syncs later);
   one more thing to set up. The server code is the same as in option 3: the difference is
   tunnel configuration, so the owner can switch between 3 and 4 later without a code change.

## Decision

Build a **custom ASP.NET Core server (C#, .NET 10 LTS)** that runs on the owner's Windows PC as
a Windows service, stores data in **SQLite through EF Core** and attachments in a
content-addressed folder, is reachable from outside through an **HTTPS tunnel** with **every
data endpoint behind OAuth**, and syncs with the apps through a **hand-written pull/push
protocol** over drift. The same build runs later in a Linux container on a VPS or a hosting
service. The tunnel makes **every path public** (exposure A, the owner's choice); the hybrid
exposure stays documented as the alternative, see *Exposure*. Nothing else in this record
depends on that choice.

### Server

- Folder `server/` in this repository: a .NET solution (`Spundee.Server` web app,
  `Spundee.Server.Tests`), .NET SDK version pinned in `global.json`.
- ASP.NET Core minimal APIs grouped by feature; EF Core migrations; OpenAPI document generated
  at build time (the OpenAPI and Swagger UI endpoints are off in production).
- Jobs as hosted services on Quartz.NET (persistent job store in the same database), each
  idempotent and driven by a stored cursor, so a run missed while the PC was off is caught up
  at the next start.
- Configuration through the standard .NET configuration sources; paths default to
  `%PROGRAMDATA%\spundee\server` on Windows and `/var/lib/spundee` in a container.
- Tests: xUnit, `WebApplicationFactory` integration tests against a temporary SQLite file.
  CI adds `dotnet format --verify-no-changes`, `dotnet build` and `dotnet test` next to the
  Flutter checks.

### Data

- **SQLite** (one file, WAL mode) through EF Core: no database service to run on the PC, a
  consistent backup with `VACUUM INTO`, and enough for two users on a VPS too. Portable column
  types (text, integer) and client UUIDs as in ADR-0011. A later move to Postgres through the
  EF Core provider is possible but not free: the sync change counter relies on SQLite's single
  writer (see *Sync protocol*).
- **Attachments** in a folder keyed by SHA-256 (as ADR-0011), behind an `IBlobStore` interface,
  so S3-compatible object storage can replace it on hosting.
- Money as integer minor units, dates and times as ISO text, UTC timestamps, as in
  `docs/ARCHITECTURE.md`.

### Accounts and authentication

- The server is its own **OAuth 2.1 / OpenID Connect authorization server** (OpenIddict).
  Users sign in with **Google**. Only accounts on an allowlist in the server configuration (not
  in the repository) are accepted: the owner and the partner. The allowlist matches the Google
  subject (`sub`) and requires `email_verified`; the e-mail address alone is not trusted.
- **All clients are pre-registered** in the server configuration; **dynamic client registration
  is off** (OpenIddict does not offer it, and on a public server open registration would let
  anyone register a client with their own redirect URI and phish an allowlisted user):
  - the Flutter app: authorization code with PKCE (`flutter_appauth` on Android and iOS, a
    loopback redirect on Windows, a redirect page on web), short-lived access tokens, rotating
    refresh tokens;
  - the web frontend (TREK-106): the same flow as a browser client;
  - claude.ai: a client registered as "your own OAuth client" in the connector settings, with the
    redirect `https://claude.ai/api/mcp/auth_callback`; Claude Code, if used, as a second client
    with loopback redirects. The MCP endpoint publishes protected resource metadata (RFC 9728)
    with `resource` equal to the MCP URL and requires PKCE `S256`.
- Tokens carry an audience per resource: the app API (sync, attachments, web frontend reads)
  and `/mcp` are separate audiences, so a token issued to claude.ai cannot call the sync API.
- No endpoint answers without a valid token, except the OAuth and OpenID endpoints and their
  metadata, the sign-in pages, the Enable Banking consent callback (which checks its one-time
  `state`) and a health check that returns no data.

### Exposure

The server listens on `localhost` only; the tunnel forwards to it. Two configurations were
compared, with the same server code; the owner chose A and can switch to B later:

| | A. Fully public (chosen) | B. Hybrid (documented alternative) |
|---|---|---|
| Public through Funnel (port 443) | Every path | Only OAuth/OpenID endpoints and metadata, sign-in pages, `/mcp`, the Enable Banking callback |
| Sync, attachments, web frontend API | Public, behind OAuth | Tailnet only (`tailscale serve` on a second port), still behind OAuth |
| Apps on the phones | Spundee only | Spundee plus the Tailscale app, signed in to the owner's tailnet (partner via node sharing of the PC) |
| Away-from-home sync | Always, when the PC is on | When the PC is on and Tailscale is on in the phone |
| Attack surface on the internet | All endpoints, including writes and uploads | Sign-in, token, MCP and callback only |
| A stolen access token | Reads and writes data from anywhere | Useless outside the tailnet (except an MCP token on `/mcp`) |
| Attachment traffic | Through Funnel relays and their unpublished bandwidth limits | Direct over WireGuard |
| Conflicts | None | Takes the one VPN slot on Android and iOS |

**Chosen: A (fully public)**, by the owner on 2026-12-21, because they do not want a VPN app on
the phones. This session had recommended B: it keeps the financial data and every write path off
the internet for the price of one app on each phone. A is acceptable because the server is built
for it anyway (OAuth on every data endpoint, the rules below). **B stays the documented
alternative**: switching to it later is configuration (a second listener port and tunnel
settings), not a code rewrite, and is worth revisiting if the threat picture changes.

Tunnel choice: **Tailscale Funnel** first (`https://<pc>.<tailnet>.ts.net`, free, no domain;
Tailscale is installed only on the PC, the phones need nothing). If Funnel proves unreliable on Windows, **Cloudflare Tunnel** with a
domain the owner registers (about 10 EUR a year); with it, TLS ends at Cloudflare, so Cloudflare
can read the traffic, including financial data and tokens, and B then uses Cloudflare only for
the public paths and `tailscale serve` for the rest.

Rules for either configuration:

- OAuth on every data endpoint; the allowlist; ASP.NET Core rate limiting per client and per IP
  on sign-in and token endpoints.
- Every tunnelled request reaches Kestrel from loopback. The server never grants extra access
  because a request comes from loopback, and it has **no HTTP admin endpoint at all**. For rate
  limiting and logs it reads the client address from the forwarded header (`X-Forwarded-For`
  from Funnel, `CF-Connecting-IP` from Cloudflare), trusted only from the loopback proxy.
- Request size limits, including attachment uploads; request logging without bodies or tokens.
- The tunnel can be switched off with one command.
- The public name is the OAuth issuer. Changing it (for example to a domain when moving to
  hosting) means every client signs in once more; to avoid that, the owner may register a
  domain from the start.

### Secrets

- Secrets the server holds: the Spendee refresh tokens (ADR-0010), the Trading 212 key and
  secret (ADR-0020), the Enable Banking application private key (TREK-61), the market data API
  key (TREK-62), the OAuth signing and encryption keys, the Google OAuth client secret.
- Stored encrypted in the database with **ASP.NET Core Data Protection**. The Data Protection
  key ring is protected with an **X.509 certificate** (`ProtectKeysWithCertificate`), not with
  user-scope DPAPI. On the PC the certificate and its private key live in the Windows
  certificate store (LocalMachine), where Windows protects the private key with DPAPI and an ACL
  that grants read access to the service account only. On hosting the same certificate comes
  from a file or the provider's key vault. This is configuration, not code.
- The owner keeps a **password-protected export (PFX) of that certificate**, made once at setup,
  in their password manager or another place outside the backup folder. With the key ring from
  the backup and this export, the data restores on any machine; the export is also what makes
  the move to hosting possible, so it is made while the original PC works.
- Secrets are entered only by the owner, with `Spundee.Server.exe secrets set <name>` in their
  own console, at a hidden prompt. The command does not touch the key ring itself: it sends the
  value to the running service over a **local named pipe** whose ACL admits only the owner's
  Windows user (and the service), and the service encrypts and stores it under its own identity.
  The pipe is not HTTP and is not reachable through the tunnel. In a container the same command
  runs inside the container with `docker exec`. Claude never sees secrets; they never appear in
  logs, output, the repository or Trekker.

### Sync protocol

- Device: drift is the source of truth. Every synced row carries the sync-ready columns, the
  server `version` it was last based on, and a **set of changed field groups** since that
  version (empty when clean). The device records the set when it writes, not at push time.
- Server: every synced row carries a `version` from one global, monotonic change counter, the id
  of the user who changed it last, and the server time of that change. Which rows a user may
  see is decided by wallet membership (shared wallets, EPIC-6).
- **Field groups.** Each synced table declares groups of fields that are only ever merged
  together. Examples: money (`amount`, `currency`, `originalCurrency`, `originalAmount`,
  `exchangeRate`); placement (`walletId`, `categoryId`, `type`); description (`note`, `payee`);
  date (`date`, `time`). A field that belongs to no named group is its own group.
- **Pull**: `GET /sync/changes?since=<cursor>` returns rows with `version > cursor` that the
  user may see, including tombstones, in pages, with the new cursor.
- **Push**: `POST /sync/changes` with a client-generated push id sends dirty rows, each with its
  base `version`, its changed groups and the values of those groups. Rules:
  - If the server row has not changed since the base version, the changed groups are applied.
  - If it has changed (another member or another device), the server compares changed groups.
    Groups changed on only one side are taken from that side.
  - A group changed on both sides is not merged field by field. For the **money group**, the
    server keeps its own value, marks the row `conflict` and stores the client's value in the
    conflict log; the user decides in the app, because money records need an explicit
    decision, not a silent merge (see *Offline sync*, option 3). For other groups the side with the later change wins as a whole group, where the
    client's time is clamped to the server's receive time; the losing group is kept in the
    conflict log.
  - A delete wins over an edit only if it is later; an edit after a delete restores the row.
  - The server rejects a row whose id belongs to a wallet the user cannot see, and a change that
    moves a row into such a wallet.
  - A push is applied in one transaction and deduplicated by push id, so a retry after a dropped
    connection returns the earlier result instead of logging a conflict with itself.
- The single global counter is safe because SQLite has one writer at a time. On Postgres,
  sequence values can commit out of order, so a move to Postgres needs a different cursor
  (for example a transaction-id based one); TREK-27 notes it.
- TREK-27 owns the details and may refine the rules within these constraints: the groups per
  table, paging, membership changes, tombstone retention, attachment sync and the conflict UI
  (see *Follow-up work*).
- The app talks to the server through a Dart client generated from the server's OpenAPI
  document, in a pure-Dart package (`packages/spundee_api`), which the CLIs can use too.

### Server jobs while the server is on the PC

| Job | Behaviour on the PC | When the PC is off |
|---|---|---|
| Sync with the apps | Phones push and pull through the tunnel. | Apps work offline and queue changes; they sync when the server is back. |
| Spendee sync (EPIC-7) | Server job with the stored refresh token, incremental by `updatedAt`. Ported from `spundee_ledger` to C# when TREK-35/36/37 are built. | Catches up from its cursor at start. |
| PSD2 polling (TREK-61) | Job polls Enable Banking up to four times a day per account; the consent redirect comes back to the public name. | Missed polls are not needed: the next poll asks for the missing date range. Re-consent every 90–180 days needs the server up. |
| Trading 212 import (TREK-62, ADR-0020) | The CLI stays as it is for now; a later task moves the import into a server job (port of the small HTTP client). | Catches up by cursor; the API returns history. |
| Market data and FX (TREK-62) | Daily job after market close. | Fetches the missing days by date range at start. |
| Entry record store (TREK-92) | Server is the store; the ledger CLI uses an HTTP implementation of the `spundee_records` store interface. | Entry needs the PC anyway (Remote Control); with the PC off, entry is not possible, as today. |
| Remote MCP connector (TREK-71) | Optional on the PC: the same server serves `/mcp` under the same OAuth. | claude.ai reports the connector unreachable; entry waits until the PC is on. |

The PC sleeping at night is acceptable for all jobs. When the owner travels with the PC off for
long, PSD2 consent renewal and away-from-home sync are the things that stop; moving to hosting
removes that.

### Backups

- A nightly job (and on demand) writes a consistent SQLite snapshot with `VACUUM INTO`, copies
  new attachment files, and copies the Data Protection key ring, to a backup folder the owner
  chooses (a second disk, or a synced cloud folder). When the folder is a cloud folder, the
  snapshot **and the attachments** are encrypted with a key the owner keeps. Rotation: 14 daily,
  8 weekly, 12 monthly.
- A restore command and a restore test in CI (snapshot, restore, compare counts and hashes),
  plus a periodic restore drill on a real backup on another machine, using the certificate
  export (see *Secrets*).
- The key ring in the backup is readable only with the certificate. Without the certificate
  export the data restores, but the encrypted secrets are lost and the owner enters them again.
  This replaces the separate local backup of the entry record store (TREK-91) once the store
  moves to the server.

### Moving to hosting later

The same build is published as a Linux container (or a self-contained binary). On the original
PC, while it still works, make sure the certificate export exists. Then copy the SQLite snapshot,
the attachment folder and the key ring, install the certificate from the export on the new host,
point the public name at the new host (Tailscale on the VPS with the same machine name, or the
Cloudflare Tunnel or DNS), and start it. No code change; only configuration.

## Consequences

- The owner maintains the server in the language they know best, with mature libraries for
  OAuth, jobs, Windows service hosting and MCP.
- The repository gains a second stack: .NET SDK pinned in `global.json`, a CI job for the
  server, and a generated Dart API client. Models are defined once on the server and generated
  for Dart; hand-written Dart models for synced data are not duplicated.
- Logic that exists only in Dart today is ported to C# when its job moves to the server: the
  Spendee Firestore client (EPIC-7) and the Trading 212 client. The Dart CLIs keep working
  meanwhile; entry stays in Dart (ADR-0006).
- The whole server is on the internet (exposure A). Its security depends on OAuth, the
  allowlist, rate limiting and timely updates; any endpoint added later must require a token.
  A security review is part of the first server PR.
- Switching to the hybrid exposure (B) later stays possible by configuration: a second loopback
  listener port for the sync, attachment and frontend API, published with `tailscale serve`, and
  the Tailscale app on the phones. No change to the API or the clients other than the base URL.
- Away-from-home sync and the MCP connector depend on the PC being on and the tunnel working.
- Shared wallets and conflicts are handled by our own protocol; it needs thorough tests
  (two clients, concurrent edits, deletes, retries, membership changes).
- Without dynamic client registration, each MCP client (claude.ai, Claude Code) is registered by
  hand in the server configuration. Revisit if OpenIddict adds DCR or CIMD and a client needs it.
- Revisit when: the PC is off too often for the owner's needs (move to hosting); the user count
  grows beyond the household (Postgres, PowerSync); Tailscale Funnel's free terms change.

### Follow-up work

1. **Server skeleton**: `server/` solution, .NET pin, Windows service, SQLite with EF Core
   migrations, health check, OpenAPI (off in production), request size limits, CI job, test
   setup.
2. **Tunnel setup and hardening**: exposure A with Tailscale Funnel (fallback Cloudflare Tunnel;
   if chosen, document that Cloudflare terminates TLS and can read the traffic). Notes for this
   task:
   - should the hybrid (B) ever be chosen, do not rely on Funnel path mappings alone: the server
     listens on two loopback ports, maps the public route groups (OAuth/OpenID, `/mcp`, the bank
     callback) only on the Funnel port and the sync, attachment and frontend API only on the
     tailnet port, so a tunnel misconfiguration cannot expose sync;
   - never trust loopback; read the client address from `X-Forwarded-For` (Funnel) or
     `CF-Connecting-IP` (Cloudflare), trusted only from the loopback proxy, for rate limiting
     and logs; no HTTP admin endpoint;
   - the public name is listed in Certificate Transparency logs and will be scanned at once;
     there is no WAF, so a flood reaches the PC;
   - measure Funnel bandwidth with real attachment sizes (Funnel limits are not published);
   - a runbook: rebuilding and redeploying the Windows service, .NET runtime patching
     (framework-dependent through Microsoft Update or self-contained rebuilds), Tailscale or
     `cloudflared` auto-update; Dependabot only opens PRs;
   - security review.
3. **Accounts and sign-in** (TREK-26, updated): OpenIddict with pre-registered clients only (no
   DCR), Google sign-in, allowlist on Google `sub` with `email_verified`, separate audiences for
   the app API and `/mcp`, PKCE clients for Android, iOS, Windows, web and the web frontend.
4. **Secret store**: Data Protection with the certificate-protected key ring, the certificate
   export at setup, the `secrets` command over a local named pipe. Notes for this task:
   - named pipe: reject remote clients (`PIPE_REJECT_REMOTE_CLIENTS`, or a deny entry for
     `NT AUTHORITY\NETWORK`), since a pipe is reachable over SMB from the LAN;
   - against pipe squatting, the service creates the pipe as its first instance
     (`FILE_FLAG_FIRST_PIPE_INSTANCE`), and the command checks that the pipe server is the
     service (`GetNamedPipeServerProcessId` or the owner SID) before it sends a value;
   - the service checks the caller's identity itself, not only through the ACL, and the pipe
     accepts `set` only, never `get`;
   - certificate renewal: keep old certificates available (for example
     `UnprotectKeysWithAnyCertificate`) so keys protected with an older certificate still
     decrypt;
   - after the PFX export, make the private key non-exportable; note in the runbook that local
     administrators can still read it, which is acceptable on a single-owner PC.
5. **Backups**: nightly snapshot job, encryption of the snapshot and the attachments for cloud
   folders, rotation, restore command, CI restore test and a periodic restore drill (takes over
   TREK-91's goal for the server store).
6. **Generated Dart API client** package `packages/spundee_api`.
7. **Sync engine** (TREK-27, updated): field groups per table, protocol details, drift side in
   the app, server side, conflict log and UI. Notes for this task:
   - membership changes: a row that becomes visible needs a backfill, a row that stops being
     visible needs a purge on the device; a plain cursor misses both;
   - tombstone retention, and a full resync when a client's cursor is older than the purge;
   - reject pushes for rows in wallets the user cannot see, or moves into such wallets;
   - clock skew: clamp client times to server time, or use a hybrid logical clock;
   - push idempotency by push id;
   - the global counter relies on SQLite's single writer; a Postgres move needs another cursor;
   - attachments: upload before the row that references them, access check through a
     referencing row the user may see, garbage collection of orphans.
8. **Web frontend** (TREK-106): uses the same OAuth server as a pre-registered browser client
   and may be served by the ASP.NET server; with exposure A it is public behind OAuth.
9. Existing tasks that now depend on the skeleton: TREK-92 (entry store to the server),
   TREK-71 (MCP connector, optional while on the PC), TREK-61 (PSD2), TREK-62 (market data),
   TREK-35 (Spendee sync design), and a new task to move the Trading 212 import into a server
   job. Note for that task: `docs/research/investments-data.md` recommends restricting the
   Trading 212 key to the backend's IP address, which does not fit a home PC with a changing
   public IP; leave the restriction off on the PC, or set it after a move to a host with a fixed
   IP.
