# Bank integration research

- **Task**: TREK-39 (spike), epic EPIC-8 Bank integration
- **Date**: 2026-11-30
- **Scope**: how transactions from the owner's accounts can reach Spundee automatically.
  First targets: Trading 212 (debit card and cash) and Partners Banka. Later targets
  (TREK-48): Air Bank, Komerční banka, Revolut.
- **Status**: research only. Nothing here is an accepted decision yet. Items marked
  **unverified** need a check with the owner's real accounts (see follow-up tasks at the end).

## Summary

| Account | Best automatic source | Fallback | Confidence |
|---|---|---|---|
| Trading 212 card | Android notification listener on the Trading 212 app (if it notifies card payments) | Trading 212 API `history/transactions` (amount, currency and time only: card payments appear as plain `WITHDRAW` rows without merchant, checked 2026-12-18, see section 1); otherwise manual/voice/receipt | Low until verified |
| Trading 212 cash / interest | Trading 212 Public API (`history/transactions`, CSV export) | CSV export from the app | High |
| Partners Banka | PSD2 account information via Enable Banking in restricted (own-accounts) mode, if Enable Banking covers Partners and accepts a Czech-resident user | Android notification listener on the Partners app; then transaction-history download | Medium, two blockers unverified |
| Air Bank, KB, Revolut (later) | Same PSD2 aggregator path (KB is confirmed on Enable Banking) | Notification listener per app | Medium |

There is **no single source that covers all accounts**. The recommended design is a
source-agnostic ingest pipeline (TREK-40) fed by several small source adapters:

1. **Android notification listener** — near real time, on device, no server, works for any
   banking app that shows a payment notification. Covers the Trading 212 card, which has no
   other usable feed. Android only.
2. **PSD2 aggregator (Enable Banking, restricted mode)** — authoritative booked transactions
   for banks with PSD2 APIs (Partners Banka, KB, Air Bank, Revolut). Needs a small trusted
   component that holds the aggregator private key, so it favours the server from TREK-13.
3. **Trading 212 Public API** — cash movements and interest for the investment account.
4. **Statement import (TREK-42)** — manual safety net and history backfill.

Notification events are provisional ("pending"); when an authoritative source later returns the
booked transaction, the pipeline matches and merges them instead of creating a duplicate.

## Options in detail

### 1. Trading 212 Public API

What it is: the official REST API of Trading 212, in beta.

