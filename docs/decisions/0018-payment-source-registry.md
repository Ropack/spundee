# ADR-0018: Payment source registry, foreign currency and shared-expense apps in entry records

- **Status**: Accepted (owner, 2026-12-04)
- **Date**: 2026-12-04
- **Trekker**: TREK-86 (EPIC-12)

## Context

ADR-0011 defined the local entry record store with a `payment_sources` table (nickname, kind,
funding source, joint flag, Spendee wallet) and entries that link to a source. TREK-86 adds the
commands to manage the registry. While listing the real sources (TREK-82, 2026-12-04) the owner
added three things ADR-0011 does not cover:

1. **Card detail.** Most cards need not be told apart from the account they draw from; the
   account is enough. Only some must be told apart, for example a debit card and a credit card
   at the same bank. A credit card draws from no account of the owner's.
2. **Foreign currency.** Spendee always gets the amount in CZK, converted by the owner at the
   current rate, so Spendee never mixes currencies. The records should keep the original
   currency, the original amount and the exchange rate, so the CZK value can be recomputed.
   ADR-0011 stores only `currency` (`CZK`). Some sources hold foreign money (for example cash in
   euros).
3. **Shared-expense apps** (Checkbook, Settle Up). Case A: someone else paid for the owner; the
   owner's share is an expense, paid "from" the app (the owner now owes in the app). Case B: the
   owner paid for others; the bank account paid the whole amount, but only the owner's share is
   an expense; the rest is a receivable held in the app until the others pay it back. The bank
   balance plus the app balance should reconcile with the recorded expenses.

The entry skill also needs a **default payment source per Spendee wallet**, so it can propose a
source (TREK-88). ADR-0015 kept payment sources in the local preferences file until this registry
exists and said the preferences would keep at most a default source per wallet.

## Related decisions

- ADR-0011 (entry record store) — amends: keeps its model and adds the fields below; the rules
  for ids, sync columns, minor units and soft deletes apply unchanged. The `payment_sources`
  table gets two columns in this task; the entry fields are implemented with TREK-87.
- ADR-0015 (local entry preferences) — refines: the default source per wallet lives in the
  registry, not in the preferences file; the preferences keep only hints (words and shops that
  point to a source). The template and the skill change with TREK-88.
- ADR-0005 (Spendee via Firestore), ADR-0009 (batch journal) — consistent with; nothing extra is
  written to Spendee, and Spendee keeps getting the CZK amount the owner chose.
- ADR-0016 (labels), ADR-0017 (transfers) — consistent with; repayments in a shared-expense app
  are not modelled here (see Consequences).
- ADR-0012 (explicit account mode) — consistent with; sources map to wallets of the account in
  use, and the registry holds no account data in the repository.
- ADR-0001 to ADR-0004, ADR-0006 to ADR-0008, ADR-0010, ADR-0013, ADR-0014 — unrelated.

## Options considered

### Card detail

1. **Cards are optional sources (chosen).** A bank account is a source on its own; a card is
   added only when it must be told apart. A card may name the account it draws from
   (`fundingSourceId`) or none (a credit card). Pros: no busywork, matches how the owner thinks.
   Cons: reports per card exist only where a card was registered.
2. **Every card is a source.** Pros: uniform. Cons: the owner must pick among cards that do not
   matter; more questions during entry.

### Default source per wallet

1. **A flag on the source in the registry (chosen):** `walletDefault`, at most one active
   default per Spendee wallet. Pros: one place for sources; the CLI can validate it; it moves to
   the hosted store with the rest. Cons: a schema migration.
2. **In the local preferences file (ADR-0015).** Pros: no schema change. Cons: two places that
   must agree; a renamed or retired source leaves a stale hint.

### Foreign currency

1. **Keep `amount` and `currency` as written to Spendee and add `originalAmount`,
   `originalCurrency` and `exchangeRate` (chosen).** Pros: `amount` keeps mirroring Spendee, so
   reconciliation with Spendee and every existing query stay simple; the original is optional.
   Cons: three more nullable columns.
2. **Store the original as `amount` and the CZK value separately.** Pros: the original is the
   primary value. Cons: `amount` would stop mirroring Spendee and every consumer must convert.

### Shared-expense apps

