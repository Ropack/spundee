# Investment data sources (research spike)

- **Trekker**: TREK-51 (epic EPIC-11, Investments)
- **Date**: 2026-11-30
- **Status**: Findings and recommendations. Input for the investments domain decision (TREK-52)
  and the import work (TREK-53). Nothing here is a decision record; TREK-52 makes the decisions.

## Question

The investments part (EPIC-11) replaces the owner's Google Sheets portfolio tracker. It needs:

1. The transaction history (buys, sells, dividends, fees, taxes, deposits, withdrawals) from
   Trading 212, Degiro and Portu.
2. Current and historical prices of the instruments held.
3. A benchmark history for the mirrored-cash-flow comparison (TREK-55), ideally total return.
4. FX rates to convert everything to CZK.

For each platform: API or export? For market data: which source, with which limits and licence?

## Summary of recommendations

| Need | Recommendation | Fallback |
|---|---|---|
| Trading 212 | **Official Public API** (read-only history scopes), run server-side | CSV report (also available through the API) |
| Degiro | **Export files** (Transactions CSV + Account statement CSV), imported manually | Unofficial `degiro-connector` client, not recommended |
| Portu | **Export file** (CSV from "Peníze → Peněženka a transakce") | Manual entry of monthly deposits |
| Prices (stocks, ETFs) | **EODHD "EOD Historical Data – All World"** (USD 19.99/month), or its free tier after a one-off paid backfill | Prices from the platforms (T212 positions, exports) plus manual entry |
| Benchmark | **Accumulating UCITS ETF** tracking the index (e.g. iShares Core S&P 500, `SXR8` Xetra / `CSPX` LSE) priced from the same source; optionally the `SP500TR` index level | Yahoo `^SP500TR` for one-off analysis only (terms forbid automated use) |
| FX | **Czech National Bank (ČNB) daily fixing** via `api.cnb.cz` | ECB reference rates (via Frankfurter) |

Key constraints the design must respect:

- Trading 212 API terms allow **personal use for the client's own account only**; an app for
  other end-users needs Trading 212's written consent. Spundee's investments part must stay a
  single-owner feature (or each user uses their own key for their own account, which should be
  checked with Trading 212 before shipping to anyone else).
- Calls with API keys or broker credentials belong on the server (TREK-13), not in the web build.
- No good free, licence-clean source of daily prices for European ETFs was found. Either the owner
  accepts a small monthly fee, or the app uses platform-provided and manually entered prices.
  **Owner decision needed** (recorded as a question on TREK-52).

---

## 1. Trading 212

### Public API (official, beta)

