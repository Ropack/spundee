# ADR-0030: Local ledger backup: unencrypted snapshots, never to a plain cloud folder

- **Status**: Proposed
- **Date**: 2027-01-02
- **Trekker**: TREK-91

## Context

The ledger CLI keeps the entry record store, receipt attachments and the batch journal under
`%APPDATA%\spundee` on the owner's PC (ADR-0009, ADR-0011). The server's backups (ADR-0024) do
not cover them, and the server is not installed yet. The data is personal. ADR-0021 and ADR-0024
require encryption when the server's backup folder is cloud-synced; whether the local backup must
do the same was open. The local store is temporary: it is to move to the server (TREK-92).

## Related decisions

- ADR-0011 — Entry record store. This record implements its backup line.
- ADR-0009 — Batch journal; backed up with the store.
- ADR-0021, ADR-0024 — Server backups. Consistent in the aim (no readable personal data in a
  cloud folder), the snapshot method and the 14/8/12 rotation; differs in how a cloud folder is
  handled: the local backup refuses it instead of encrypting.
- ADR-0019 — `record repair` rebuilds records from the journal, so the database is copied first.
- ADR-0001 to ADR-0008, ADR-0010, ADR-0012 to ADR-0018, ADR-0020, ADR-0022, ADR-0023, ADR-0025
  to ADR-0028 — reviewed; unrelated.

## Options considered

### A cloud-synced backup folder

1. **Refuse it; the backup is plain files (chosen).** Pros: no own cryptography; restore needs no
   key, so there is no key to lose; a cloud copy is still possible through a drive that encrypts
   on the PC (for example a Cryptomator vault). Cons: an off-site copy needs that extra tool; the
   folder check recognises only the common sync clients.
2. **Encrypt as the server does (ADR-0024 format, owner's RSA key).** Pros: a cloud folder works
   directly; one key for both backups. Cons: a second implementation of the file format, key
   parsing and restore in Dart, with a new cryptography dependency, for a store that is due to
   move to the server.
3. **Allow plain files anywhere and only warn.** Pros: simplest. Cons: receipts and spending data
   end up readable at a cloud provider; a warning in a scheduled task's log is not seen.

### What is copied

1. **Only what the code names (chosen)**: the database, the attachment files the database lists
   and journal files that parse as the batch their name says. A credential file cannot get in.
2. **The home folder minus excluded files.** Cons: a new secret file is backed up until someone
   excludes it.

## Decision

- `ledger backup run --to <folder>` writes `snapshots/<UTC time>/` (database by `VACUUM INTO`,
  batch records, a manifest with hashes and row counts) and copies new attachments into a shared
  `attachments/` folder. Never the login, the confirmed account or anything under `invest\`.
- The backup is **not encrypted**. The command refuses folders it recognises as cloud-synced;
  the documentation requires a local or external disk, or client-side encryption, for any other
  synced folder.
- Rotation as on the server: newest of each of the last 14 days, 8 weeks and 12 months.
  Attachment copies are never removed, as the store never removes an attachment.
- `ledger backup restore` verifies everything before writing and never overwrites records.
- The owner schedules it with a Windows scheduled task (package README).

## Consequences

- Without client-side encryption there is no off-site copy: a loss of the PC and its external
  disk together loses the local data (Spendee keeps the transactions themselves).
- A failed scheduled run is visible only in the task result and the log.
- The cloud folder check is a guard, not a guarantee. It knows the folder names of the common
  sync clients and follows links; it does not find other clients (for example Nextcloud or Proton
  Drive), renamed folders or ordinary folders a client is set to back up.
- The Trading 212 store under `invest\` is not covered (TREK-124).
- Revisit when the store moves to the server (TREK-92; its backups then cover it), or if the
  owner wants a plain cloud folder or built-in encryption.
