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
| Sync backend | **Undecided** — Supabase vs PocketBase vs custom; separate decision task |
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
  spundee_invest/      # read-only Trading 212 history import, `invest` CLI (ADR-0020)
tool/                  # scripts; tool/ledger.cmd runs the ledger CLI, tool/invest.cmd the invest CLI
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

Conflict policy (initial proposal): last-write-wins per record by `updatedAt`.
Refined in the sync design task.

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
- CI runs format check, analyze, tests on every PR.
