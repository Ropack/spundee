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
  multi-currency can be added later.
- **English only.** No localization framework yet; keep user-facing strings in the widget layer
  (not scattered in logic) to ease later extraction.

## Stack

| Concern | Choice |
|---|---|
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
```

## Sync-ready data model

Every synced table has:

- `id` — UUID v4 string, generated on the client (no server-assigned ids).
- `createdAt`, `updatedAt` — UTC timestamps, `updatedAt` bumped on every change.
- `deletedAt` — nullable; deletes are soft (tombstones) so they can sync.
- `syncState` *(later)* — dirty flag / last synced version.

Conflict policy (initial proposal): last-write-wins per record by `updatedAt`.
Refined in the sync design task.

## Core domain (first cut)

- **Wallet** — a place money lives (cash, bank account, card). Has a starting balance.
- **Category** — income or expense; icon + color; optional parent (sub-categories).
- **Transaction** — wallet, category, amount (signed int haléře), date, note, optional tags.
- **Transfer** — movement between two wallets (not income/expense).
- **Budget** — limit per period for a set of categories.
- **Recurring rule** — template generating future transactions.

## AI-assisted entry

Voice and photo entry runs in a Claude chat, not in the app
([ADR-0005](decisions/0005-claude-chat-as-entry-engine.md)). Claude uses a skill and a small
ledger CLI (Spendee first, Spundee later, behind a ledger adapter). Entry sessions work in the
isolated `entry/` folder, which holds only entry instructions and skills, no app context.

## Testing

- Domain logic: plain unit tests.
- Repositories/DAOs: drift in-memory DB.
- Widgets: widget tests for screens with non-trivial behavior.
- CI runs format check, analyze, tests on every PR.
