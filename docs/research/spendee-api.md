# Spendee API research

- **Task**: TREK-33 (spike), epic EPIC-7 Spendee integration
- **Date**: 2026-11-30
- **Account used**: the clean Spendee test account from TREK-34 (email + password sign-in).
  The owner's real account (Google sign-in) was not touched.
- **Method**: reverse engineering of the web app at `https://app.spendee.com` (owner decision,
  see TREK-33 comment): network requests observed in a browser, the web app's public JavaScript
  bundles read for endpoints and document shapes, then a standalone proof of concept
  ([`tool/spendee/spendee-poc.ps1`](../../tool/spendee/spendee-poc.ps1)).
- **Decision**: [ADR-0005](../decisions/0005-spendee-integration-via-firestore.md) (Accepted).

## Summary

- There is no public API. The current Spendee clients store all user data in **Google Cloud
  Firestore** (Firebase project `spendee-app`) and read and write it **directly** with the
  Firebase SDK. The older REST backend `api.spendee.com` is still used for login, profile and
  a few other calls, but not for transactions in the web app.
- A program outside the app can do the same with the public **Firestore REST API** and a Firebase
  ID token. **Verified on 2026-11-30**: sign-in, Spendee login, reading user, wallets,
  categories and transactions, and creating a transaction. The created transaction appeared in
  the web app immediately, so Firestore security rules accept REST writes of the web app's
  document shape.
