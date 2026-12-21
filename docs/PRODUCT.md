# Product

Status: **scope set by the owner brainstorm of 2026-11-13** ([ADR-0002](decisions/0002-product-scope.md)).
Feature details marked *TBD* are refined in their Trekker tasks. Items here feed the Trekker backlog.

## Vision

A fast, private, pleasant personal spending tracker. Everything Spendee does well
(quick entry, wallets, categories, clear overviews), with far less typing: transactions arrive
from banks, voice or a receipt photo, and the owner only confirms or splits them. Offline-first,
with data the user fully owns, and kept in sync with the owner's long-lived Spendee account.

## Target users

- The owner: tracks personal finances in CZK across cash and several bank accounts/cards,
  on an Android phone, with occasional use from a desktop browser.
- The owner's partner: iPhone user, co-owner of a joint bank account tracked as a shared wallet.

## Feature areas

Each area is a Trekker epic.

### Core tracking (EPIC-3)

- **Wallets** like in Spendee, but one wallet per real place money lives: cash and *each* bank
  account. The wallet balance is a control sum against the real account.
- **Categories** with icons/colors; sub-categories.
- **Transactions**: expense and income, fast manual entry.
- **Transfers** between own wallets: a special type, never counted as spending or income.
- **Review status**: automatically created or placeholder transactions are *unreviewed* with an
  automatic category. The owner confirms them as they are, re-categorizes, or splits them.
- **Split**: one payment divided into parts with different categories
  (1000 CZK at a supermarket = 400 Home + 600 Food and drink).

### Insights (EPIC-4)

- Spending by category as charts, filtered by month or a longer period.
- Comparison with other months.
- Details *TBD* (TREK-23).

### Accounts, backend and sync (EPIC-5)

- Data lives primarily on the device; entry works with no or weak connectivity.
- Background sync with a server; one user account per person.

### Shared wallets (EPIC-6)

- A wallet with several member users who all add and edit transactions and see its analytics.
- Statistics of who contributed how much (members' transfers into the shared wallet) and how
  the money is spent by category.
- Import of the history the owner keeps in an Excel file today.

### Spendee integration (EPIC-7)

- Two-way: import the full history from Spendee; push new Spundee transactions to Spendee so
  nothing is entered twice.
- Prototype on a clean Spendee test account; connect the real account last.
- Spendee has no public API. The integration replicates the internal API its web app uses,
  learned by capturing browser traffic on the test account (TREK-33).

### Bank integration (EPIC-8)

- Transactions from bank accounts and cards create unreviewed transactions automatically.
- Accounts: Trading 212 (debit card, main spending), Partners Banka. Later: Air Bank,
  Komerční banka, possibly Revolut (TREK-48).
- Feasibility is unknown (TREK-39). Fallbacks: periodic statement import; otherwise manual,
  voice and receipt entry.
- Automatic category suggestion from merchant and history.

### AI-assisted entry (EPIC-9)

- **Voice**: dictate "paid X at shop Y, wallet W, category C" and get a pre-filled transaction.
  Main use: cash payments and anything the bank feed misses.
- **Receipt scan**: a photo yields categories and a proposed split; optional, never a
  precondition for creating a transaction.
- First version runs in a Claude chat, not in the app: Claude uses a skill and a small ledger
  tool to write into Spendee (later Spundee), with a duplicate check and confirm before write
  ([ADR-0006](decisions/0006-claude-chat-as-entry-engine.md)). No LLM cost per entry.
- In-app AI entry is a later option; whether it is needed, and with which provider, is TREK-43.

### Platforms (EPIC-10)

- Native Android. Windows stays a dev target.
- Desktop browsers: a separate web frontend (React, served by the backend) for browsing and
  analysing the backend's data, read-only first
  ([ADR-0023](decisions/0023-web-frontend-stack.md), TREK-106). The Flutter web build stays a
  compile target and is not polished for now (TREK-47).
- iOS is wanted for the partner but optional: it needs a Mac or a hosted macOS build (TREK-46).
  If that proves impractical, it is skipped for now.

### Investments (EPIC-11, future)

- A separate part of the app tracking investment portfolios on Trading 212, Degiro and Portu;
  replaces the Google Sheets tracker the owner uses today.
- Transaction history, returns, one summary across all accounts, dashboard by category and period.
- **Benchmark comparison** (the key feature): the owner's exact cash flows are replayed into an
  index such as the S&P 500, and the result is compared with the real portfolio.
- Data from platform APIs where available, otherwise exports; prices from a market data source.

## Later / not committed

Budgets (rollover, forecast), recurring transactions, labels/tags, search, CSV/JSON export,
home-screen widget. Kept from the first draft; no epics yet.

## Out of scope (for now)

- Multi-currency wallets and reports. Everything is reported in CZK; a foreign-currency
  payment is stored converted to CZK at that day's rate (TREK-49, later).
- Localization of the UI (English only). Voice input is expected in Czech.
- Ads, monetization, public release.

## Open questions

Tracked in the named tasks; listed here so the owner sees them in one place.

1. Does Spendee's internal API support what we need (history read, writes, splits), and how stable is its auth? (TREK-33)
2. Which bank data source is feasible for Trading 212 card and Partners Banka? (TREK-39)
3. Backend choice, and what runs on the server vs the device (Spendee sync, bank ingest, LLM calls)? (TREK-13)
4. How do splits, transfers and extra wallets map to Spendee, which has fewer wallets? (TREK-35)
5. Do unreviewed transactions count in analytics? (TREK-21)
6. How does a shared wallet appear in personal analytics, and is it pushed to Spendee? (TREK-28)
7. Is in-app AI entry still needed next to the Claude chat entry (ADR-0006), and if so with
   which LLM provider and speech-to-text for Czech? (TREK-43)
8. Can the household MacBook build for iOS, or is a hosted macOS build needed? (TREK-46)
9. Which investment platforms have usable APIs, and which market data source? (TREK-51)

## Milestones (draft order)

- **M0 Setup** — tooling, repo, CI, docs, workflow.
- **M1 Foundation** — app shell, theme, navigation, DB layer, Money type.
- **M2 Core tracking** — data model, wallets, categories, transactions, transfers, review, split.
- **M3 Insights** — category charts, period filters, comparison.
- Research spikes (Spendee API, bank sources, backend, LLM) run in parallel with M1/M2 because
  they decide the shape of everything after.
- Then, in an order set after the spikes: accounts and sync, Spendee integration, AI entry,
  shared wallets and Excel import, bank integration, iOS and web polish.
