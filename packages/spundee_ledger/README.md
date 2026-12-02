# spundee_ledger

Ledger tools for Claude chat entry sessions ([ADR-0006](../../docs/decisions/0006-claude-chat-as-entry-engine.md)):
a `LedgerAdapter` interface, its Spendee implementation over Firestore REST
([ADR-0005](../../docs/decisions/0005-spendee-integration-via-firestore.md),
[research](../../docs/research/spendee-api.md)) and the `ledger` CLI. Pure Dart, no Flutter.

- `lib/spundee_ledger.dart`: interface, models, Spendee client. No `dart:io`, so the app (TREK-72)
  and a remote MCP server (TREK-71) can use it.
- `lib/cli.dart`: the CLI and its file-based token store and batch journal (`dart:io`).
- `bin/ledger.dart`: entry point.

Tests: `dart test` in this folder (CI runs it). They use recorded Firestore responses in
`test/fixtures`; nothing talks to Spendee.

## Running it

Call the wrapper [`tool/ledger.cmd`](../../tool/ledger.cmd) from anywhere, for example from the
`entry/` workspace:

```bat
..\tool\ledger.cmd wallets
```

The wrapper builds a native executable (`build/ledger.exe`, gitignored) when the sources changed
(about 20 s, messages on stderr) and runs it (about 0.4 s per call). Every build starts with
`dart pub get`, so a missing or stale package configuration needs no manual step. Callers need to
know only the wrapper path and this contract.

## Command contract

Every call prints **exactly one line of JSON on stdout**, also for unexpected failures (code
`internal`). Non-ASCII characters are escaped as `\u` plus four hex digits (`ě` becomes
`\u011b`), so the output is safe in any console code page. Exit code `0` = success, `1` = error,
`2` = usage error.

```json
{"ok": true, ...command result...}
{"ok": false, "error": {"code": "unknown_category", "message": "...", "details": ...}}
```

Add `--pretty` to any command for indented output. `help` prints the usage text.

Dates are `YYYY-MM-DD` and times `HH:mm` in **Europe/Prague**. Wallets and categories can be
given by **id or by name** (case-insensitive, must be unique; only active categories).

