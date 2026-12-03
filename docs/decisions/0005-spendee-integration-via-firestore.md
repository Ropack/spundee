# ADR-0005: Integrate with Spendee through its Firestore backend

- **Status**: Accepted (owner, 2026-11-30)
- **Date**: 2026-11-30
- **Trekker**: TREK-33

## Context

EPIC-7 needs to read the owner's Spendee history and push new Spundee transactions to Spendee.
Spendee has no public API. The owner decided to reverse engineer the internal API used by the
web app (TREK-33 comment). The spike found that the Spendee clients store all user data in
Google Cloud Firestore (project `spendee-app`) and read and write it directly with the Firebase
SDK; the older REST backend `api.spendee.com` is still used for login and some profile calls.
A proof of concept signed in to the test account, read wallets, categories and transactions,
and created a transaction through the public Firestore REST API; the web app showed it at once.
Details: [docs/research/spendee-api.md](../research/spendee-api.md).

## Related decisions

- ADR-0001 — process only; this record follows it.
- ADR-0002 — product scope: two-way Spendee sync, prototyped on a test account. This record
  chooses how that sync talks to Spendee; it is consistent with ADR-0002.
- The backend and sync decision (TREK-13) and the Spendee sync design (TREK-35) are not decided
  yet; they must build on this record, not contradict it.

## Options considered

1. **Firestore directly (REST API or a Firestore client library), as the official clients do.**
   Pros: proven read and write; covers every entity the apps support; no undocumented legacy
   endpoints; incremental sync possible via `updatedAt`. Cons: unofficial; schema and security
   rules can change without notice; must reproduce the exact document shape; needs the Spendee
   `v3/auth/login` step to get the `user_uuid` claim.
2. **Legacy REST endpoints on `api.spendee.com`** (`wallet-get-transactions`,
   `wallet-create-transaction`, ...). Pros: simpler JSON. Cons: the web app no longer uses them
   for transactions, so they may be stale or removed; untested.
3. **Manual export / import files.** Pros: no unofficial access. Cons: manual, one-way, no
   automatic push; does not meet the EPIC-7 goal.

## Decision

Use option 1: read and write Spendee data through Firestore, with the authentication flow
Firebase sign-in, then `POST api.spendee.com/v3/auth/login`, then token refresh, and paths
keyed by the `user_uuid` claim. Writes reproduce the web app's document shape
(`modelVersion: 1`). Export/import stays as a manual fallback. Where the sync runs (device or
server) is decided in TREK-35 together with TREK-13.

## Consequences

- The sync client needs a Firestore REST client (or library) and stores a Firebase refresh
  token securely; tokens must never be committed or logged.
- Schema drift is a risk: the sync must validate documents and fail safe on an unknown
  `modelVersion` or shape.
- Possible account blocking: keep request rates low and take a Spendee export before connecting
  the real account (TREK-38).
- Follow-up work: Google sign-in for the real account; update, delete, transfers, labels and
  recurring templates over REST; incremental sync and paging; terms of service review.
