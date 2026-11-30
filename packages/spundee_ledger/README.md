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
(about 20 s, messages on stderr) and runs it (about 0.4 s per call). Callers need to know only
the wrapper path and this contract.

## Command contract

Every call prints **exactly one line of JSON on stdout**. Non-ASCII characters are escaped
(`ě`), so the output is safe in any console code page. Exit code `0` = success, `1` = error,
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
| `login [--email E]` | **Owner only**, in a terminal. Signs in, stores the refresh token. |
| `logout` | Forgets the stored login. |
| `whoami` | `account: {userId, email}` |
| `wallets` | `wallets: [{id, name, currency, type, status, writable}]` |
| `categories [--all]` | `categories: [{id, name, type: expense\|income, state, color, image}]`; active only unless `--all` |
| `list --from D --to D [--wallet W]` | `transactions: [Transaction]`, both days inclusive, sorted by time |
| `list --batch B` | Current state of a created batch: `transactions` that still exist, `missing` refs |
| `batches [--limit N]` | Recent batches from the journal (default 20, newest first) |
| `create --file F [--wallet W] [--batch B] [--dry-run]` | `batch`, `transactions: [Transaction]` |
| `delete --wallet W --id T [--id T2 ...] [--dry-run]` | `deleted: [{wallet, id}]` |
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
validated first; if any is invalid, nothing is written and `error.details` lists
`[{index, code, message}]` for every invalid item. A valid batch is written in **one atomic
commit** (at most 400 transactions). Bank wallets (`writable: false`) are refused. Foreign
currency amounts, transfers, labels and recurring transactions are not supported yet.

### Batches

Every `create` belongs to a batch: `--batch B` (letters, digits, `_.-`, max 64, must be new) or a
generated id like `b20261130-194652-1a2b`. Spendee does not store the batch
([ADR-0009](../../docs/decisions/0009-ledger-batch-journal.md)); the CLI records it in a local
journal, `%APPDATA%\spundee\batches\<batch>.json`. `undo-batch` deletes the batch's transactions
that still exist and is safe to repeat. Batches created in another account are refused
(`wrong_account`).

### Error codes

`usage`, `not_logged_in`, `login_expired`, `login_needs_terminal`, `login_failed`,
`invalid_json`, `invalid_input`, `unknown_field`, `missing_field`, `invalid_amount`,
`invalid_date`, `invalid_time`, `invalid_range`, `invalid_batch`, `batch_exists`,
`unknown_wallet`, `ambiguous_wallet`, `unknown_category`, `ambiguous_category`,
`wallet_read_only`, `not_found`, `unknown_batch`, `wrong_account`, `batch_too_large`,
`unknown_currency`, `invalid_decimal`, `read_failed`, `query_failed`, `write_failed`, `token_refresh_failed`,
`spendee_login_failed`, `unexpected_response`, `build_failed` (wrapper).

On `not_logged_in` or `login_expired`, stop and ask the owner to run `tool\ledger.cmd login` in a
terminal.

## Credentials and local state

- `login` takes the email from `--email`, `SPENDEE_TEST_EMAIL` or a prompt, and the password from
  `SPENDEE_TEST_PASSWORD` or a prompt without echo (prompts go to stderr). The owner runs it;
  Claude never handles the password. Use only the Spendee **test account** until the owner
  decides otherwise (ADR-0006).
- Only the refresh token is stored: `%APPDATA%\spundee\spendee-auth.json`. Each call exchanges
  it for a one-hour ID token; nothing else is cached.
- `SPUNDEE_LEDGER_HOME` overrides the `%APPDATA%\spundee` directory (token and journal).