| Command | Result |
|---|---|
| `login [--email E]` | **Owner only**, in a terminal. Signs in with email and password, stores the refresh token. `account`, `tokenStore`, `replacedPreviousLogin` |
| `login --google` | **Owner only**, in a terminal. Google accounts: stores the pasted refresh token of a web session (see [Google accounts](#google-accounts)). Same result as `login`. |
| `logout` | Forgets the stored login. |
| `whoami` | `account: {userId, email, signInProvider}`, `tokenStore`. `signInProvider` is `password` or `google.com`. |
| `wallets` | `wallets: [{id, name, currency, type, status, writable}]` |
| `categories [--all]` | `categories: [{id, name, type: expense\|income, state, color, image}]`; active only unless `--all` |
| `list --from D --to D [--wallet W]` | `transactions: [Transaction]`, both days inclusive, sorted by time |
| `list --batch B` | Current state of a created batch: `status`, `undoneAt` (if undone), `transactions` that still exist, `missing` refs |
| `batches [--limit N]` | Recent batches from the journal (default 20, newest first), each with `status` |
| `create --file F [--wallet W] [--batch B] [--dry-run]` | `batch`, `transactions: [Transaction]` |
| `delete --wallet W --id T [--id T2 ...] [--dry-run]` | `deleted: [{wallet, id}]`; all ids must exist and be safe to delete |
| `undo-batch --batch B [--dry-run]` | `deleted: [Transaction]`, `alreadyGone: [{wallet, id}]` |

**Transaction** (output):

```json
{"id": "8bfc...", "wallet": "f40c...", "walletName": "Peněženka", "type": "regular",
 "category": "052e...", "categoryName": "Food & Drink", "amount": "-123.5", "currency": "CZK",
 "date": "2026-11-30", "time": "18:30", "madeAt": "2026-11-30T17:30:00.000Z", "note": "Oběd"}
```

`amount` is a decimal string in the wallet currency, negative for expenses. `type` is `regular`
or `transfer` (transfers have no category). `note` is left out when empty. Dry runs have no `id`.

### create input

`--file path` reads a UTF-8 JSON file, `--file -` reads stdin. Prefer a file: Windows consoles
can mangle non-ASCII text on stdin. Accepted shapes:

```json
{"wallet": "Peněženka", "transactions": [
  {"category": "Food & Drink", "amount": 123.5, "date": "2026-11-30", "time": "18:30", "note": "Oběd"},
  {"category": "Salary", "amount": "25000", "date": "2026-11-30"}
]}
```

or a JSON array of transactions, or a single transaction object. Fields per transaction:

| Field | Required | Meaning |
|---|---|---|
| `category` | yes | Category id or name (active). Its type decides the sign. |
| `amount` | yes | **Positive** number or string, at most 2 decimals, in the wallet currency (`"150,50"` is accepted). |
| `date` | yes | `YYYY-MM-DD` |
| `time` | no | `HH:mm`; default `12:00` |
| `note` | no | Text; leading/trailing spaces are trimmed |
| `wallet` | no* | Wallet id or name; *required unless given at the top level or with `--wallet` |

Unknown fields are an error (Spendee has no payee field; put the payee in `note`). All items are
validated first (including the wallet currency's exchange rate, also in a dry run); if any is
invalid, nothing is written and `error.details` lists `[{index, code, message}]` for every
invalid item. A valid batch is written in **one atomic
commit** (at most 400 transactions). Bank wallets (`writable: false`) are refused. Foreign
currency amounts, transfers, labels and recurring transactions are not supported yet.

### Batches

Every `create` belongs to a batch: `--batch B` or a generated id like `b20261130-194652-1a2b`.
A batch id has letters, digits and `_.-`, at most 64 characters, does not start with `.` and has
no `..`; otherwise `invalid_batch`. Spendee does not store the batch
([ADR-0009](../../docs/decisions/0009-ledger-batch-journal.md)); the CLI records it in a local
journal, `%APPDATA%\spundee\batches\<batch>.json`.

The journal record is written **before** the write to Spendee, with a `status`:

| `status` | Meaning |
|---|---|
| `pending` | Recorded; the write has not finished or its outcome is unknown. |
| `committed` | The write succeeded. |
| `failed` | Spendee refused the write; nothing was written. The batch id may be used again. |

If `create` fails with **`write_unknown`** (network error, timeout or server error during the
write), the transactions may or may not exist. **Do not create them again.** Run
`list --batch B`: it shows which transactions exist and sets the status to `committed` when all
of them do. Remove a partial result with `undo-batch --batch B`. `error.details.batch` names the
batch.

`undo-batch` deletes the batch's transactions that still exist and is safe to repeat (`undoneAt`
keeps the time of the first undo). Batches created in another account are refused
(`wrong_account`).

### Delete safety

`delete` and `undo-batch` delete only regular transactions in the known document shape
(`type: regular`, `modelVersion: 1`). Otherwise they fail with `unsafe_delete` and delete
nothing; `error.details` lists `[{wallet, id, type, modelVersion}]`. Deleting one side of a
transfer would orphan the other side, and an unknown shape means Spendee changed its schema
(ADR-0005: fail safe).

### Error codes

`usage`, `internal`, `network_error`, `not_logged_in`, `login_expired`, `login_needs_terminal`,
`login_failed`, `invalid_refresh_token`, `token_store_corrupt`, `token_store_write_failed`, `file_not_found`,
`file_read_failed`, `invalid_json`, `invalid_input`, `unknown_field`, `missing_field`, `invalid_amount`,
`invalid_date`, `invalid_time`, `invalid_range`, `invalid_batch`, `batch_exists`,
`unknown_wallet`, `ambiguous_wallet`, `unknown_category`, `ambiguous_category`,
`wallet_read_only`, `not_found`, `unsafe_delete`, `unknown_batch`, `wrong_account`,
`journal_write_failed`, `journal_corrupt`, `batch_too_large`,
`unknown_currency`, `invalid_decimal`, `read_failed`, `query_failed`, `write_failed`
(refused, nothing written), `write_unknown` (outcome unknown, see Batches),
`token_refresh_failed`,
`spendee_login_failed`, `unexpected_response`, `build_failed` (wrapper).

On `not_logged_in`, `login_expired` or `token_store_corrupt`, stop and ask the owner to run
`tool\ledger.cmd login` (or `login --google` for a Google account) in a terminal. `network_error` is safe to retry; `write_unknown` is
not (see Batches).

## Credentials and local state

- `login` uses `SPENDEE_TEST_EMAIL` and `SPENDEE_TEST_PASSWORD` only when both are set and
  `--email` is not given. Otherwise it takes the email from `--email` or a prompt and the
  password from a prompt without echo (prompts go to stderr). The owner runs it;
  Claude never handles the password. Use only the Spendee **test account** until the owner
  decides otherwise (ADR-0006).
- Only the refresh token is stored: `%APPDATA%\spundee\spendee-auth.json`. Each call exchanges
  it for a one-hour ID token; nothing else is cached. The refresh token has no fixed lifetime
  and no inactivity timeout by default; Firebase revokes it when the Spendee user is deleted
  or disabled, when its tokens are revoked on Spendee's side, and for email accounts when the
  password changes. For a Google account, changing the Google password or signing out of
  Google does not reach Firebase, so the token keeps working. Then calls fail with
  `login_expired` and the owner logs in again.
- **One login is stored.** A `login` of another account (for example the Google test account
  after the email test account) **replaces** the stored token; the result says
  `replacedPreviousLogin: true`. Check `whoami` (`email`, `signInProvider`) to see which account
  the CLI uses. Batches of the other account cannot be undone until it is logged in again
  (`wrong_account`).

### Google accounts

Spendee's Google OAuth client allows no local redirect, so the CLI cannot open the Google
sign-in itself ([ADR-0010](../../docs/decisions/0010-google-sign-in-by-refresh-token-handover.md)).
Instead the owner hands over the Firebase refresh token of a signed-in web session:

1. Run `tool\ledger.cmd login --google` in a terminal. It prints these steps and a one-line
   console snippet, then waits for the token (input is not shown).
2. Open a **private** browser window and sign in at <https://app.spendee.com> with Google.
3. Press F12, open the **Console** tab and run the snippet (Chrome may ask you to type
   `allow pasting` first). It copies `stsTokenManager.refreshToken` of the signed-in user to
   the clipboard and prints only the account email. If it prints
   `Now run: copy(spendeeRefreshToken)`, run that as a second command (the DevTools `copy`
   helper does not always work after the snippet's asynchronous IndexedDB read).
   Without the snippet: **Application** tab, IndexedDB, `firebaseLocalStorageDb`,
   `firebaseLocalStorage`, entry `firebase:authUser:...`, value `stsTokenManager.refreshToken`.
4. Close the private window **without signing out**, so the CLI's session is separate from your
   everyday browser session.
5. Paste the token into the terminal and press Enter. Then copy something else to clear the
   clipboard.

The CLI checks the token with a refresh, completes the Spendee login if needed and stores the
rotated token. There is no environment-variable or file input for it. A pasted ID token
(`eyJ...`) or a value with spaces is refused with `invalid_refresh_token`; a revoked or
incomplete token with `login_failed`. Neither changes the stored login.
- `SPUNDEE_LEDGER_HOME` overrides the `%APPDATA%\spundee` directory (token and journal).
