# ADR-0022: Realised gains report for the Czech tax year (FIFO, ČNB rates, time test)

- **Status**: Accepted (owner decisions 1 to 8, 2026-12-21)
- **Date**: 2026-12-21
- **Trekker**: TREK-104 (EPIC-11)

## Context

The owner, a Czech tax resident, sells shares and ETFs on Trading 212 and wants, for every sale
of a calendar year, the buy lots it closes and the realised gain that may be taxable. TREK-103
(ADR-0020) imported the full history into a local SQLite store with itemised charges. TREK-105
researched the law (`docs/research/cz-securities-tax.md`); section 12 lists the choices the law
leaves open, the inputs, the report output and the edge cases. The owner accepted all eight
recommendations on 2026-12-21 (Trekker CMT-289, building on CMT-269 and the correction CMT-277).

The tool is a calculation aid, **not tax advice**. Open questions stay with the owner's tax
adviser (research section 12.5); the report shows both readings where the sources disagree.

Facts found on the owner's data while building it (structure only, no values): instrument
currencies USD, EUR and GBX (pence); account currency mostly CZK, some fills in USD or EUR
accounts; charges `CURRENCY_CONVERSION_FEE`, `STAMP_DUTY_RESERVE_TAX`,
`FRENCH_TRANSACTION_TAX`, all negative, in CZK; no commission; `netValue` unsigned on both
sides; a stock split arrives as a `STOCK_SPLIT` SELL of the old quantity and a `STOCK_SPLIT` BUY
of the new quantity at the same time; tickers end in `_US_EQ` (US) or `<letter>_EQ` (`l`
London, `d` Xetra, `p` Paris, `a` Amsterdam). The ČNB page on its rates says each working day's
rate (published at about 14:30) is valid "pro aktuální pracovní den a pro případnou následující
sobotu, neděli či státní svátek". The uniform rates computed with the § 38 odst. 7 formula from
the ČNB daily rates, rounded to 2 places, equal the published GFŘ values for 2024 and 2025 (EUR,
USD, GBP).

## Related decisions

- ADR-0020 (Trading 212 import CLI) — builds on it: reads `trades` and `trade_charges` through
  the store, adds commands to the same `invest` CLI, keeps exact decimal text and the privacy
  rules. Refines it in one point: the read-only client also issues `GET /api/v0/equity/positions`
  (scope `portfolio`) for the position check. Still GET only, live host only, no other endpoint;
  the source test that forbids write calls is unchanged.
- ADR-0011 (entry record store) — same storage home (`SPUNDEE_LEDGER_HOME` or
  `%APPDATA%\spundee`); the rate cache and reports live under it, never in the repository.
- ADR-0021 (backend and sync) — not affected: the report runs locally like the import; the
  engine has no CLI or Windows dependency, so the server can reuse it later.
- ADR-0002 (product scope) — consistent: a single-owner investments feature, no app UI yet.
- ADR-0006 (Claude chat as entry engine) — same pattern: Claude may call the CLI, which prints
  one JSON line; here it prints counts and file paths only.
- ADR-0001, ADR-0003, ADR-0004, ADR-0005, ADR-0007 to ADR-0010, ADR-0012 to ADR-0019 — process,
  Spendee, ledger and entry records; unrelated.

## Options considered

The legal options and their trade-offs are in the research, section 12.1; the owner's choices
are below. Implementation options:

### Where the report runs

1. **New `gains` and `positions-check` commands in the `invest` CLI (chosen).** Pros: one store,
   one build, the same JSON contract; Claude and the owner use the same tool. Cons: the package
   grows beyond import.
2. **A separate package.** Cons: a second CLI and build for one consumer. Rejected.

### Exchange rates

1. **ČNB `api.cnb.cz` `daily-year` JSON, cached per year as files (chosen).** One request per
   year; a finished year is final; the uniform rate is computed from the same data. Published GFŘ
   uniform rates are kept as constants with their pokyn and win over the computed value.
2. **The ČNB `rok.txt` text file.** Same data, but a header that changes during a year. Rejected.
3. **Fetching the GFŘ pokyn pages.** HTML of changing layout, published only after the year.
   Rejected; the values are copied with their source once published.

### Numbers

1. **An exact decimal type on `BigInt` (chosen).** Sums and products are exact; division (pro
   rata shares, averages) keeps 24 places, and the last share of an amount takes the remainder,
   so parts add up exactly. No new dependency.
