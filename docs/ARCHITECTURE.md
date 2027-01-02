# Architecture

Status: **initial draft**. Decisions marked *(proposed)* are confirmed in their own Trekker task
before implementation, and each confirmed decision gets a decision record in
[`decisions/`](decisions/README.md) linked from here.

## Principles

- **Local-first, sync later.** The app works fully offline. A server sync layer is added on top
  without changing the domain model.
- **Feature-first structure**, thin UI, logic in testable Dart classes.
- **Money is integers.** Amounts are stored in haléře (1/100 CZK) as `int`. Never `double`.
- **Single currency (CZK)** for now. All formatting goes through one `Money` formatter so
  multi-currency can be added later. Foreign-currency payments are stored converted to CZK at
  the day's rate, keeping the original amount and currency for reference (TREK-49).
- **English only.** No localization framework yet; keep user-facing strings in the widget layer
  (not scattered in logic) to ease later extraction.

## Stack

| Concern | Choice |
|---|---|
| Flutter SDK | Pinned exact version in `pubspec.yaml`, explicit upgrades ([ADR-0004](decisions/0004-pin-flutter-version.md)) |
| Material widgets | `material_ui` package (replaces deprecated `package:flutter/material.dart`) |
| State management / DI | Riverpod *(proposed)* |
| Navigation | go_router *(proposed)* |
| Local DB | drift (SQLite; web via WASM, Windows/Android native) *(proposed)* |
| Immutable models | freezed + json_serializable *(proposed)* |
| Charts | fl_chart *(proposed)* |
| Backend server | ASP.NET Core (C#, .NET 10 LTS) on the owner's Windows PC as a Windows service, later a Linux container ([ADR-0021](decisions/0021-backend-and-sync.md)) |
| Server database | SQLite through EF Core; attachments in a SHA-256 keyed folder (ADR-0021) |
| Auth | Own OAuth 2.1 / OpenID Connect server (OpenIddict), pre-registered clients only, Google sign-in, user allowlist (ADR-0021, implementation ADR-0025) |
| Sync | Hand-written pull/push over drift with a server change counter (ADR-0021) |
| Remote access | HTTPS tunnel (Tailscale Funnel, fallback Cloudflare Tunnel), fully public, every data endpoint behind OAuth (ADR-0021) |
| Web frontend | React + TypeScript SPA (Vite) in `frontend/`, served by the ASP.NET server from the same origin, cookie BFF (tokens stay on the server), TanStack Router/Query/Table, Mantine, Apache ECharts ([ADR-0023](decisions/0023-web-frontend-stack.md), implementation [ADR-0028](decisions/0028-web-frontend-implementation.md)) |
| Tests | flutter_test, mocktail, drift in-memory DB |

## Layout

```
lib/
  main.dart
  app/                 # App widget, router, theme, bootstrap
  core/                # Shared: money, dates, ids, errors, db setup, sync engine
  features/
    <feature>/
      data/            # drift tables/DAOs, repositories implementations
      domain/          # models, repository interfaces, pure logic
      presentation/    # widgets, screens, Riverpod providers/controllers
test/                  # mirrors lib/
packages/              # pure-Dart packages (no Flutter), part of the pub workspace
  spundee_ledger/      # ledger adapter, Spendee client, `ledger` CLI (ADR-0006, ADR-0009)
  spundee_records/     # entry record store: payment sources, attachments (ADR-0011)
  spundee_invest/      # read-only Trading 212 history import, `invest` CLI (ADR-0020), realised gains report (ADR-0022); the server has its own import (ADR-0027)
  spundee_api/         # generated Dart client of the server API (ADR-0021, TREK-111)
tool/                  # scripts; tool/ledger.cmd runs the ledger CLI, tool/invest.cmd the invest CLI
server/                # ASP.NET Core backend (.NET solution), ADR-0021
frontend/              # web frontend for browsing backend data (React + TypeScript, Vite), ADR-0023, ADR-0028
web/                   # web platform folder of the Flutter app
```

Pure-Dart packages under `packages/` are members of the pub workspace declared in the root
`pubspec.yaml`, so `flutter pub get` resolves them together with the app. Their tests run with
`dart test` in the package folder (also in CI).

## Sync-ready data model

Every synced table has:

- `id` — UUID v4 string, generated on the client (no server-assigned ids).
- `createdAt`, `updatedAt` — UTC timestamps, `updatedAt` bumped on every change.
- `deletedAt` — nullable; deletes are soft (tombstones) so they can sync.
- `syncState` *(later)* — dirty flag / last synced version.

Conflict policy ([ADR-0021](decisions/0021-backend-and-sync.md)): the server keeps
a monotonic `version` per row; a push names the version it was based on and the field groups
it changed. On a concurrent change, groups changed on one side are taken; a money group changed
on both sides becomes a conflict the user resolves; other groups changed on both sides go as a
whole to the later change (client time clamped to server time); losing values are kept in a
conflict log. Details in the sync engine task (TREK-27).

## Backend

Decided in [ADR-0021](decisions/0021-backend-and-sync.md):

- An ASP.NET Core server in `server/` runs on the owner's Windows PC as a Windows service and
  listens on `localhost`. An HTTPS tunnel (Tailscale Funnel, fallback Cloudflare Tunnel) makes
  it reachable from the phones and from claude.ai. Every path is public (no VPN app on the
  phones); a hybrid with the sync API on the Tailscale network stays a documented alternative.
  Setup, off switch, forwarded headers and the runbook: [server-exposure.md](server-exposure.md).
  Every data endpoint requires an OAuth token from the server's own
  authorization server (pre-registered clients, Google sign-in, allowlist of two users).
- `/mcp` is the MCP endpoint for Claude, for the owner only. So far it only reports its status;
  the plan for the ledger tools is [ADR-0029](decisions/0029-remote-mcp-connector.md) (Proposed).
- SQLite through EF Core, attachments in a content-addressed folder, secrets encrypted with
  ASP.NET Core Data Protection (key ring protected with a certificate the owner also keeps as an
  export), nightly backups (`VACUUM INTO` snapshots, optionally encrypted to an owner-held key,
  14/8/12 rotation, restore command; [ADR-0024](decisions/0024-server-backups.md)).
- Server jobs (Spendee sync, PSD2 polling, market data, later the Trading 212 import) run on
  Quartz.NET, are idempotent and catch up after the PC was off.
- The app and the CLIs talk to it through a Dart client generated from the server's OpenAPI
  document (`packages/spundee_api`).
- The same build moves later to a Linux container on a VPS or a hosting service by copying the
  data and changing configuration.
- Server layout, commands, configuration, Windows service install and container build:
  [server/README.md](../server/README.md).

## Core domain (first cut)

Superseded in part by the scope in [ADR-0002](decisions/0002-product-scope.md): the model also
needs review status, splits, transaction source, external ids (Spendee, bank) and wallet
membership. The full model is designed in TREK-16.

- **Wallet** — a place money lives (cash, bank account, card). Has a starting balance.
- **Category** — income or expense; icon + color; optional parent (sub-categories).
- **Transaction** — wallet, category, amount (signed int haléře), date, note, optional tags.
- **Transfer** — movement between two wallets (not income/expense).
- **Budget** — limit per period for a set of categories.
- **Recurring rule** — template generating future transactions.

## AI-assisted entry

Voice and photo entry runs in a Claude chat, not in the app
([ADR-0006](decisions/0006-claude-chat-as-entry-engine.md)). Claude uses a skill and a small
ledger CLI (Spendee first, Spundee later, behind a ledger adapter). Entry sessions work in the
isolated `entry/` folder, which holds only entry instructions and skills, no app context
([entry workspace](entry-workspace.md)).

Every transaction entered this way is also recorded in a local **entry record store**
([ADR-0011](decisions/0011-entry-record-store.md)): a SQLite file plus an attachment folder under
`%APPDATA%\spundee\records`, written by the ledger CLI in the same flow as the Spendee batch. It
keeps what Spendee cannot hold: the real payment source (bank account, card, cash; joint account
or not), receipt photos and the Spendee and batch ids. It uses the sync-ready columns described above, moves
to the hosted backend later (TREK-92) and is imported into Spundee when Spundee becomes the
ledger (TREK-72). It never lives in the repository.

## Testing

- Domain logic: plain unit tests.
- Repositories/DAOs: drift in-memory DB.
- Widgets: widget tests for screens with non-trivial behavior.
- Server: xUnit v3 with `WebApplicationFactory` integration tests against a temporary SQLite
  file (`server/tests/`).
- CI runs format check, analyze, tests on every PR; a second job runs `dotnet format
  --verify-no-changes`, `dotnet build` and `dotnet test` for `server/`; a third checks
  `frontend/` (types, lint, format, Vitest, build, generated API types up to date).
