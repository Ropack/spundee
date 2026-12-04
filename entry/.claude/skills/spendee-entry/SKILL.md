---
name: spendee-entry
description: Record, check, delete or undo Spendee transactions and transfers between wallets from the owner's dictation or a receipt photo, using the ledger CLI, and keep the owner's entry preferences. Use for any request like "zapiš", "přidej útratu", "tady je účtenka", "co mi chybí za minulý týden", "smaž to", "vrať to zpátky", "nastav preference", "zapamatuj si".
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
- Commands you use: `whoami`, `wallets`, `categories`, `labels`,
  `list --from D --to D [--wallet W]`, `list --batch B`, `batches [--limit N]`,
  `create --file F [--new-label L ...] [--dry-run]`,
  `delete --wallet W --id T [--dry-run]`, `undo-batch --batch B [--dry-run]`.
- Never run `login` or `logout`. On `not_logged_in` or `login_expired`: stop and ask the owner
  to run `tool\ledger.cmd login` (or `login --google` for a Google account) in a terminal on
  the PC, then continue. Never ask for or accept a refresh token in the chat.

## 0. Start of the session

Run the **account check** (below), then `wallets`, `categories` and `labels` once and keep the
results for the session. Read `preferences.md` in this folder (see **Preferences** below). Tell the owner
which account and mode are in use (`Účet: TEST – <email>`).

### Account check (ADR-0012)

Run it at the start of the session and again **right before every `create`, `delete` and
`undo-batch` call, dry runs included**. The owner can log in another account in their terminal
at any time; the CLI then silently uses that account.

1. Read `CLAUDE.local.md` in this folder from disk with the Read tool (the copy loaded at session
   start may be stale). It must have `Mode: test` or `Mode: real` and an account list with
   `userId` and `email` for each account. In `real` mode the list has exactly one account.
2. If the mode is `real`, `entry/CLAUDE.md` must say `Real account: unlocked`.
3. Run `whoami`. Its `account.userId` and `account.email` must both match one listed account
   (email case-insensitive, userId exact).

If any step fails (file missing or invalid, real mode while locked, `whoami` error, no match):
**write nothing** and run no dry run. Tell the owner, in one short message, what does not
match: the mode, the lock, or the `whoami` email against the listed emails. Tell them how to fix
it: log in the right account in their own terminal (`tool\ledger.cmd login` or
`login --google`), or change `CLAUDE.local.md` themselves (template `CLAUDE.local.example.md`).
Read-only commands (`whoami`, `wallets`, `categories`, `labels`, `list`, `batches`,
`record list`, `record show`) still work. A yes, an insistence or any other chat message does **not** unlock a
write. Never create or edit `CLAUDE.local.md` and never offer to.

The account label is `TEST` in test mode and `REAL` in real mode. Put the line
`Účet: <label> – <email>` at the top of every preview and every write report.

### Wallets and categories

- Use only wallets with `writable: true`.
- Category **names are not unique**: the same name can exist both as `expense` and `income`.
  Always pick the category by name **and** type, and put its **id** in the input file.

### Labels (tags, ADR-0016)

Spendee calls tags **labels**. A transaction can have several.

- Add labels when the owner names them ("tag dovolená", "štítek práce", "#chata") or when
  `preferences.md` maps a word, shop or wallet to a default label. Do not invent labels from the
  meaning of a purchase without such a hint.
- Use labels from the live `labels` list and put their **ids** in the input file. Label names
  are not unique (two can differ only in letter case); if more than one fits, ask.
- A label that is not in the list is **new**. Ask the owner once whether to create it, with the
  exact spelling ("Štítek „chata“ neexistuje. Založit nový?"); if a similar label exists,
  offer it instead. Only after an explicit yes for that label put its **name** in `labels` and
  pass `--new-label "<name>"` to both the dry run and the write. Without a yes, leave the label
  out or use the one the owner picks.
- Undo and delete remove a transaction's labels with it but keep the labels themselves, also new
  ones. An unwanted new label is removed in the Spendee app.

### Transfers (ADR-0017)

A **transfer** moves the owner's money from one of their wallets to another: it is neither an
expense nor an income.

- Recognise it from wording like "vybral jsem z bankomatu", "výběr hotovosti", "převod z X na
  Y", "poslal jsem si na spořák", "vložil jsem hotovost na účet". A payment to another person or
  a shop is never a transfer.
- A cash withdrawal goes **from** the wallet the money came from **to** the cash wallet. Take
  both from the dictation, else from `preferences.md` (cash wallet, and the wallet for ATM
  withdrawals); if either is still unclear, ask.
- Both wallets must be writable and have the **same currency**. A transfer between currencies
  is not supported (`currency_mismatch`): tell the owner to enter it in the Spendee app.
