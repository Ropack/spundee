# Product

Status: **draft for review with the owner.** Items here feed the Trekker backlog.

## Vision

A fast, private, pleasant personal spending tracker. Everything Spendee does well
(quick entry, wallets, categories, budgets, clear overviews), with better speed of entry,
offline-first reliability, and data the user fully owns.

## Target user

Single person tracking personal finances in CZK, across cash, bank accounts and cards,
on an Android phone, with occasional use on desktop/web.

## Baseline (Spendee-like) features

- Wallets (cash, bank, card) with balances.
- Transactions: expense, income, transfer between wallets.
- Categories with icons/colors; sub-categories.
- Budgets per category/period with progress.
- Overview: spending by category (donut), over time (bars/line), cash flow.
- Recurring transactions.
- Labels/tags, notes.
- Search and filters.
- Export (CSV).
- Sync across devices.

## "Better than Spendee" ideas (to validate)

- **Entry in under 3 seconds**: big numpad-first add screen, smart defaults
  (last category/wallet, time-of-day suggestions), home-screen widget / quick tile.
- **Offline-first**: never blocked by network; sync in the background.
- **Bank CSV import** with rules (auto-categorize by payee/description), duplicate detection.
- **Split transactions** across categories.
- **Honest budgets**: rollover, forecast "at this pace you'll overspend by X".
- **Data ownership**: full export/import (JSON + CSV), self-hostable sync backend.
- **No ads, no dark patterns.**

## Out of scope (for now)

- Multi-currency, localization, shared wallets with other people, iOS builds, bank API connections.

## Milestones (draft)

- **M0 Setup** — tooling, repo, CI, docs, workflow. *(this setup)*
- **M1 Foundation** — app shell, theme, navigation, DB layer, Money type.
- **M2 Core tracking** — wallets, categories, transactions CRUD, transaction list.
- **M3 Insights** — overview charts, filters, search.
- **M4 Budgets & recurring.**
- **M5 Sync** — backend decision, auth, sync engine.
- **M6 Import/export & polish.**