Source: [Trading 212 Public API docs](https://docs.trading212.com/api.md),
[API limitations](https://docs.trading212.com/api/section/general-information/api-limitations).

- **Status**: version `v0`, marked **beta**. The old Redoc documentation is deprecated.
- **Base URLs**: live `https://live.trading212.com/api/v0`, demo `https://demo.trading212.com/api/v0`.
- **Auth**: HTTP Basic with API key as username and API secret as password. Keys are created in
  the Trading 212 app settings. Keys carry **scopes** (errors name scopes such as
  `history:orders`, `history:transactions`) and can be **restricted to IP addresses**.
  The docs do not explain how to pick scopes; whether a key can be strictly read-only must be
  checked when creating it.
- **Account types**: only **Invest** and **Stocks ISA**. CFD accounts are not supported.
  Values come back in the account's primary currency; multi-currency accounts are not supported
  ([limitations](https://docs.trading212.com/api/section/general-information/api-limitations)).

Endpoints relevant to portfolio tracking (rate limits per account, not per key):

| Endpoint | Content | Limit |
|---|---|---|
| `GET /equity/account/summary` | cash, invested value, total | 1 req / 5 s |
| `GET /equity/positions` | all open positions (response fields not checked) | 1 req / 1 s |
| `GET /equity/metadata/instruments` | ticker, ISIN, currency, type | 1 req / 50 s |
| `GET /equity/history/orders` | filled orders | 20 req / 1 min |
| `GET /equity/history/dividends` | paid dividends | 20 req / 1 min |
| `GET /equity/history/transactions` | deposits, withdrawals, fees, transfers, interest | 20 req / 1 min |
| `POST /equity/history/exports` + `GET` | asynchronous CSV report for a time range | 1 req / 30 s, 1 req / 1 min |

(A third-party search summary quoted 6 req / 1 min for the history endpoints; the current
official page says 20 req / 1 min. Read the `x-ratelimit-*` response headers at runtime instead of
hard-coding either.)

Data available ([orders](https://docs.trading212.com/api/historical-events/orders_1.md),
[dividends](https://docs.trading212.com/api/historical-events/dividends.md),
[transactions](https://docs.trading212.com/api/historical-events/transactions.md),
[CSV export](https://docs.trading212.com/api/historical-events/requestreport.md)):

- **Orders**: instrument (ticker, **ISIN**, name, currency), side, quantity, fill time and price,
  and a `walletImpact` with account currency, **FX rate**, net value, realised P/L and itemised
  taxes/fees (`COMMISSION_TURNOVER`, `CURRENCY_CONVERSION_FEE`, `STAMP_DUTY`, `FINRA_FEE`,
  `FRENCH_TRANSACTION_TAX`, …). Fill `type` also covers stock splits.
- **Dividends**: amount in account currency, gross amount per share in instrument currency,
  quantity, paid date, type (ordinary, return of capital, interest, …). No separate
  withholding-tax field is documented.
- **Transactions**: `DEPOSIT`, `WITHDRAW`, `FEE`, `TRANSFER`, `INTEREST_ON_FREE_CASH`,
  `LENDING_INTEREST`, with amount, currency, time and a reference.
- **Pagination**: cursor-based, `limit` max 50, follow `nextPagePath` until null. Each item has
  a stable id/reference, which makes idempotent re-import easy.
- **CSV report**: request with `timeFrom`, `timeTo` and flags for orders, dividends,
  transactions, interest; poll until `Finished`, then download from `downloadLink`. The column
  layout is not documented.

A full history of a few thousand events needs well under 100 requests, i.e. minutes at most.

### Terms

Source: [Trading 212 API Terms (PDF)](https://www.trading212.com/legal-documentation/API-Terms_EN.pdf).

- Licence is limited, revocable and non-transferable, "for testing purposes", for the client's
  **personal use** and not for managing third-party assets (sections 6.1, 6.2).
- Section 6.3: the API is for "personal use of individual clients in respect of their own
  accounts"; building an application **intended for other end-users** requires prior written
  consent. Access can be revoked without notice.
- No algorithmic trading, no commercial services, no reselling or redistributing data, no use
  for benchmarking the API (sections 4.2, 6, 7). Market data from Trading 212 must not be
  redistributed (section 7).
- Provided "as is", beta, may change; Trading 212 may suspend or terminate access at any time
  (sections 1.3, 5, 9).

### Recommendation: API

Use the official API with read-only history scopes and an IP restriction to the backend's
address. Pull orders, dividends and transactions incrementally (store the last cursor/time per
account). Keep the CSV report path as a fallback and for a one-off full backfill check.

Caveats:

- Beta API: wrap it behind an adapter and keep a CSV import path that maps to the same domain
  events.
- The same owner also uses Trading 212 for card spending (EPIC-8, TREK-39). The Public API covers
  only the investing account, not card transactions; do not assume it solves TREK-39.
- Calling it from the Flutter web build would expose the key and likely hit CORS restrictions;
  run it on the server (TREK-13).

## 2. Degiro

### Official options

Degiro has **no public API**. Its help centre ([degiro.cz helpdesk](https://www.degiro.cz/helpdesk/))
does not document the export formats. The web platform offers two exports (described by users,
see below):

- **Transactions** export (CSV, XLS, PDF): date/time, product, ISIN, exchange and venue, quantity,
  price and currency, local value, value in EUR, **exchange rate**, AutoFX cost, transaction
  costs, total in EUR, order id. It contains **no dividends, dividend tax or transaction taxes**.
- **Account statement** export (CSV, XLS, PDF): value date, description, change and balance with
  currency. This is where dividends, **dividend withholding tax**, fees, deposits and withdrawals,
  FX bookings (AutoFX), flatex cash sweep and interest appear.

Both formats are described by users of Portfolio Performance, an open-source tracker that imports
them ([forum thread](https://forum.portfolio-performance.info/t/degiro-import-transactions/38539)).
Pitfalls reported there:

- Descriptions in the account statement are **localised** (Dutch, Spanish, French, …) and the
  PDF language may not follow the user's setting. A parser must match per language or the owner
  must keep the platform in one language (Czech or English).
- Buys and sells must be joined across the two files (trade in Transactions, FX and fees partly in
  the statement).

### Unofficial API clients

[`degiro-connector`](https://github.com/Chavithra/degiro-connector) (Python, BSD-3-Clause, about
800 commits, release 1.0.0 with a breaking module rename) is the maintained option. It logs in
with the **username and password** (and TOTP secret for 2FA) and offers transactions history,
order history, account overview (cash movements), account cash report export (CSV/XLS/PDF),
portfolio and price charts. Older libraries (`degiroapi`, `python-degiro`) are deprecated.

Problems:

- It reverse-engineers Degiro's internal web API, which can change without notice.
- It needs the **full account password and TOTP secret** stored on a server. That gives the
  server full trading access to the account; a leak is far worse than a leaked read-only key.
- Degiro does not sanction it; automated login may breach the customer agreement (not verified)
  and can trigger account security checks.
- It is a Python library; Spundee is Dart/Flutter, so it means either a Python sidecar or a port.

### Recommendation: export

Import the **Transactions CSV and Account statement CSV** files. Degiro activity is likely
infrequent; a manual export every month or quarter is acceptable. The importer must be
idempotent (order id for trades; date + description + amount hash for statement lines).
Reconsider the unofficial client only if manual export becomes a real burden, and then only with
explicit owner consent to the credential risk.

The owner should provide sample exports (in the language they will keep) before the importer is
built.

## 3. Portu

Portu (WOOD & Company group) is a robo-advisor; client money is invested in ETFs in model
portfolios. No public API or developer documentation was found
([finex.cz review](https://finex.cz/recenze/portu/)).

### Export

- Transactions can be exported as **CSV** from *Peníze → Peněženka a transakce*: choose the period
  and transaction types, the export button is at the bottom of the page
  ([taxomat.cz guide](https://taxomat.cz/danovy_export_portu),
  [trackly.cz](https://www.trackly.cz/blog/portu-dane)). Choose the whole period since the first
  deposit and keep all portfolios (including DIP) selected.
- Columns reported by a user: date, name, type, symbol, **ISIN**, quantity, description, price,
  value, currency; semicolon-separated. **FX transactions are missing** from the export
  ([Portfolio Performance forum](https://forum.portfolio-performance.info/t/portu-csv-import/39191)).
- Tax documents are available as PDF and CSV under *Výpisy a potvrzení*
  ([investnews.cz](https://www.investnews.cz/portu-dane-vypis-rebalancovani/)).

All three sources are third-party; the menu names may differ in the current app.

### Recommendation: export

Import the transactions CSV. Portu trades many small ETF lots during rebalancing, so manual entry
is not realistic. Because FX rows are missing, either take each trade's value in the CSV
currency and convert with ČNB rates, or treat Portu at the level of deposits/withdrawals plus the
current portfolio value (simpler; enough for the benchmark comparison, which only needs external
cash flows and the account value). TREK-52 should decide which level of detail Portu gets.

## 4. Market data

### Needs

- Daily close prices for the instruments held (US stocks and ETFs, UCITS ETFs on Xetra, LSE and
  Euronext, in USD, EUR, GBP), for current value and history charts.
- A benchmark series covering the whole history of the owner's cash flows (several years), with
  dividends reinvested.
- About 10–50 instruments; one owner; no redistribution.

### Candidates

| Source | Free tier | Paid | Coverage / notes | Licence |
|---|---|---|---|---|
| [EODHD](https://eodhd.com/pricing) | 20 calls/day, 20/min, **1 year** of EOD history, dividends and splits | EOD All World USD 19.99/month (100,000 calls/day, 30+ years) | 150,000+ tickers worldwide (exchanges not listed on the pricing page) | [Personal use](https://eodhd.com/help/personal-use) allowed for own capital; no sharing or display to others |
| [Twelve Data](https://twelvedata.com/pricing) | 800 calls/day, 8/min, **3 markets** (US focus) | Grow USD 29/month, 27 markets | Xetra/LSE not in free tier | Personal or internal use; free tier non-commercial |
| [Alpha Vantage](https://www.alphavantage.co/support/) | **25 calls/day** | from USD 49.99/month | International coverage limited | Personal use |
| Yahoo Finance chart API | unofficial, no key | – | Everything, including `^SP500TR` (S&P 500 TR, history from 1988) and Xetra `.DE` symbols | [Terms](https://legal.yahoo.com/us/en/yahoo/terms/otos/index.html) forbid automated collection without permission; data "not intended for trading or investing purposes" ([help](https://help.yahoo.com/kb/SLN2310.html)) |
| Stooq | CSV download | – | Did not return data to automated requests during this research | Unclear |
| [S&P DJI](https://www.spglobal.com/spdji/en/indices/equity/sp-500/) | monthly TR data on the index page | – | Site blocked automated access; index data is licensed | Not for redistribution |
| Platforms themselves | T212 `positions` (current price), Degiro/Portu exports (trade prices) | – | No history for the benchmark | Platform terms (T212: no redistribution) |

Google Sheets' `GOOGLEFINANCE`, which the owner's tracker probably uses, has no API usable from an
app.

### Benchmark: index vs accumulating ETF

The comparison asks "what if every deposit had bought the benchmark instead". Two series fit:

1. **Total-return index level** (S&P 500 TR, `SPXTR`/`SP500TR`, in USD). Theoretical: no fees,
   no withholding tax. Licence-clean daily history is hard to get for free.
2. **Accumulating UCITS ETF price** (for example iShares Core S&P 500 UCITS ETF (Acc),
   ISIN IE00B5BMR087, `CSPX` on LSE in USD, `SXR8` on Xetra in EUR;
   [product page](https://www.ishares.com/uk/individual/en/products/253743/ishares-sp-500-b-ucits-etf-acc-fund)).
   Dividends are reinvested inside the fund, so the price is a total-return series **net of
   costs and withholding tax**: exactly what a Czech investor could have bought instead. It is
   an ordinary ticker, so it comes from the same price source as the holdings.

Recommendation: use **accumulating ETFs as benchmarks** (S&P 500, MSCI World, …) and let the
owner choose the listing and currency. This also gives a realistic FX path (EUR listing for an
investor funding in CZK via EUR). Use the index level only for the period before the ETF existed
(CSPX since 2010), if needed at all. TREK-52 decides the method; TREK-55 compares against the
owner's sheet.

### Recommendation: prices

- **Primary**: EODHD. The free tier's 1-year history limit makes the initial backfill
  impossible; buy **one month of "EOD All World" (USD 19.99)** for the backfill of all
  instruments and benchmarks, then either keep it or fall back to the free tier (20 calls/day is
  enough for a daily close of up to ~20 instruments if called once per instrument per day).
  Store prices locally/on the server; never re-download history.
- Cache everything; the app never calls the provider from the client.
- Keep a manual price entry and import of prices from platform exports, so the app still works
  without a paid source.
- Yahoo is acceptable only for a one-off manual check during development (e.g. to verify
  calculations against the sheet), not as a running data source, because its terms forbid
  automated collection.

**Owner decision**: accept about USD 20 (one month, or ongoing) for EODHD, or go without a market
data provider (manual/platform prices; benchmark history entered from a downloaded file).

## 5. FX rates

| Source | Notes | Licence |
|---|---|---|
| **ČNB** `api.cnb.cz` | Daily fixing, published working days after 14:30; JSON `GET /cnbapi/exrates/daily?date=YYYY-MM-DD&lang=EN` (verified: EUR 24.435, USD 22.312, GBP 29.261 CZK on 2026-11-27); TXT `denni_kurz.txt?date=DD.MM.YYYY` and full year `rok.txt?rok=YYYY` from 1991 ([CNB FAQ](https://cnb.cz/en/faq/Format-of-the-foreign-exchange-market-rates)) | Public data; general terms at [cnb.cz](https://www.cnb.cz/en/footer/general-terms-and-conditions/) (not read in detail) |
| ECB reference rates | EUR base, 29 currencies, ~16:00 CET, CSV/XML history since 1999 ([ECB](https://www.ecb.europa.eu/stats/policy_and_exchange_rates/euro_reference_exchange_rates/html/index.en.html)) | Reuse with the ECB cited as source ([disclaimer](https://www.ecb.europa.eu/services/disclaimer/html/index.en.html)) |
| [Frankfurter](https://frankfurter.dev) | Free JSON wrapper over ECB and other central banks, no key | MIT software; data under each provider's terms ([licence](https://frankfurter.dev/license/)) |

**Recommendation: ČNB.** It is the official CZK rate, the one Czech tax rules and the rest of
Spundee (TREK-49, foreign-currency payments) use, and it covers EUR, USD and GBP directly. Load the
yearly files once for the backfill, then the daily endpoint. Rates for weekends and holidays use
the last published fixing. Use ECB/Frankfurter only as a fallback.

Where a platform reports its own FX rate (Trading 212 `fxRate`, Degiro exchange rate), store it on
the transaction for the cost basis, and use ČNB only to convert values to CZK for reporting.
TREK-52 must state this rule.

## 6. Architecture notes for TREK-13 and TREK-52

- A **server-side job** (TREK-13) fetches Trading 212 history, daily prices and ČNB rates once a
  day and stores them. Secrets (T212 key, EODHD key) stay on the server.
- Export imports (Degiro, Portu, and the T212 CSV fallback) are file uploads parsed on the device
  or server; parsers produce the same domain events as the API adapter.
- Every imported event keeps its **source and external id** (ADR-0002 already requires this for
  transactions) so re-imports are idempotent and holdings can be reconciled against the
  platform's current positions (TREK-53 acceptance criterion).
- Instruments are identified by **ISIN**, with a mapping to the price-source ticker per listing
  (e.g. `SXR8.XETRA` vs `CSPX.LSE` for the same ISIN).

## 7. Open points and limits of this research

- Trading 212: how to create a read-only key (scope selection UI) and the exact CSV report columns
  were not verified; check with the owner's account.
- Degiro and Portu: export formats come from third-party descriptions; sample files from the
  owner are needed before building parsers.
- EODHD: coverage of the owner's exact tickers on the free tier was not tested; test with a free
  key before paying.
- ČNB terms of use were not read in full.
- Stooq and S&P DJI could not be read by automated tools during this research.