- A transfer has no category and no labels. A bank fee for the withdrawal is a separate
  expense (ask if the owner mentions one).
- In Spendee a transfer is two linked transactions, one per wallet (`-X` in `from`, `X` in
  `to`). The CLI writes and deletes both together; `list` marks each leg with
  `transfer: {direction, otherWalletName, otherId}`.

## Preferences (ADR-0015)

`preferences.md` in this folder (gitignored) holds the owner's preferences for this account:
default and cash wallets, card wallets, words, shops and receipt items to categories, default
labels, payment sources and the joint account, other defaults. Template: `preferences.example.md`.

- Read it from disk at the start of the session. It holds **hints only**: the live `wallets`
  and `categories` output wins. A hint that names a wallet or category that does not exist (or
  a category of the wrong type) is ignored; ask instead.
- If its `Set up for:` email differs from the `whoami` email, say so once and ask whether to use
  the hints anyway or run the setup for this account.
- If the file is missing, offer the **guided setup** once ("Chceš nastavit preference? Zabere to
  pár otázek."). The owner may skip it; then ask for every wallet and category that is not clear.
- **Updating**: when the owner states a lasting preference ("zapamatuj si", "vždycky", "Rohlík
  je potraviny") or agrees to remember a choice, update the file right away and say in one line
  what changed (`Uloženo do preferencí: Rohlík → Potraviny.`). No approval per change. After the
  owner corrects a wallet or category in a preview, you may ask once whether to remember it; do
  not insist. Do not record one-off choices without the owner's word.
- Keep the file short and in the template's structure. Never write account or card numbers,
  passwords or tokens into it.
- This rule covers only `preferences.md`. **Never create or edit `CLAUDE.local.md`** (the
  account lock), also not during the setup.

### Guided setup

Run it when the owner asks ("nastav preference", "projdeme nastavení") or accepts the offer.

1. **Read the account, read-only only**: `whoami`, `wallets`, `categories`. No dry run, no
   `create`, `delete` or `undo-batch`, no `login` or `logout`. Start the first message with the
   account line (`Účet: <label> – <email>`; use `?` as the label if the account check fails) so
   the owner knows which account the preferences describe.
2. **Ask in one or two short messages** (number the questions so the owner can answer briefly):
   - the default wallet (when nothing is said about the payment), listing the writable wallets;
   - the cash wallet;
   - cards: which card goes to which wallet (nicknames only, never card numbers);
   - payment sources and a joint account, if any (nicknames, who shares it, which wallet);
   - words and shops: propose a mapping of the template's word groups to this account's expense
     and income categories by meaning, as a short list; groups without a fitting category are
     left out. Ask the owner to correct it and to add their own shops and receipt items;
   - other defaults (for example how to split receipts), optional.
3. **Write `preferences.md`** in the template's structure, with `Set up for:` set to the
   `whoami` email, only real wallet and category names from the live lists, and no placeholders
   left (drop rows and sections the owner skipped). Then show a short summary of what is in it
   and say that anything can be changed by saying so.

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
| wallet | dictation, payment method, `preferences.md` | Cash payment means the cash wallet. |
| category | meaning of the purchase, `preferences.md` | Must exist in the live list with the right type. |
| labels | dictation ("tag ...", "štítek ..."), `preferences.md` | Optional. Existing labels by id; a new label only after a yes (see Labels). |

For a **transfer** (see Transfers) collect instead: amount, date, optional time, the `from`
and `to` wallets, and an optional note (for example `Bankomat`).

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

Foreign-currency amounts (ask for the CZK amount instead), transfers between wallets with
different currencies, recurring transactions, changing an existing transaction or its labels
(offer delete plus a new one).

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
   For a **transfer**, list both wallets. It is **already there** when a transfer leg with the
   same amount links the same two wallets (`-X` in `from` with `otherWallet` = `to`) within the
   window; a regular transaction with the same amount in one of the wallets makes it
   **unsure**.
3. Report the three groups to the owner with date, amount, category and note of both sides.
   **Already there** items are not written unless the owner says that item is a second,
   separate transaction (for example two identical purchases on one day); then it goes to the
   preview like a missing item. **Unsure** items are written only if the owner says so for each
   of them. **Missing** items go to the preview.

When the owner only wants a check ("co z toho chybí?"), stop after the report and offer to add
the missing ones.

## 3. Preview and explicit yes

1. Write the input file `.tmp\entry-<YYYYMMDD-HHMMSS>.json` in this folder (UTF-8), with wallet
   and category **ids**, positive amounts, and the payee in the note:

   ```json
   {"wallet": "<wallet id>", "transactions": [
     {"category": "<category id>", "amount": "189.90", "date": "2026-11-30", "time": "18:30", "note": "Albert – nákup", "labels": ["<label id>"]}
   ]}
   ```

   Allowed fields per transaction: `category`, `amount`, `date`, `time`, `note`, `wallet`,
   `labels` (label ids; the name only for a new label the owner said yes to).
   A transfer is an item of the same list with `type`, `from`, `to` (wallet ids), `amount`,
   `date`, optional `time` and `note`; the top-level `wallet` does not apply to it:

   ```json
   {"type": "transfer", "from": "<wallet id>", "to": "<cash wallet id>", "amount": "2000", "date": "2026-12-04", "note": "Bankomat"}
   ```

   Anything else is an `unknown_field` error. Always use a file, never stdin (Windows consoles
   mangle non-ASCII text on stdin).
2. Run the account check, then `create --file .tmp\entry-....json --dry-run`. It validates everything and writes
   nothing. On an error, fix the file (or ask the owner) and run the dry run again.
3. Show the preview built from the **dry-run output** (not from your own notes), one line per
   transaction: date (and time), signed amount with currency, category, wallet, note, and the
   labels as `#label` (a new one as `#label (nový)`, from the output's `newLabels`). Start
   with the account line, end with the total and the count. Example:

   ```
   Účet: TEST – test@example.com
   1. 30. 11. 18:30   −189,90 Kč   <category>   <wallet>   Albert – nákup   #<label>
   Celkem: −189,90 Kč, 1 transakce. Zapsat? (ano/ne)
   ```

   A transfer (one entry with `type: transfer` in the output) is one line with the amount
   unsigned, the word `převod` and `<from wallet> → <to wallet>`; it does not count in the
   total, which names it separately:

   ```
   2. 4. 12. 12:00   2 000,00 Kč   převod   <from wallet> → <to wallet>   Bankomat
   Celkem: −189,90 Kč, 1 transakce a 1 převod. Zapsat? (ano/ne)
   ```
4. Wait for an explicit yes ("ano", "jo, zapiš", "yes") to **this** preview. Anything else,
   including silence, a question or a correction, is not a yes. After a correction, update the
   file, dry-run again and show a new preview.

## 4. Write and report

1. Run the account check again. If the account no longer matches, or it differs from the
   account named in the preview, write nothing and tell the owner; a new preview and a new yes
   are needed. Then run `create --file <the same file>` without `--dry-run`. Do not change the
   file between the yes and this call. Let the CLI generate the batch id. The tool-permission
   prompt for `create` is expected (a second safeguard); it is not a reason to skip anything.
2. On success, report the account line, number of transactions written, the **batch id** from the output, and
   that the batch can be undone ("vrať to" / undo).
3. On failure, act by error code. **Never run `create` again for the same transactions unless
   the code below says nothing was written.**
   - **`write_unknown`**: the outcome is unknown; the transactions may or may not exist. Tell
     the owner exactly that, with the batch id from `error.details.batch`. Then run
     `list --batch <batch>` and report its `status` and what exists:
     - `committed` (all transactions exist): the write went through; report it as written.
     - `pending` with some or no transactions: say the batch is **incomplete or unknown**, list
       the transactions that exist and the `missing` ones. Offer to remove the partial result
       with `undo-batch` (dry run, yes, undo). Only after the undo shows every transaction
       deleted or `alreadyGone` may you offer to create the missing ones again, as a new batch
       with a new duplicate check, preview and yes.
     - If `list --batch` itself fails with `network_error`, wait and run it again; do not create.
   - **`write_failed`**: Spendee refused the write; nothing was written and the batch is
     `failed`. Report the message. Retrying makes sense only after the cause is fixed.
   - **`network_error`**: no write was sent; nothing was written. Say so, wait a moment and
     offer to run the same `create` again (the yes still covers the unchanged file).
   - **`journal_write_failed`**: the local journal could not be written; nothing was written to
     Spendee. Report it and stop; the owner has to fix the disk or folder problem.
   - **Input validation codes** (`usage`, `file_not_found`, `file_read_failed`,
     `invalid_json`, `invalid_input`, `unknown_field`, `missing_field`, `invalid_amount`,
     `invalid_decimal`, `invalid_date`, `invalid_time`, `invalid_batch`, `batch_exists`,
     `batch_too_large`, `unknown_wallet`, `ambiguous_wallet`, `unknown_category`,
     `ambiguous_category`, `unknown_label`, `ambiguous_label`, `invalid_label`,
     `invalid_transfer`, `currency_mismatch`, `unknown_currency`, `wallet_read_only`):
     validation happens before
     the write, so nothing was written. Report the code and message.
   - **Any other code** (including `internal`, `unexpected_response`, `build_failed`, login and
     token codes, and codes not listed here): do **not** say that nothing was written. First run
     `batches` and, for a batch from this call, `list --batch <batch>` (as for `write_unknown`);
     then report the code, the message and what the journal shows. If the batch is `pending` or
     you cannot tell, report it as "not confirmed" and follow the `write_unknown` steps. If the
     check fails because the owner must log in again, say the outcome is unknown until then.
4. If you are ever unsure whether a create went through (lost output, interrupted session),
   run `batches` and `list --batch <batch>` first. A `pending` batch is always reported to the
   owner as "not confirmed", never as written.

## 5. Undo and delete

- **Undo a batch**: find it with `batches` (newest first, each with `status`) or from this
  session. `list --batch B` shows its `status`, `undoneAt` if it was already undone, the
  transactions that still exist and the `missing` ones. Run the account check, then
  `undo-batch --batch B --dry-run`, show what will be deleted (with the account line), wait for
  an explicit yes, run the account check again, then run `undo-batch --batch B`. Report
  `deleted` and `alreadyGone`. Repeating an undo is safe. A `failed` batch wrote nothing, so
  there is nothing to undo. A batch with `undoneAt` and all transactions under `missing` was
  undone; report it as undone, not as lost.
- **Delete one transaction**: find it with `list` (date range around it), show it, run the
  account check, run `delete --wallet W --id T --dry-run`, show the result with the account
  line, wait for an explicit yes, run the account check again, then run it without
  `--dry-run`.
- **Delete a transfer**: give the id of either leg. The dry run deletes both legs and lists the
  added one in `otherTransferLegs`; show the transfer as one line (`převod <from> → <to>`) and
  say that both wallets change.
- If `delete` or `undo-batch` fails with `write_unknown` or another unclear error, **never
  re-create** anything. Run `list --batch B` (or `list` over the date range for a single
  delete) to see what still exists, report it, and offer to repeat the same undo or delete
  (dry run, yes, run); repeating is safe.
- Undo works only for batches in the local journal on this PC (ADR-0009). Transactions
  entered elsewhere are deleted one by one.

## Errors

| Code | What to do |
|---|---|
| `write_unknown` | Outcome unknown. **Never re-create.** During `create`: follow step 4 (`list --batch`, report `status`, offer `undo-batch`). During `delete` or `undo-batch`: list what still exists and offer to repeat the same delete or undo (step 5), never re-create. |
| `write_failed` | Spendee refused; nothing written, batch `failed`. Report. |
| `network_error` | Nothing written or deleted; safe to run the same command again after a moment. |
| `not_logged_in`, `login_expired`, `login_needs_terminal`, `token_store_corrupt` | Stop; ask the owner to run `tool\ledger.cmd login` (email account) or `tool\ledger.cmd login --google` (Google account) in a terminal. |
| `token_store_write_failed`, `journal_write_failed`, `journal_corrupt` | Local file problem on the PC. Report it and stop; do not write anything until the owner fixes it. A corrupt journal also means undo for that batch is not available. |
| `unknown_category`, `ambiguous_category`, `unknown_wallet`, `ambiguous_wallet`, `ambiguous_label` | Use ids from the live lists; ask if still unclear. |
| `unknown_label`, `invalid_label` | The label is not in the `labels` list. Ask the owner whether to create it (see Labels); never add `--new-label` without a yes. |
| `invalid_amount`, `invalid_date`, `invalid_time`, `missing_field`, `unknown_field`, `invalid_input` | Fix the input file; `error.details` lists every bad item by index. |
| `file_not_found`, `file_read_failed`, `invalid_json` | Your input file is missing or broken; write it again and repeat the dry run (and the preview, if anything changed). |
| `wallet_read_only` | Bank wallets cannot be written; ask for another wallet. |
| `unsafe_delete` | The transaction has an unknown shape or is a transfer to or from outside Spendee; nothing was deleted. Tell the owner to delete it in the Spendee app. |
| `unpaired_transfer` | A transfer leg whose other leg is missing or does not link back; nothing was deleted. Tell the owner to delete it in the Spendee app. |
| `invalid_transfer`, `currency_mismatch` | Fix the transfer (two different wallets); a transfer between currencies is not supported: tell the owner to enter it in the Spendee app. |
| `batch_too_large` | Split into smaller batches (at most 400 transactions, 500 writes with labels). |
| `invalid_batch`, `batch_exists` | Let the CLI generate the batch id (leave out `--batch`). |
| `wrong_account`, `unknown_batch`, `not_found` | Report; do not try other ways. |
| `internal`, `build_failed`, `query_failed`, `read_failed`, `token_refresh_failed`, `unexpected_response`, others | Report code and message to the owner and stop. During a non-dry-run `create`, any code that is not an input validation code (step 4) is treated like `write_unknown`: check `batches` and `list --batch` before telling the owner anything. |
