---
name: spendee-entry
description: Record, check, delete or undo Spendee transactions from the owner's dictation or a receipt photo, using the ledger CLI. Use for any request like "zapiš", "přidej útratu", "tady je účtenka", "co mi chybí za minulý týden", "smaž to", "vrať to zpátky".
---

# spendee-entry

Turn dictation or a receipt photo into Spendee transactions, safely. Every write goes through
the steps below, in this order. Never skip the duplicate check, the preview or the explicit yes.

## The ledger CLI

Run it from this folder (`entry/`) as `..\tool\ledger.cmd <command> ...` (PowerShell) or
`../tool/ledger.cmd <command> ...` (Bash). Contract: `../packages/spundee_ledger/README.md`.
The essentials:

- stdout is exactly one JSON line: `{"ok": true, ...}` or
  `{"ok": false, "error": {"code", "message", "details"}}`. Ignore stderr (build messages; the
  first call of the day can take about 20 s while it rebuilds).
- Non-ASCII text comes escaped (`ě`); decode it before showing it to the owner.
- Dates `YYYY-MM-DD`, times `HH:mm`, Europe/Prague.
- Commands you use: `whoami`, `wallets`, `categories`, `list --from D --to D [--wallet W]`,
  `list --batch B`, `batches [--limit N]`, `create --file F [--dry-run]`,
  `delete --wallet W --id T [--dry-run]`, `undo-batch --batch B [--dry-run]`.
- Never run `login` or `logout`. On `not_logged_in` or `login_expired`: stop and ask the owner
  to run `tool\ledger.cmd login` in a terminal on the PC, then continue.

## 0. Start of the session

Run `whoami`, `wallets` and `categories` once and keep the results for the session.

- **Account rule (ADR-0006):** only the Spendee test account may be used. The owner's real
  account is unlocked only by all of: Google sign-in support (TREK-65), terms review (TREK-67),
  a Spendee backup export and the owner's explicit go-ahead, recorded in the repository docs.
  Until then the CLI can only sign in with email and password, which the real account does not
  use. If `whoami` shows an account you have reason to think is the real one, stop and ask.
- Use only wallets with `writable: true`.
- Category **names are not unique**: `Gifts`, `Other` and `Reconciliation` exist both as
  `expense` and `income`. Always pick the category by name **and** type, and put its **id** in
  the input file.
- Read `mapping.md` in this folder for the owner's usual wallets and word-to-category hints. It
  contains hints only; the live `wallets` and `categories` output wins.

## 1. Extract

For every transaction collect:

| Field | Source | Rule |
|---|---|---|
| amount | dictation / receipt total | Positive number, at most 2 decimals, in the wallet currency (CZK). |
| type | wording, category | Expense unless clearly income ("dostal jsem", "výplata", "vrátili mi"). |
| date | "dnes", "včera", "v pondělí", receipt date | Resolve to a concrete `YYYY-MM-DD` using today's date in Europe/Prague. |
| time | receipt, dictation | Optional; leave it out if not known (the CLI uses 12:00). |
| payee | shop or person | Goes at the start of `note`. Spendee has no payee field. |
| note | rest of the dictation | `Payee – detail` in the owner's language, for example `Albert – nákup`. |
| wallet | dictation, payment method, `mapping.md` | Cash payment means the cash wallet. |
| category | meaning of the purchase, `mapping.md` | Must exist in the live list with the right type. |

**Ask, never guess**, when any of these is unclear: the amount (also a misread digit on a
photo), the date, the wallet (more than one writable wallet and no hint), the category (more
than one plausible), income vs expense. Ask all open questions for a batch in one message.
Fields you inferred with confidence are shown in the preview, so the owner can correct them.

### Receipt photos

- Read the merchant, date, time, total and payment method. Use the **total paid** (after
  discounts), not a subtotal.
- By default one receipt is **one transaction** with the category that fits most of it.
- **Split by category only when the owner asks.** Then group the items by category, apply
  each discount to its own item, and sum per group. The group sums must add up exactly to the
  total; if rounding leaves a difference, add it to the largest group and say so in the
  preview. Each part gets the same date, time and payee, and a note like
  `Albert – drogerie (část účtenky)`.
- If the photo is unreadable or cut off where it matters, ask for a better photo or the value.

### Not supported (tell the owner, do not work around it)

Foreign-currency amounts (ask for the CZK amount instead), transfers between wallets, labels,
recurring transactions, changing an existing transaction (offer delete plus a new one).