- Recommendation: **go**, using Firestore REST (or a Firestore client library) against the
  documented collections. See [Recommendation](#recommendation).

## Authentication

Firebase web config, served publicly at `GET https://app.spendee.com/firebase-config`:
`projectId: spendee-app`, `apiKey: AIzaSyCCJPDxVNVFEARQ-LxH7q2aZtdQJGGFO84`,
`authDomain: spendee-app.firebaseapp.com`. The API key is public by design (it identifies the
Firebase project, it is not a secret).

Flow (as the web app does it, reproduced by the proof of concept):

1. **Firebase sign-in**
   `POST https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=<apiKey>`
   with `{email, password, returnSecureToken: true}`. Returns `idToken` (JWT, valid 1 hour),
   `refreshToken` and `localId` (the Firebase uid).
   Google-account users (the owner's real account) sign in with Google instead; see
   [Google sign-in](#google-sign-in).
2. **Spendee backend login**
   `POST https://api.spendee.com/v3/auth/login` with headers
   `Authorization: Bearer <idToken>`, `Spendee-Platform: web`, `Spendee-Version: master`,
   `Content-Type: application/json` and body:
   ```json
   {"global_currency": "CZK", "default_wallet_name": "Wallet", "timezone": "Europe/Prague",
    "platform": "web", "version": "master", "locale": "en_US"}
   ```
   An empty body returns HTTP 500. Response:
   `{is_newly_registered, user_profile{...}, device_uuid, user_uuid}`.
   The backend adds the custom claim `user_uuid` to the Firebase user.
3. **Refresh the ID token** so it carries the new claim:
   `POST https://securetoken.googleapis.com/v1/token?key=<apiKey>`, form body
   `grant_type=refresh_token&refresh_token=<refreshToken>`. Returns `id_token` with claims
   `user_uuid, user_id, email, ...`.
4. Call Firestore with `Authorization: Bearer <id_token>`.

**Important**: the user id in Firestore paths is the Spendee `user_uuid` claim, not the Firebase
uid. Using the Firebase uid gives HTTP 403.

**Token lifetime and unattended use**: the ID token expires after 1 hour; the Firebase refresh
token does not expire on its own (it is revoked on password change, account disable or explicit
revoke). So after one sign-in, a stored refresh token lets a client or server run unattended.
Whether step 2 must be repeated after the claim is set was not tested; the claim is stored on the
Firebase user, so a later refresh should still carry it (unverified).

### Google sign-in

Investigated 2026-12-02 (TREK-65, decision
[ADR-0010](../decisions/0010-google-sign-in-by-refresh-token-handover.md)).

- The web app signs in with the Firebase JS SDK (v8 API): `signInWithPopup(GoogleAuthProvider)`
  on the web, `signInWithCredential` in the mobile apps, then the same `v3/auth/login`.
- `GET https://www.googleapis.com/identitytoolkit/v3/relyingparty/getProjectConfig?key=<apiKey>`
  lists the authorized domains: `localhost`, `spendee-app.firebaseapp.com`, `app.spendee.com`,
  `web-beta.spendee.com`, `web-beta2.spendee.com`, `app-ro.spendee.com`, `beta.spendee.com`.
- `POST accounts:createAuthUri` with `{providerId: "google.com", continueUri}` returns a Google
  authorization URL (`response_type=id_token`, client id
  `320191066468-i8ubo2on46vekd6i8739j0ifch1g5sqh.apps.googleusercontent.com`,
  `redirect_uri=<continueUri>`). Firebase accepts a `localhost` continue URI, but Google answers
  **`Error 400: redirect_uri_mismatch`** for `http://localhost:8765/callback` and
  `http://localhost`: the Firebase-managed client allows only
  `https://spendee-app.firebaseapp.com/__/auth/handler`. A CLI therefore cannot run the Google
  OAuth flow itself (no loopback redirect, no own client: `signInWithIdp` accepts only ID tokens
  of client ids Spendee configured).
- The SDK keeps the signed-in user in IndexedDB `firebaseLocalStorageDb`, object store
  `firebaseLocalStorage`, key `firebase:authUser:<apiKey>:[DEFAULT]`; the value has
  `email` and `stsTokenManager.refreshToken`. That refresh token works with
  `securetoken.googleapis.com/v1/token` exactly like the email login's token (about 440
  characters long). Its ID token should already carry `user_uuid`, because the web app ran
  `v3/auth/login`; the CLI runs that login itself if the claim is missing.
- Chosen approach: `ledger login --google`. The owner signs in at `app.spendee.com` with Google
  in a private window, copies the refresh token with a DevTools console snippet, closes the
  window without signing out and pastes the token at the CLI's no-echo prompt. The CLI refreshes
  it, runs `v3/auth/login` only if `user_uuid` is missing and stores the rotated refresh token.
  The ID token's `firebase.sign_in_provider` claim (`google.com` or `password`) is shown by
  `whoami`.
- Pitfalls found on the way: the DevTools `copy` helper is gone once a console snippet awaits,
  so the snippet captures it first; and with echo off the Windows console's line input stops at
  254 characters, so the CLI reads hidden prompts byte by byte.
- **Verified on 2026-12-02** with the owner's Google-based test account: `login --google`,
  `whoami` (`signInProvider: google.com`), `wallets`, `list`, `create` (the transaction appeared
  in the web app) and `undo-batch`.

## Firestore data model

Database `projects/spendee-app/databases/(default)`. Collection paths, taken from the web app
(`Collections` map in the bundle):

```
users/{userUuid}
users/{userUuid}/categories/{categoryId}
users/{userUuid}/labels/{labelId}
users/{userUuid}/wallets/{walletId}
users/{userUuid}/wallets/{walletId}/walletInvites/{id}
users/{userUuid}/wallets/{walletId}/transactions/{transactionId}
users/{userUuid}/wallets/{walletId}/transactions/{transactionId}/transactionLabels/{id}
users/{userUuid}/wallets/{walletId}/transactions/{transactionId}/transactionAttachments/{id}
users/{userUuid}/wallets/{walletId}/transactionTemplates/{id}          (recurring transactions)
users/{userUuid}/wallets/{walletId}/transactionTemplates/{id}/transactionTemplateLabels/{id}
users/{userUuid}/budgets/{budgetId}
users/{userUuid}/homeFeedEvents, homeFeedCards, agreements, viewedDialogs,
                 bankConnections, deletedDocuments
currencies/{code}, configurations, userProfiles
```

All document ids are client-generated UUID v4. Every document has `path` (a map of the ids in its
path, e.g. `{user, wallet, transaction}`), `modelVersion: 1` and `updatedAt` (server timestamp).
Decimal values are **strings** (`toSignificantDigits(46).toFixed(8)`, trailing zeros removed).
Empty or undefined fields are removed before writing.

### User (`users/{userUuid}`)

`legacyId` (int, id in the old REST backend), `registeredAt`, `globalCurrency` ("CZK"),
`timezone`, `profile{firstname, lastname, email, photo, birthDate}`,
`subscription{type ("free"), platform, productId, expirationDate, ...}`,
`referral{code, referredUsersCount, isRegisteredViaReferral}`, `device{countryCode, languageCode}`,
`visibleWallets`, `notificationEnabled`, `lastActivityAt`.

### Wallet

`name`, `currency` ("CZK"), `type` ("cash"; also "bank" for connected bank wallets, which the
web app does not allow to add transactions to), `status` ("active"), `startingBalance` (decimal
string), `visibleCategories` (array of category ids), `sharedWithUsers`.

### Category

`name`, `type` ("expense" | "income"), `color` ("#FFA801"), `image` (icon number, rendered from
`https://api.spendee.com/categories/cat_<image>.svg`), `state` ("active"), `countInOverview`,
`mergedToCategoryPath`, `legacyId`. A new account gets its own copy of the default categories
(own UUIDs), so category ids differ per user.

### Transaction

Observed document of a transaction created in the web app:

```json
{
  "type": "regular",
  "category": "052e7d41-79da-4c07-8ecd-dc725406ec12",
  "note": "Test obed",
  "amount": "-150",
  "usdValue": {"exchangeRate": "0.04463692", "amount": "-6.695538"},
  "madeAt": "2026-11-30T16:23:13Z",
  "madeAtTimezone": "Europe/Prague",
  "madeAtTimezoneOffset": 3600,
  "path": {"user": "<userUuid>", "wallet": "<walletId>", "transaction": "<transactionId>"},
  "author": "<userUuid>",
  "modelVersion": 1,
  "updatedAt": "<server timestamp>"
}
```

- `amount`: decimal string in the **wallet currency**, negative for expenses, positive for income
  (the client flips the sign by category type).
- `usdValue`: USD rate of the wallet currency and the amount in USD. `currencies/{code}`
  has `usdExchangeRate` = units of the currency per 1 USD (CZK: about `22.37`). The web app
  writes `exchangeRate = 1 / usdExchangeRate` and `amount = amount / usdExchangeRate`, each
  rounded to 8 decimals (verified 2026-11-30, TREK-69).
- Foreign currency: `customCurrencyValue{currency, exchangeRate, amount}` holds the original
  amount; `amount` is then converted to the wallet currency.
- `madeAt`: Firestore timestamp (UTC). The web app uses the chosen date with the current time of
  day; `madeAtTimezoneOffset` is in seconds.
- Optional: `reminder`. A transaction with `repeat` is stored as a template in
  `transactionTemplates` with `startDate`, `startDateTimezone`, `startDateTimezoneOffset`,
  `endDate` instead of `madeAt`.
- **Transfers** between two wallets of the account: two transaction documents, one per wallet,
  both `type: "transfer"`, without `category`. Each has `linkedTransactionPath` = the path of
  the other leg without the database prefix (`users/{u}/wallets/{w}/transactions/{t}`). The
  source leg's `amount` is negative, the target leg's positive (the client passes the absolute
  amount with category type `expense` or `income`, which flips the sign). `note` is always
  written, as `""` when there is none (`removeEmpty` drops only `undefined`, and `saveTransfer`
  passes `note || ""`). The rest is the regular shape: `usdValue` per leg in its wallet's
  currency, `madeAt` with `madeAtTimezone`/`madeAtTimezoneOffset`, `path`, `author`,
  `modelVersion: 1`, `updatedAt`. `targetWallet` is written only on recurring transfer
  templates (`transactionTemplates`), never on a transaction; the app derives the other wallet
  from `linkedTransactionPath`. A transfer without `linkedTransactionPath` is a one-way
  transfer (money to or from outside Spendee). Labels are never saved on a transfer
  (`if (labels && type !== "transfer")`). Between wallets of different currencies each leg
  gets `customCurrencyValue` and the amount is converted (not supported by the ledger CLI).
  The web app writes each leg in its **own** commit (`saveTransfer` calls
  `saveTransactionOrTemplate` twice without a shared batch); when the owner deletes a transfer
  it deletes the linked leg too (`removeTransferLinkedTransaction`). Read from the web app's
  public bundle on 2026-12-04 (TREK-99; functions `saveTransfer`, `saveTransactionOrTemplate`,
  `addMadeAt`, `removeEmpty`, `mapTransaction`); no test data was written. The ledger CLI writes
  both legs in one commit (ADR-0017). The first REST write is checked by the owner in Spendee.
- Labels (tags): label `users/{u}/labels/{labelId}` =
  `{text, path{user, label}, modelVersion: 1, updatedAt}`. Link document
  `.../transactions/{t}/transactionLabels/{linkId}` =
  `{label: <labelId>, author: <userUuid>, path{user, wallet, transaction, transactionLabel},
  modelVersion: 1, createdAt}` (timestamp, no `updatedAt`). The link id is its own UUID, not the
  label id. The transaction document itself has no label field. Label texts are not unique:
  two labels can differ only in letter case. Verified on 2026-12-03 (TREK-98) by reading labels
  and labelled transactions made by the Spendee apps (read only, no write).
- Firestore does not delete subcollections with their parent: deleting a labelled transaction
  must delete its `transactionLabels` documents too, or they stay behind. The ledger CLI does
  this in the same commit. Whether the web app does the same was not checked.
- **Split transactions**: no split concept found in the client code. A split in Spundee will
  have to map to several Spendee transactions (decide in TREK-35).
- The web app writes a transaction and its labels in one Firestore batch (`commit`).

## Reading, incremental changes, writing

- **Read**: `GET .../documents/<collection path>?pageSize=<n>&pageToken=<t>` lists a collection
  (the proof of concept reads the user, wallets, categories and transactions).
  For years of history, page through each wallet's `transactions`, or use
  `POST .../documents:runQuery` with a structured query (filters, `orderBy`).
- **Incremental changes**: every document has `updatedAt`, so a sync can query
  `updatedAt > lastSync` per collection (`runQuery`; may need a composite index on Spendee's
  side, untested). Deletions do not show up in such a query; the collection
  `users/{u}/deletedDocuments` suggests the clients record deletions there (content not
  inspected yet).
- **Write**: `POST .../documents:commit` with
  `{writes: [{update: {name, fields}, currentDocument: {exists: false},
  updateTransforms: [{fieldPath: "updatedAt", setToServerValue: "REQUEST_TIME"}]}]}`.
  Fields use Firestore REST typed values (`stringValue`, `integerValue`, `timestampValue`,
  `mapValue`). **Verified** for creating a regular expense.
- **Delete** (verified 2026-11-30, TREK-69): the web app deletes a regular transaction with a
  plain Firestore `delete` in a batch commit (`removeTransactionOrTemplate` in the bundle); it
  does not write to `deletedDocuments` itself (the clients only read that collection, so it is
  presumably filled on Spendee's side). Over REST: `POST .../documents:commit` with
  `{writes: [{delete: <name>, currentDocument: {exists: true}}]}` works. Deleting a document
  that no longer exists returns **HTTP 403** ("Missing or insufficient permissions"), not 404,
  so check existence first (`POST .../documents:batchGet` returns `found` or `missing` per
  document). Bank wallets refuse deletes in the web app; the ledger CLI refuses them too.
- **Security rules accept only the web app's fields** (verified 2026-11-30, TREK-69): a
  transaction with one extra field (`spundeeBatch`) is rejected with HTTP 403; the same document
  without it is accepted. Writes must reproduce the web app's shape exactly. See ADR-0009.
- **Update**: not tested. It is the same `commit` with an `updateMask`.

## Other `api.spendee.com` endpoints

Seen in the bundle (`SERVER_API_URL` = `https://api.spendee.com/`, bank API
`https://api2.spendee.com/`); request headers `Authorization: Bearer <idToken>`,
`Spendee-Platform`, `Spendee-Version`, `Device-Uuid`. Called live by the web app:
`v3/auth/login`, `v1.4/user-get-profile`, `api2 v4/providers`. Others exist (for example
`v1.8/wallet-get-transactions`, `v1.5/wallet-create-transaction`, `v1/exchange-rate`,
`v2/wallet-balances`, `v1.6/user-currencies`) but the web app no longer uses them for
transactions; they may be legacy and were not tested.

## Rate limits, terms of service, risks

- Not measured. Firestore has per-project quotas on Spendee's side; normal sync volumes
  (hundreds to a few thousand documents) are far below what the apps themselves generate.
- Terms of service: reviewed in TREK-67, see [Terms of Use review](#terms-of-use-review).
  Automated access through anything other than the official apps is **not allowed** by the
  Terms. Risk: the account could be suspended or terminated, or Spendee changes the schema or
  security rules and the sync breaks. Mitigations: keep writes in exactly the web app's shape,
  write slowly, keep a Spendee export as backup before connecting the real account (TREK-38),
  and detect schema changes (`modelVersion`) and fail safe.

## Terms of Use review

- **Task**: TREK-67, reviewed 2026-12-02.
- **Sources**: the Terms of Use PDF
  (`https://files.spendee.com/terms-and-conditions/Terms%20of%20Use.pdf`), the web version
  `https://www.spendee.com/terms-of-use/` ("Last updated November 26, 2026"), and the Privacy
  Policy, which the Terms incorporate
  (`https://files.spendee.com/terms-and-conditions/Privacy%20Policy.pdf`). The PDF and the web
  version differ only in refund and reseller (Paddle) wording; the clauses below are the same
  in both. The Terms have no numbered clauses, so references are section headings.
- Not legal advice; a plain reading by the project.

### What the Terms say

| Topic | Section | What it says |
| --- | --- | --- |
| Automated / third-party access | *License and ownership* | The licence forbids accessing Spendee by any means other than the official apps: "you may not access Spendee with other means than the official application". The same sentence forbids to "mine or extract any data from Spendee databases". |
| Reverse engineering | *License and ownership* | The same sentence forbids, among others, modifying, reverse engineering, hacking, decoding, decrypting, decompiling or disassembling the app, creating derivative works of it, and circumventing protection of Paid features. |
| API use | (none) | No public API is offered and no clause grants API access. Rate limits, bots or scraping are not mentioned by name; the clauses above cover them. The only "API" mentions are Spendee's own bank aggregators (Salt Edge, Plaid) and third-party services (*Payment account synchronization*, *Third-party Services*). |
| Interference | *Your use of Spendee* | Use only for the intended purpose; no activity that interferes with or illegitimately accesses servers or services of third parties. |
| Credentials | *Registration and User Account* | Login information must stay confidential and must not be shared; the user is liable for all activity under the account. |
| Suspension | *Registration and User Account* | Spendee may "suspend your Spendee account at any time". No notice or reason stated. |
| Termination | *Term and Termination* | Spendee may terminate for any reason with 2 months' notice; immediately when both parties agree or in AML/crime cases. The user may terminate at any time by e-mail. "Termination always includes deletion of your user account." The PDF rules out refunds on user termination and on termination for a breach; the web version points to the Refund Policy. |
| Service changes | *Maintenance and Support* | Spendee may change or discontinue features without notice and has no obligation to maintain the app. |
| User content and backups | *User content* | Spendee may remove or disable access to any user content for any reason. The user is solely responsible for backing up their content. |
| Liability | *Warranties and Limitation of Liability* | To the fullest extent permitted by law, Spendee excludes liability for damages, explicitly including loss of data and use, hacking, failures or modification of the service; total liability is capped at USD 50. The exclusion does not cover fraud, misrepresentation or personal injury or death, and the Terms note it may not fully apply in some jurisdictions. The service is provided as is, at the user's sole risk. |
| Indemnification | *Indemnification* | The user indemnifies Spendee against third-party claims arising out of their use. |
| Law | *Governing Law and Disputes* | Czech law, courts at Spendee's seat (Prague). |

The Privacy Policy adds nothing on automated access. It lists the data Spendee keeps
(including registered devices and access tokens of the sign-in provider) and says account
deletion is permanent and cannot be undone. Under *Your rights* it gives, besides the in-app
export, a right to a full export of personal data at any time on request to
`hello@spendee.com`. The Terms themselves have no export clause.

### Risk assessment for this project

Use case: the ledger CLI (`packages/spundee_ledger`) calls Firebase Auth and the Firestore REST
API with the owner's own account, on the owner's behalf, from the owner's machine, at low
volume (a few reads and writes per chat entry session). It writes documents in exactly the
web app's shape.

- **Is it allowed?** No. Using the CLI is access by means other than the official
  application, and the protocol was learned by reverse engineering the web app (TREK-33). It
  is a breach of the licence in *License and ownership*. Doing it for personal, non-commercial
  use on one's own data does not change that; there is no exception in the Terms.
- **Likelihood of action against the account: low.** The requests go to the same Firebase
  endpoints with the same public API key and the same document shapes as the web app, from one
  account, at a volume far below what the apps generate. They differ in client details (for
  example the HTTP client's user agent), so Spendee could detect them if it looked. There is no
  sign of active enforcement against personal tools (none found in the Terms or the policy),
  but that was not researched further.
- **Likelihood of breakage: medium over time.** Spendee may change the schema, the security
  rules, or enable Firebase App Check without notice (*Maintenance and Support*). Breakage
  stops the CLI; it does not by itself harm the account.
- **Impact if Spendee acts: high.** Suspension is possible at any time without notice;
  termination deletes the account and all its data, and deletion cannot be undone. Spendee
  may also remove or disable access to any user content for any reason. Spendee excludes
  liability for lost data (cap USD 50). A paid subscription may be lost without a refund.
- **Other risks**: a malformed write could corrupt data in the real account; the Terms put the
  whole risk on the user. Indemnification and credentials clauses are not a practical concern
  here: tokens stay on the owner's machine and are used only by the owner's tool.

**Overall**: a clear breach of the Terms with a low chance of enforcement and a high cost if it
happens. Acceptable only as the owner's informed choice, with these mitigations before and while
connecting the real account (TREK-38):

1. A Spendee export as a backup before the first write, refreshed regularly (the Terms make
   backups the user's job). If the in-app export turns out to be partial, request the full
   personal-data export from `hello@spendee.com` (Privacy Policy, *Your rights*); it is the only
   route to a complete backup, and termination would delete the account.
2. Low volume: no bulk imports, no polling loops; read only what an entry session needs.
3. Writes only in the web app's exact document shape (ADR-0005, ledger client from TREK-69), so
   the real apps never see odd data.
4. Fail safe and stop on unexpected responses (schema change, `permission-denied`, App Check
   errors) instead of retrying.
5. Do not disguise the client. If the risk becomes unacceptable, the clean options are asking
   Spendee for permission (`hello@spendee.com`) or falling back to manual
   [export and import](#fallback-export-and-import).

## Fallback: export and import

The web app has an **Import** button (sample file
`https://api.spendee.com/assets/Spendee_import_sample.xls`); the mobile apps reportedly offer a
CSV export (not checked). This is a manual, one-way fallback if direct access stops working.
Not tested.

## Recommendation

- **Go** with direct Firestore access, using the flow above. It is the same path the official
  clients use, so it covers everything the apps can do (wallets, categories, transactions,
  labels, recurring templates, transfers).
- **Device or server**: both are technically possible (plain HTTPS + a stored refresh token).
  Push of new Spundee transactions can run on the device when the app is online. A server is
  needed only for unattended work while no device is online; this fits the backend decision in
  TREK-13 and is decided in the sync design TREK-35.
- The owner's real account uses Google sign-in; the ledger CLI supports it since TREK-65
  (ADR-0010).

## Proof of concept

[`tool/spendee/spendee-poc.ps1`](../../tool/spendee/spendee-poc.ps1) (Windows PowerShell 5.1):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tool/spendee/spendee-poc.ps1 -ReadOnly
powershell -NoProfile -ExecutionPolicy Bypass -File tool/spendee/spendee-poc.ps1
```

It reads credentials from the user environment variables `SPENDEE_TEST_EMAIL` and
`SPENDEE_TEST_PASSWORD` (or prompts), never prints tokens, and writes the result to
`tool/spendee/out/spendee-poc.out.json` (gitignored). Without `-ReadOnly` it creates a
transaction "REST test" of -42 in the first wallet. Use only with the test account.

Result of the run on 2026-11-30: all steps `ok` (sign-in, Spendee login, token refresh, read,
create, read back); the created transaction was visible in the web app.

## Ledger CLI

TREK-69 turned this into a Dart client and the `ledger` CLI
([`packages/spundee_ledger`](../../packages/spundee_ledger/README.md)), used by Claude chat
entry sessions (ADR-0006). It reads wallets, categories, labels and transactions (`runQuery` on
`madeAt` per wallet), creates transactions with their labels and transfers (both legs) in one
commit and deletes them with their label links (both legs of a transfer together). The first
REST write of labels (`create` with labels, TREK-98) and of a transfer (TREK-99) is checked by
the owner in the web app.

## Open points (follow-up tasks)

- Update, the content of `deletedDocuments`, recurring templates, incremental query on `updatedAt` and paging over a large history: TREK-66.
- Terms of service review: done in TREK-67, see [Terms of Use review](#terms-of-use-review).
