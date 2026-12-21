# ADR-0021: Backend on the home PC: an ASP.NET Core server with SQLite, a public tunnel with OAuth, and hand-written sync

- **Status**: Proposed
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
  and over syncing on home Wi-Fi only.
- **Remote MCP connector**: no firm need yet ("not sure"). With the public tunnel chosen it can
  be served from the PC under the same OAuth when it is built (TREK-71).

### Facts checked for this record

- A claude.ai custom connector is called from Anthropic's cloud, so the MCP server must be
  reachable from the public internet over HTTPS. Claude supports OAuth with dynamic client
  registration or a pre-registered client whose redirect URL is
  `https://claude.ai/api/mcp/auth_callback`
  ([custom connectors](https://claude.com/docs/connectors/custom/add-unlisted)).
- The official MCP C# SDK reached 1.0 in March 2026 and 2.0 in July 2026; the package
  `ModelContextProtocol.AspNetCore` serves Streamable HTTP and supports the MCP authorization
  spec ([1.0 announcement](https://devblogs.microsoft.com/dotnet/release-v10-of-the-official-mcp-csharp-sdk/),
  [2.0 announcement](https://devblogs.microsoft.com/dotnet/announcing-v20-of-the-official-mcp-csharp-sdk/)).
- Tailscale Funnel publishes one local port on a fixed public HTTPS name
  `<machine>.<tailnet>.ts.net` (ports 443, 8443 or 10000 only), with the certificate managed by
  Tailscale and TLS ending on the PC; it is part of the free Personal plan, which is for
  non-commercial use ([Funnel](https://tailscale.com/kb/1223/), [CLI](https://tailscale.com/kb/1311/funnel)).
  On Windows the command runs from an Administrator console. One user reported Funnel shown as
  active on Windows but unreachable from outside (forum report, not confirmed).
- Cloudflare Tunnel (`cloudflared`, runs as a Windows service) is free but needs a domain whose
  DNS is on Cloudflare.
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
- ADR-0020 (Trading 212 import CLI, PR #31) — consistent with; it chose a local CLI "until the
  backend exists" and DPAPI for the key. This record keeps DPAPI on the PC, behind a portable
  abstraction, and moves the import to a server job later (TREK-62 and a follow-up).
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
   Connect authorization server, PKCE, dynamic client registration), Google sign-in,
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
2. **Private VPN (Tailscale) on the PC and both phones.** Server never public. Cons: a VPN app
   on both phones (one VPN at a time on Android and iOS); the MCP connector and the bank
   redirect still need a public endpoint. Not chosen by the owner.
3. **Public HTTPS tunnel, everything behind OAuth (chosen by the owner).** Tailscale Funnel
   (free, fixed `*.ts.net` name, no domain needed) or Cloudflare Tunnel (free, needs a
   domain on Cloudflare). No ports opened on the router. Cons: the server is on the internet,
   so authentication, rate limiting and updates carry the whole defence.

## Decision

Build a **custom ASP.NET Core server (C#, .NET 10 LTS)** that runs on the owner's Windows PC as
a Windows service, stores data in **SQLite through EF Core** and attachments in a
content-addressed folder, is reachable from outside through a **public HTTPS tunnel** with
**every endpoint behind OAuth**, and syncs with the apps through a **hand-written pull/push
protocol** over drift. The same build runs later in a Linux container on a VPS or a hosting
service.

### Server

- Folder `server/` in this repository: a .NET solution (`Spundee.Server` web app,
  `Spundee.Server.Tests`), .NET SDK version pinned in `global.json`.
- ASP.NET Core minimal APIs grouped by feature; EF Core migrations; OpenAPI document generated
  at build time.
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
  types (text, integer) and client UUIDs as in ADR-0011, so a move to Postgres through the
  EF Core provider stays possible if it is ever needed.
- **Attachments** in a folder keyed by SHA-256 (as ADR-0011), behind an `IBlobStore` interface,
  so S3-compatible object storage can replace it on hosting.
- Money as integer minor units, dates and times as ISO text, UTC timestamps, as in
  `docs/ARCHITECTURE.md`.

### Accounts and authentication

- The server is its own **OAuth 2.1 / OpenID Connect authorization server** (OpenIddict).
  Users sign in with **Google**; only accounts on an allowlist kept in the server configuration
  (not in the repository) are accepted: the owner and the partner.
- The apps use the authorization code flow with PKCE (`flutter_appauth` on Android and iOS, a
  loopback redirect on Windows, a redirect page on web) and get short-lived access tokens plus
  rotating refresh tokens.
- The MCP endpoint uses the same authorization server, with dynamic client registration or a
  pre-registered claude.ai client, as the MCP authorization spec and claude.ai expect.
- No endpoint answers without a valid token, except the OAuth and OpenID discovery endpoints,
  the sign-in pages, the Enable Banking consent callback (which checks its one-time `state`)
  and a health check that returns no data.

### Reaching the server

- The server listens on `localhost` only. A tunnel publishes it on one public HTTPS name.
  First choice **Tailscale Funnel** (`https://<pc>.<tailnet>.ts.net`, free, no domain); if Funnel
  proves unreliable on Windows, **Cloudflare Tunnel** with a domain the owner registers
  (about 10 EUR a year). The setup task (follow-up) tries Funnel first.
- Defence for a public server: OAuth on every data endpoint; the user allowlist; ASP.NET Core
  rate limiting per client and per IP on sign-in and token endpoints; HTTPS only (the tunnel
  terminates TLS on the PC for Funnel, at Cloudflare for Cloudflare Tunnel); no admin or secret
  endpoints over the tunnel (see Secrets); request logging without bodies or tokens; automatic
  .NET and package security updates through Dependabot; the tunnel can be switched off with one
  command.
- The public name is the OAuth issuer. Changing it (for example to a domain when moving to
  hosting) means every client signs in once more; to avoid that, the owner may register a
  domain from the start and use Cloudflare Tunnel.

### Secrets

- Secrets the server holds: the Spendee refresh tokens (ADR-0010), the Trading 212 key and
  secret (ADR-0020), the Enable Banking application private key (TREK-61), the market data API
  key (TREK-62), the OAuth signing and encryption keys, the Google OAuth client secret.
- Stored encrypted in the database with **ASP.NET Core Data Protection**. On the PC the key ring
  is protected with **Windows DPAPI** (`ProtectKeysWithDpapi`, the service account's user
  scope), as ADR-0020 chose for the CLI. On hosting the key ring is protected with a
  certificate or the provider's key vault, configured, not coded: the abstraction is what makes
  the move portable.
- Secrets are entered only by the owner, through a local admin command
  (`Spundee.Server.exe secrets set <name>`) with a hidden prompt, which talks to the database
  directly, never over the tunnel. Claude never sees them. They never appear in logs, output,
  the repository or Trekker.

### Sync protocol

- Device: drift is the source of truth; every synced row carries the sync-ready columns plus a
  dirty flag and the last server version it saw.
- Server: every synced row carries a `version` from one global, monotonic change counter and the
  id of the user who changed it last. A row a user may see is decided by wallet membership
  (shared wallets, EPIC-6).
- **Pull**: `GET /sync/changes?since=<cursor>` returns rows with `version > cursor` that the
  user may see, including tombstones, in pages, with the new cursor.
- **Push**: `POST /sync/changes` sends dirty rows, each with the `version` it was based on. If
  the server row did not change since, the server applies it and returns the new version.
  If it changed (a concurrent edit by the other member or another device), the server merges
  per field: fields changed on only one side are taken; for a field changed on both sides the
  later `updatedAt` wins, and the losing value is kept in a conflict log that the app can show.
  A delete wins over an edit only if it is later; an edit after a delete restores the row.
- Rows are written in one transaction per push; pushes are idempotent (client ids, base
  versions), so a retry after a dropped connection is safe.
- TREK-27 designs the details (tables in scope, paging, clock skew guard, conflict UI) and may
  refine the merge rule; this record fixes only the shape.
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
  chooses (a second disk, or a synced cloud folder; the snapshot is then encrypted with a
  password the owner keeps). Rotation: 14 daily, 8 weekly, 12 monthly.
- A restore command and a restore test in CI (snapshot, restore, compare counts and hashes).
- Without the key ring, encrypted secrets cannot be read; restoring data without it means the
  owner re-enters the secrets. This replaces the separate local backup of the entry record
  store (TREK-91) once the store moves to the server.

### Moving to hosting later

The same build is published as a Linux container (or a self-contained binary). Copy the SQLite
snapshot, the attachment folder and the key ring (re-protected for the new host), point the
public name at the new host (Tailscale Funnel on the VPS with the same machine name, or the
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
- The server is public. Its security depends on OAuth, the allowlist, rate limiting and timely
  updates; any endpoint added later must require a token. A security review is part of the
  first server PR.
- Away-from-home sync and the MCP connector depend on the PC being on and the tunnel working.
- Shared wallets and conflicts are handled by our own protocol; it needs thorough tests
  (two clients, concurrent edits, deletes, retries).
- Revisit when: the PC is off too often for the owner's needs (move to hosting); the user count
  grows beyond the household (Postgres, PowerSync); Tailscale Funnel's free terms change.

### Follow-up work (proposed)

1. **Server skeleton**: `server/` solution, .NET pin, Windows service, SQLite with EF Core
   migrations, health check, OpenAPI, CI job, test setup.
2. **Tunnel setup and hardening**: Tailscale Funnel on the PC (fallback Cloudflare Tunnel),
   rate limiting, request logging rules, a written runbook; security review.
3. **Accounts and sign-in** (TREK-26, updated): OpenIddict, Google sign-in, allowlist, PKCE
   clients for Android, iOS, Windows and web.
4. **Secret store**: Data Protection with DPAPI, the local `secrets` command.
5. **Backups**: nightly snapshot job, rotation, restore command and test (takes over TREK-91's
   goal for the server store).
6. **Generated Dart API client** package `packages/spundee_api`.
7. **Sync engine** (TREK-27, updated): protocol details, drift side in the app, server side,
   conflict log.
8. Existing tasks that now depend on the skeleton: TREK-92 (entry store to the server),
   TREK-71 (MCP connector, optional while on the PC), TREK-61 (PSD2), TREK-62 (market data),
   TREK-35 (Spendee sync design), and a new task to move the Trading 212 import into a server
   job.