## 2. Duplicate check (before every create)

1. Take the earliest and latest date of the new items and run
   `list --from <earliest - 2 days> --to <latest + 2 days> --wallet <wallet id>`
   (one call per wallet involved).
2. For each new item look for existing transactions in the same wallet within **±2 days**:
   - **Already there**: same amount (same sign, exact to the haléř) **and** the payee matches the
     note (case and diacritics ignored, the payee word appears in the note), or there is no
     payee on either side and the date is the same.
   - **Unsure**: same amount within the window but the payee is missing or different; or the
     payee matches but the amount differs; or more than one existing transaction could match.
   - **Missing**: nothing in the window has the same amount or the matching payee.
   One existing transaction can match only one new item.
3. Report the three groups to the owner with date, amount, category and note of both sides.
   **Already there** items are not written. **Unsure** items are written only if the owner
   says so for each of them. **Missing** items go to the preview.

When the owner only wants a check ("co z toho chybí?"), stop after the report and offer to add
the missing ones.

## 3. Preview and explicit yes

1. Write the input file `.tmp\entry-<YYYYMMDD-HHMMSS>.json` in this folder (UTF-8), with wallet
   and category **ids**, positive amounts, and the payee in the note:

   ```json
   {"wallet": "<wallet id>", "transactions": [
     {"category": "<category id>", "amount": "189.90", "date": "2026-11-30", "time": "18:30", "note": "Albert – nákup"}
   ]}
   ```

   Allowed fields per transaction: `category`, `amount`, `date`, `time`, `note`, `wallet`.
   Anything else is an `unknown_field` error. Always use a file, never stdin (Windows consoles
   mangle non-ASCII text on stdin).
2. Run `create --file .tmp\entry-....json --dry-run`. It validates everything and writes
   nothing. On an error, fix the file (or ask the owner) and run the dry run again.
3. Show the preview built from the **dry-run output** (not from your own notes), one line per
   transaction: date (and time), signed amount with currency, category, wallet, note. Add the
   total and the count. Example:

   ```
   1. 30. 11. 18:30   −189,90 Kč   Groceries   Peněženka   Albert – nákup
   Celkem: −189,90 Kč, 1 transakce. Zapsat? (ano/ne)
   ```
4. Wait for an explicit yes ("ano", "jo, zapiš", "yes") to **this** preview. Anything else,
   including silence, a question or a correction, is not a yes. After a correction, update the
   file, dry-run again and show a new preview.

## 4. Write and report

1. Run `create --file <the same file>` without `--dry-run`. Do not change the file between the
   yes and this call. Let the CLI generate the batch id.
2. Report: number of transactions written, the **batch id** from the output, and that the
   batch can be undone ("vrať to" / undo). If the call fails, report the error code and
   message; a failed create writes nothing (the commit is atomic).
3. Do not retry a create that returned an unclear result (for example a network error after
   sending). Run `list --batch <batch>` or a `list` for the dates first, so nothing is written
   twice.

## 5. Undo and delete

- **Undo a batch**: find it with `batches` (newest first) or from this session. Run
  `undo-batch --batch B --dry-run`, show what will be deleted, wait for an explicit yes, then
  run `undo-batch --batch B`. Report `deleted` and `alreadyGone`. Repeating an undo is safe.
- **Delete one transaction**: find it with `list` (date range around it), show it, run
  `delete --wallet W --id T --dry-run`, wait for an explicit yes, then run it without
  `--dry-run`.
- Undo works only for batches in the local journal on this PC (ADR-0009). Transactions
  entered elsewhere are deleted one by one.

## Errors

| Code | What to do |
|---|---|
| `not_logged_in`, `login_expired`, `login_needs_terminal` | Stop; ask the owner to run `tool\ledger.cmd login` in a terminal. |
| `unknown_category`, `ambiguous_category`, `unknown_wallet`, `ambiguous_wallet` | Use ids from the live lists; ask if still unclear. |
| `invalid_amount`, `invalid_date`, `invalid_time`, `missing_field`, `unknown_field` | Fix the input file; `error.details` lists every bad item by index. |
| `wallet_read_only` | Bank wallets cannot be written; ask for another wallet. |
| `batch_too_large` | Split into batches of at most 400. |
| `wrong_account`, `unknown_batch`, `not_found` | Report; do not try other ways. |
| `build_failed`, `query_failed`, `write_failed`, `unexpected_response`, others | Report code and message to the owner and stop. |