2. **`package:decimal`.** Adds two dependencies for the same result. Rejected.
3. **Doubles.** Rejected: rounding noise in tax figures.

## Decision

**Owner decisions** (CMT-289; research section 12.1):

1. **Lot matching: FIFO**, kept as a setting of the engine; the weighted average cost result is
   shown next to it for comparison only.
2. **Scope: per ISIN within the Trading 212 account.** Other brokers are not mixed in.
3. **CZK conversion: both methods computed**, the daily ČNB rate and the uniform rate; the
   owner picks one per tax year (one method for all items of a year, § 38 odst. 7). Under the
   uniform method the purchase leg uses the uniform rate of the **purchase** year (NSS
   2 Afs 4/2019).
4. **Exchange rate day: the trade day**, the Europe/Prague date of the fill. Each leg uses its
   own trade day. The rate valid on a day is the ČNB rate published that working day, or for a
   Saturday, Sunday or public holiday the last one published before it.
5. **Fees**: commission, stamp duty (UK SDRT) and the French FTT on a buy are purchase cost of
   the lot; commission and FINRA/SEC fees on a sale are sale expenses; the currency conversion
   fee is shown separately and **excluded by default** (`--include-fx-fee` includes it on both
   legs). Buy fees are split across partial sales pro rata by quantity, sale fees across the
   lots a sale closes. Any other charge name is unclassified: shown, excluded and reported as a
   warning (no guessing).
6. **Time test**: acquisition day = **assumed settlement day** = trade day plus the market's
   settlement lag in business days (Monday to Friday): **US T+1 from trade day 2024-05-28, T+2
   before; EU and UK T+2**; an unrecognised ticker gets T+2 and a warning. All lags are options
   (`--us-lag`, `--uk-lag`, `--eu-lag`). Sale day = trade day. A lot is **exempt only if the sale
   day is after the third anniversary** of the acquisition day (29 February: the anniversary in
   a year without one is 28 February, OZ § 605). Lots whose sale day is within 3 business days
   (`--borderline-days`) of the first exempt day, either way, are **flagged borderline**.
7. **100 000 Kč value test**: both totals are shown, gross proceeds of all sales and of the
   sales (lots) not exempt by the time test, each with whether it stays within the limit
   ("nepřesáhne": exactly 100 000 is within).
8. **Tax year 2025**: the time-test-exempt proceeds are shown against the 40 000 000 Kč cap.
   Not shown for other years.

**Implementation**:

- `packages/spundee_invest`: `decimal.dart` (exact decimals), `tax_calendar.dart` (Prague day,
  business days, settlement lag by market, time test), `cnb_rates.dart` (daily and uniform rates,
  loader and cache), `gains.dart` (lot engine and year totals), `gains_report.dart` (text, CSV,
  JSON).
- **Lot engine** over the whole history, in fill time order. Buys open lots. A sale closes lots
  oldest first. A split (the `STOCK_SPLIT` SELL and BUY of one ISIN on one day) must remove
  exactly the open quantity; every open lot is scaled by new / old and keeps its cost, fees and
  acquisition day (§ 4 odst. 1 písm. u)), the last lot taking the remainder. The engine stops
  with an error, and never assumes zero cost, on a sale with no open lot left
  (`unmatched_sale`), a split that does not fit (`split_mismatch`), any other fill type
  (`unsupported_fill_type`), a fill without a price (`missing_price`) or a charge without a
  currency (`missing_charge_currency`; it is not guessed).
- **Splits the history lacks**: the Trading 212 API does not return every split (the
  owner's positions check found a 10:1 split with no `STOCK_SPLIT` fill and no raw item; the
  open quantity was off by exactly the missing factor). The owner lists such splits in a local
  file outside the repository, `<home>\invest\splits.csv`, as `ISIN,YYYY-MM-DD,NEW:OLD`. Lot
  matching and `positions-check` apply each one before the fills of its day, scaling the open
  lots like an imported split; the reports list them with the open quantity before and after.
  A split that the imported history already has (same ISIN within 7 days) or that the file
  lists twice stops with `split_duplicate`; a bad line stops with `splits_file_invalid`. No
  ISIN is hard-coded.