- **Coverage**: "enabled and usable only for Invest and Stocks ISA account types"; multi-currency
  accounts not supported
  ([API overview](https://docs.trading212.com/api.md)).
  `GET /api/v0/equity/history/transactions` returns only `amount`, `currency`, `dateTime`,
  `reference` and `type`, with
  `type` one of `WITHDRAW`, `DEPOSIT`, `FEE`, `TRANSFER`, `INTEREST_ON_FREE_CASH`,
  `LENDING_INTEREST`
  ([transactions endpoint](https://docs.trading212.com/api/historical-events/transactions.md)).
  There is **no card transaction type and no merchant field**. A community user reports
  that they could not get debit card spending from the API
  ([community thread](https://community.trading212.com/t/trading-212-api-update/87988?page=8)).
  The cardholder agreement says every card payment is "a Payment Instruction to Trading 212 for a
  Trading 212 Card Withdrawal"
  ([Paynetics cardholder agreement](https://www.trading212.com/legal-documentation/cy/invest/Paynetics-Cardholder-Agreement_EN.pdf)),
  so card payments *might* appear as `WITHDRAW` rows without merchant. Checked on the owner's
  account in TREK-103: they do (see *Card payments in the Trading 212 API* below).
- **CSV export**: `POST /api/v0/equity/history/exports` generates a CSV with dividends, interest,
  orders and transactions
  ([request report](https://docs.trading212.com/api/historical-events/requestreport.md)).
  No card option. In the app, card statements are PDF documents under Menu → Documents
  ([help centre](https://helpcentre.trading212.com/hc/en-us/articles/11700508002845-What-documents-can-I-get-from-Trading-212)).
- **Latency**: polling; 20 requests/min on history endpoints. No webhooks.
- **Effort**: low (simple REST, Basic auth with API key + secret). Pagination is reported
  as buggy after two pages (same community thread).
- **Cost**: free.
- **Security**: the key is created by the owner in the app with scopes (for example
  `history:transactions`). Use a read-only key. The key can also place orders if trading scopes
  are granted, so never grant them.
- **Server needed**: no. The app can call the API directly (on web, CORS is unknown — **unverified**).
- **Verdict**: good for cash deposits, withdrawals and interest (useful for transfers and the
  investments epic EPIC-11). Not a usable card feed: no merchant, and card rows are not confirmed.

#### Card payments in the Trading 212 API (TREK-103)

Checked with the read-only import CLI (`packages/spundee_invest`, ADR-0020).

- **Docs (2026-12-11)**: `GET /api/v0/equity/history/transactions` still lists only the types
  `WITHDRAW`, `DEPOSIT`, `FEE`, `TRANSFER`, `INTEREST_ON_FREE_CASH` and `LENDING_INTEREST`, with
  the fields `amount`, `currency`, `dateTime`, `reference` and `type`. Card payments are not
  documented there.
- **Checked on a real account (2026-12-18, confirmed against the app 2026-12-21)**: the
  endpoint returns no card type and **no merchant, category or card field**; every item has
  exactly the fields `amount`, `currency`, `dateTime`, `reference` and `type`. Card payments
  appear as plain `WITHDRAW` rows with the same amount as in the app. `dateTime` is the
  **booking time, not the payment time**: up to about a day after the payment date the app
  shows. Matching card payments to other entries (notifications, receipts) must therefore use
  the amount plus a window of about two days, not the exact date.
- **Consequence for a later Spendee import (TREK-60)**: the API gives the amount, currency,
  time and a stable `reference` for each card payment, enough to deduplicate and to match
  notification or receipt entries, but **no merchant**. Card payments cannot be told apart from
  real bank withdrawals by type; that needs a rule (for example a list of the owner's bank
  withdrawal amounts or references) or the CSV export, which has merchant columns. Nothing of
  this is built yet.
- **Activity statement CSV**: public descriptions of the export show card rows
  (`Card debit`, `Card credit`, `Spending cashback`) with `Merchant name` and
  `Merchant category` columns. The CLI imports them as cash transactions of type `CARD_DEBIT`,
  `CARD_CREDIT` and `SPENDING_CASHBACK` (merchant only in the raw row). To be confirmed on the
  owner's real export.

### 2. PSD2 account information (direct bank API)

Under PSD2, banks must open account information (AIS) APIs, but only to **licensed third-party
providers** registered with the ČNB or another EU regulator. For example, Komerční banka
requires "PSD2 registration in the EBA register" and notification in the ČNB JERRS register for
production ([KB PSD2 services](https://www.kb.cz/en/kbapi/psd2-services/registration-for-kbsk-api-services)).
A private person cannot get such a licence, so direct bank access is **not feasible**. Some
Czech banks follow the Czech Open Banking Standard (ČOBS) ([ČNB Open Banking Hub](https://developers.cnb.cz/)).

- **Partners Banka**: has an "Open Banking API" PSD2 documentation site at
  [psd2.partnersbanka.cz](https://psd2.partnersbanka.cz/) (landing page only, no public detail).
  No internet banking and no personal API token: the bank says it has no internet banking and
  will not have it ([FAQ](https://www.partnersbanka.cz/caste-dotazy)).
- **Trading 212**: is an investment firm; its account is an investment account, not a PSD2
  payment account, and no PSD2 interface was found. Assume **not reachable via PSD2**.

### 3. PSD2 aggregators usable by a private person

An aggregator holds the licence and gives developers an API. Most require a business contract.

| Aggregator | Personal use | CZ coverage | Notes |
|---|---|---|---|
| GoCardless Bank Account Data (ex Nordigen) | **Closed to new sign-ups since July 2025** ([Actual Budget docs](https://actualbudget.org/docs/advanced/bank-sync/gocardless/)) | Had Air Bank and others | Was the standard free option (24 months history, 90 days access, 4 calls/day per account: [GoCardless overview](https://docs.gocardless.com/bank-account-data/overview)). Not available. |
| Enable Banking | **Restricted mode**: a production app can be activated by linking your own accounts, "for internal testing" and "individual non-commercial use"; data only for linked accounts ([linked accounts](https://enablebanking.com/docs/api/linked-accounts/), [control panel](https://enablebanking.com/docs/api/control-panel/)) | KB supported; Česká spořitelna and Fio not supported; Partners, Air Bank, Revolut not listed on the Czech page ([CZ market](https://enablebanking.com/docs/markets/cz/)) | **Blocker**: the Czech page says Enable Banking "does not provide its services to payment service users residing in the Czech Republic". Whether that blocks restricted mode for a Czech owner is **unverified**. Changelog: default consent validity 180 days (Oct 2025) ([home](https://enablebanking.com/)). Pricing for full production is volume-based with a monthly minimum ([FAQ](https://enablebanking.com/docs/faq/)); restricted mode has no stated price. Actual Budget lists it as its European provider ([Actual bank sync](https://actualbudget.org/docs/advanced/bank-sync/)). |
| Salt Edge, Tink, TrueLayer, Finbricks | Business contracts only | Various CZ banks ([Open Banking Tracker CZ aggregators](https://openbankingtracker.com/country/czech-republic/aggregators)) | Not usable by a private person. |
| Consumer apps (Wallet by BudgetBakers, Spendee) | Yes, as end-user apps | Partly | They connect banks for their own apps but offer no API to pull the data into Spundee ([BudgetBakers bank sync](https://budgetbakers.com/bank-sync/)). Not a source. |

Enable Banking details for the restricted path:

- **Coverage**: Partners Banka, Air Bank, Revolut: **unverified** (check the ASPSP list in the
  Control Panel). KB: yes. Trading 212: no (not a PSD2 bank).
- **Latency**: polling; banks may limit unattended AIS calls to about 4 per day per account
  (PSD2 norm). Booked transactions typically appear after a day; pending ones depend on the bank.
- **Effort**: medium. Register an application, upload a public key, sign JWTs with the private
  key, run the redirect consent flow, re-consent every 90–180 days (the owner re-authorises
  in the bank app).
- **Cost**: no price stated for restricted mode.
- **Security**: the application private key gives read access to all linked accounts. Keep it
  off the phone where possible (server or desktop). Data is read-only (AIS).
- **Server needed**: recommended (holds the key, polls on schedule, keeps working when the
  phone is off). A pure on-device variant is possible for a single user but stores the key on
  the device.

### 4. Android notification listener

The app registers an Android `NotificationListenerService` and reads payment notifications that
banking apps post (amount, currency, merchant, card), then creates provisional unreviewed
transactions.

- **Coverage**: any app that shows a notification per payment. Trading 212 card push
  notifications and Partners Banka payment notifications are **unverified** (the Partners FAQ
  says notifications can be switched on or off in the app, without channel choice:
  [FAQ](https://www.partnersbanka.cz/caste-dotazy)). Android only; no web or Windows.
- **Latency**: seconds (real time). Misses payments while the phone is off or if the user swipes
  the notification before the service runs (the service still sees it when it is posted).
- **Effort**: medium. A Flutter plugin exists (for example
  [notification_listener_service](https://pub.dev/packages/notification_listener_service),
  [flutter_notification_listener_plus](https://pub.dev/packages/flutter_notification_listener_plus))
  or a small Kotlin service. Main work: one parser per banking app and language, and
  maintenance when a bank changes its notification text. Needs sample notifications from the
  owner's phone.
- **Cost**: free.
- **Security / privacy**: notification access lets the app read *all* notifications. Filter by
  package name immediately and never store other apps' notifications. Since Android 13,
  sideloaded apps get "restricted settings" and the user must allow them on the app info page
  ([Android 13 restricted settings](https://bayton.org/android/android-13-restricted-permissions/),
  [Android 15 change](https://androidauthority.com/android-15-restricted-settings-sideloading-3481098)).
  A Play Store release would likely need a sensitive-permission declaration and review
  (the exact Play policy for notification access was not found in this research);
  for a personal sideloaded build this is a one-time manual toggle.
- **Server needed**: no.
- **Data quality**: notification amounts can be authorisation amounts (pending), foreign-currency
  payments may show the original currency, and refunds or reversals may not notify. Treat these
  rows as provisional and match them to booked data when available.

### 5. Statement import (TREK-42)

- **Trading 212**: CSV export (API or app) for investment-account money movements; card
  statements only as PDF (see option 1). PDF parsing is fragile; only worth it as backfill.
- **Partners Banka**: no internet banking. The privacy policy mentions statements or a one-time
  download of transaction history from the account
  ([personal data policy](https://www.partnersbanka.cz/zpracovani-osobnich-udaju-klientu-partners-banka));
  the format (PDF/CSV) is **unverified**.
- **Latency**: as often as the owner exports (weekly or monthly). **Effort**: low per format.
  **Cost**: free. **Security**: files stay with the owner. **Server**: no.

### 6. Forwarded bank e-mails

The app or server parses notification e-mails forwarded to a mailbox. Partners Banka does not
support e-mail notifications today (FAQ: channel choice such as e-mail "not supported yet").
Trading 212 card e-mails were not found. Requires a server mailbox and IMAP credentials.
**Not recommended** for the current accounts.

## Comparison

| Option | Coverage (T212 card / T212 cash / Partners) | Latency | Effort | Cost | Security risk | Server |
|---|---|---|---|---|---|---|
| T212 Public API | no / yes / — | minutes (poll) | low | free | low (read-only key) | no |
| Direct PSD2 | — / — / no (licence) | — | — | — | — | — |
| Enable Banking restricted | no / no / unverified | hours–1 day | medium | none stated | medium (private key) | recommended |
| GoCardless BAD | closed to new users | — | — | — | — | — |
| Notification listener | unverified / no / unverified | seconds | medium | free | medium (reads notifications) | no |
| Statement import | PDF only / CSV / format unverified | manual | low | free | low | no |
| E-mail parsing | no / no / no | minutes | medium | free | medium (mailbox creds) | yes |

## Recommendation per account

### Trading 212 card (main spending)

1. **Primary: Android notification listener** on the Trading 212 app, if the app posts one
   notification per card payment with amount and merchant. This is the only way to get the
   merchant automatically.
2. **Cross-check: Trading 212 API `history/transactions`**, if card payments appear there as
   `WITHDRAW` rows. They would confirm the booked amount and catch payments the listener missed,
   but without merchant they need review.
3. **Otherwise: manual, voice and receipt entry** (EPIC-9), which the owner uses anyway.

### Trading 212 cash and interest

**Trading 212 Public API** (`history/transactions`, read-only key): deposits and withdrawals map
to transfers between own wallets (TREK-20), interest to income. Low effort, no server.

### Partners Banka

1. **Primary: Enable Banking restricted mode**, if a quick spike confirms that (a) Partners Banka
   is in Enable Banking's ASPSP list and (b) a Czech-resident owner can link own accounts. Gives
   authoritative booked transactions and generalises to KB, Air Bank and Revolut (TREK-48).
2. **If blocked: Android notification listener** on the Partners app, plus periodic
   transaction-history import (TREK-42) to fill gaps.

### Later accounts (TREK-48)

KB is covered by Enable Banking; Air Bank and Revolut need the same ASPSP-list check. The
notification listener works for any of them as a fallback. GoCardless is no longer an option.

## Consequences for other work

- **TREK-40 (ingest)** should be source-agnostic: each source adapter emits raw records with
  a source id and external id; the pipeline handles dedupe, provisional vs booked status and
  matching with manual entries.
- **TREK-13 (backend)**: the PSD2 path wants a small trusted server job (holds the aggregator key,
  polls a few times a day). The notification listener and Trading 212 API need no server.
- **TREK-16 (data model)**: transactions need `source`, `external_id` and a provisional/booked
  flag in addition to review status.

## Open questions for the owner

1. Does the Trading 212 app send a push notification for every card payment, and what does it
   contain? (Screenshot or the notification text.)
2. Does the Partners Banka app send a push notification for card payments and incoming
   transfers? What is the exact text?
3. In Trading 212, create a read-only API key with `history:transactions` scope: do card
   payments appear as `WITHDRAW` rows? **Answered (TREK-103, 2026-12-18, confirmed against the
   app 2026-12-21): yes, as plain `WITHDRAW` rows without merchant, timed at booking (0 to 1 day
   after the payment).**
4. Partners Banka: what format is the transaction-history download (PDF, CSV, other)?
5. Is a sideloaded APK acceptable for the owner's phone (notification access is then a manual
   "allow restricted settings" step), or must the app go through the Play Store?

## Follow-up tasks (EPIC-8)

| Task | What | Depends on |
|---|---|---|
| TREK-57 | Verify the unverified points with the owner's real accounts (notification texts, T212 API card rows, Partners export format) | — |
| TREK-58 | Spike: Enable Banking restricted mode for Partners Banka (ASPSP list, Czech residency, terms) | — |
| TREK-40 | Source-agnostic ingest pipeline (adjusted: provisional vs booked, dedupe) | data model |
| TREK-59 | Android notification listener source | TREK-57, TREK-40 |
| TREK-60 | Trading 212 API source for cash movements and interest | TREK-40 |
| TREK-61 | PSD2 source via Enable Banking for Partners Banka | TREK-58, TREK-40, TREK-13 |
| TREK-42 | Statement import as safety net and backfill (adjusted: formats) | TREK-40 |
| TREK-48 | Later banks (comment added with coverage notes) | — |
