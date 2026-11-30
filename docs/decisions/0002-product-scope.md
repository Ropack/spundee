# ADR-0002: Product scope after the owner brainstorm

- **Status**: Accepted
- **Date**: 2026-11-13
- **Trekker**: TREK-8

## Context

The first draft of `docs/PRODUCT.md` described a single-user, Spendee-like tracker and put
shared wallets, iOS builds and bank API connections out of scope. On 2026-11-13 the owner
described what the product must actually do.

## Related decisions

- ADR-0001 — consistent with; this is a product scope decision recorded as required there.

## Options considered

1. **Keep the narrow single-user scope** — simplest, but does not solve the owner's real
   problems (double entry into Spendee, a separate Excel file for the joint account, manual typing).
2. **Adopt the owner's scope** — larger and with several feasibility unknowns, handled by
   research spikes before commitment.

## Decision

Adopt the owner's scope. In scope now:

- Two-way sync with Spendee (history import, push of new transactions), prototyped on a test account.
- Automatic transactions from banks where feasible (Trading 212 card, Partners Banka), with fallbacks.
- Review flow: unreviewed transactions, confirm or split across categories.
- One wallet per real account, transfers between own wallets excluded from spending.
- AI-assisted entry: voice dictation and receipt scanning, using an LLM.
- Analytics over categories and periods.
- Multiple user accounts and shared wallets with contribution statistics; Excel history import.
- Android native and polished web; local-first with server sync. iOS is wanted but optional,
  dropped for now if building it proves impractical.
- Future: an investments part (portfolios on Trading 212, Degiro, Portu; returns; benchmark
  comparison with mirrored cash flows).

Budgets, recurring transactions, tags, search and export move to "later / not committed".
Reporting stays in a single currency (CZK); foreign-currency payments are converted at the
day's rate. Multi-currency wallets and UI localization stay out of scope.

## Consequences

- The backend decision (TREK-13) must now cover multi-user data, shared editing and possibly
  server-side jobs; it is no longer only a sync question.
- The core data model (TREK-16) must carry review status, splits, transaction source and
  external ids from the start.
- Spendee and bank integration depend on third parties without guaranteed APIs. Spikes
  TREK-33 and TREK-39 run early; either area may end as "fallback only".
- iOS requires macOS build infrastructure and an Apple Developer account (TREK-46).
- Epics EPIC-3 to EPIC-11 hold the backlog. Revisit this record when a spike closes an area.