- **Missing split hint**: `positions-check` cannot see a missing split of a position sold in
  full. Both commands therefore count neighbouring trades of one ISIN whose split-adjusted
  prices differ by about a common split ratio of 4 or more (either way, within 10 %) with no
  split between, and the reports list them. Considered and rejected: ratios 2 and 3 (on the
  owner's data every such hint was an ordinary price move), and comparing dividend share
  counts with the open quantity (Trading 212's dividend quantity often differs from the
  holding without any split).
- **Which fills, which rates**: `gains --year Y` matches only the fills whose trade day is on or
  before 31 December of Y; later fills cannot change that year's FIFO results, and their rates
  (for example the new year's month-end rate in January) may not be published yet. Only sales
  and the lots they close are converted to CZK (the average cost pool converts its buys when a
  sale needs it), so an open buy never needs a rate. `positions-check` matches quantities
  without any conversion, so it runs on a trade day before the ČNB fixing.
- **Amounts**: cost = buy price × quantity and proceeds = sale price × quantity in the
  instrument currency, converted with the ČNB rate of that currency (GBX = GBP / 100); charges in
  their own currency (CZK as is). The broker's account-currency `netValue` and `realisedPnl`
  are shown per sale as a cross-check, not used.
- **Year totals** per method: gross proceeds (both value-test totals), time-test-exempt
  proceeds, taxable gains and losses netted per sale, net result floored at zero with the
  ignored loss shown (§ 10 odst. 4; exempt lots never offset taxable gains), the příloha č. 2
  type D reference values (income; expenses capped at the income) marked as not a filled form,
  sales whose exempt proceeds alone exceed 5 000 000 Kč (§ 38v reminder), the average cost
  comparison, and the uniform rates used with their source, the computed value and whether it
  is provisional (fewer than 12 month-end rates known, e.g. the current year).
- **CLI**: `invest gains --year YYYY [--include-fx-fee] [--us-lag N] [--uk-lag N] [--eu-lag N]
  [--borderline-days N]` writes `gains-<year>[-fxfee].txt|csv|json` to
  `<home>\invest\reports\` and prints only counts, warning codes and the file paths.
  `invest positions-check [--details]` compares the open lots per ISIN with the current
  positions and prints only counts (`match`, `nearMatch` within 0.000001, `mismatch`,
  `onlyInOpenLots`, `onlyInPositions`); `--details` writes the per-ISIN differences to
  `<home>\invest\reports\positions-check.csv`. `key check` also reports the `portfolio` scope.
- **Rate cache**: `<home>\invest\cnb\daily-<year>.json`. A year fetched after its end is never
  fetched again; the current year is fetched again after an hour; when the API is unreachable
  the cached copy is used. A working day after the newest published rate fails with
  `rate_missing` instead of using an older rate; this affects only a report whose year has a
  sale made that day before the fixing (about 14:30).
- **Privacy**: as ADR-0020. Reports and the cache are outside the repository. Tests use made-up
  data only. Sessions report only counts.

## Consequences

- The owner gets this year's report with one command and checks it with their adviser; the
  open questions (FIFO under KV 558B, the conversion fee, trade vs settlement day, the value
  test reading, corporate actions) can be switched or answered without changing the matching.
- The position check needs a key with the `portfolio` scope in addition to the history scopes;
  the owner creates it and runs `key set` again.
- Settlement days ignore exchange holidays; the borderline flag points at the sales where that
  matters. A holiday calendar per market is a possible follow-up.
- Corporate actions other than splits (spin-offs, mergers, return of capital) stop the report
  with `unsupported_fill_type` until they are handled (research section 7). A split or reverse
  split that changes the ISIN (common for reverse splits) stops with `split_mismatch`, because
  its SELL and BUY have different ISINs; the lots would need to move to the new ISIN.
- A split missing from the broker history is found only by the positions check (open
  positions) or by the price hint (ratios of 4 or more); a missing 2:1 or 3:1 split of a
  position sold in full can go unnoticed. The hint also fires on large price moves, so the
  owner checks each one against the company's corporate actions.
- The published uniform rate table must get the 2026 values when GFŘ publishes them (normally in
  January 2027); until then the computed value is used and flagged.
- Revisit when another broker is imported (matching scope), when the adviser answers section
  12.5, or when the investments domain (TREK-52) or the backend (TREK-13) takes over the data.