1. **`paidAmount` plus `settlementSourceId` on the entry (chosen).** `amount` stays the owner's
   share (what Spendee gets); `paidAmount` is what the payment source really paid; the difference
   is a receivable held by the settlement source (the app). Case A needs no new fields: the app is
   the payment source. Pros: one record per Spendee transaction (as ADR-0011); balances per
   source and per app can be computed from the records. Cons: repayments are not covered yet.
2. **A second record for the receivable.** Pros: each record has one amount. Cons: a record no
   longer matches one Spendee transaction; undo and repair get harder.
3. **Record the full amount in Spendee and an income for the others' part.** Rejected: it
   distorts the owner's expenses in Spendee, which the owner explicitly does not want.

## Decision

### Payment sources

- A source is a bank account, a card, cash or other (shared-expense apps, meal voucher cards,
  prepaid memberships, buy-now-pay-later). No account numbers, card numbers or bank names; a
  nickname is enough. Nicknames are unique among active sources (case-insensitive in the CLI).
- **Cards are optional.** A bank account alone is a valid source for its card payments. A card is
  registered only when it must be told apart. Only a card may have `fundingSourceId`, and it must
  name a bank account or other source (never a card or cash); it may be empty (a credit card).
- New columns on `payment_sources` (schema version 2, implemented in TREK-86):

  | Field | Meaning |
  |---|---|
  | `currency` | Optional ISO 4217 code of the money the source holds when it is not the wallet's currency (for example a euro cash source). Empty: the wallet's currency. |
  | `walletDefault` | Boolean. The source the entry skill proposes for its `spendeeWalletId`. At most one active default per wallet; it needs a wallet. |

- Retiring a source keeps old records linked; a retired source cannot be set on a record
  (`record update` already refuses it) and loses its default flag. A source that an active card
  draws from cannot be retired until the card is retired or moved.

### Entry fields for foreign currency (implemented in TREK-87)

| Field | Meaning |
|---|---|
| `originalCurrency` | ISO 4217 code the owner really paid in, when different from `currency`. |
| `originalAmount` | Signed integer in minor units of `originalCurrency`, the same sign as `amount`. |
| `exchangeRate` | Decimal text, units of `currency` per one unit of `originalCurrency`, as the owner used it (for example `"25.12"`). Text, so no rounding happens in storage. |

All three are set together or all are empty. `amount` and `currency` stay exactly what was
written to Spendee (CZK). Minor units follow ISO 4217 (2 decimals for EUR and CZK).

### Entry fields for shared-expense apps (implemented in TREK-87)

| Field | Meaning |
|---|---|
| `paidAmount` | Signed integer in minor units of `currency`, what the payment source really paid, when more than the owner's share in `amount`. Same sign as `amount`, larger in absolute value. |
| `settlementSourceId` | The source (kind `other`, active at entry time) that holds the difference `paidAmount - amount` as a receivable. Required when `paidAmount` is set, else empty. |

- **Case A** (someone else paid for the owner): `amount` is the owner's share, the payment
  source is the app, no `paidAmount`.
- **Case B** (the owner paid for others): `amount` is the owner's share, the payment source is the
  bank account or card, `paidAmount` is the whole payment, `settlementSourceId` is the app.
- With a foreign currency, `originalAmount` describes `amount` (the share) and `paidAmount` is in
  `currency`, converted at the same `exchangeRate`.
- Reconciliation per app: receivables from case B minus expenses paid from the app in case A.
  Per bank source: the expenses paid from it, using `paidAmount` where it is set.

### CLI

`ledger source list | add | update | retire`, with the JSON contract and dry runs of the
`record` commands. `list` is read-only; the others are writes and keep the explicit yes in chat.

## Consequences

- The owner registers only the sources that matter; card questions come up only for the few
  cards that are told apart.
- The entry skill (TREK-88) can propose the wallet's default source and ask only when unclear.
  The preferences template drops its payment source section then.
- Foreign-currency and shared-expense entries can be recomputed and reconciled later (exports,
  TREK-89) without changing what Spendee holds.
- **Not covered yet**: repayments in a shared-expense app (a friend pays back into the bank, or
  the owner settles a debt). They are not expenses; they may later be recorded as settlement
  records or transfers. Until then the app balance from the records is gross of repayments.
  Revisit when the owner wants app balances to match exactly.
- Revisit also when a source needs more than one currency, or when the hosted store (TREK-92) or
  the Spundee core model (TREK-16) maps sources to wallets.
