# ADR-0024: Server backups: VACUUM INTO snapshots, encryption to an owner-held RSA key, 14/8/12 rotation

- **Status**: Accepted (owner, 2026-12-29)
- **Date**: 2026-12-22
- **Trekker**: TREK-110

## Context

ADR-0021 (*Backups*) decided the shape of the server's backups: a nightly job (and on demand)
writes a consistent SQLite snapshot with `VACUUM INTO`, copies new attachment files and the Data
Protection key ring to a folder the owner chooses; when that folder is a synced cloud folder,
the snapshot and the attachments are encrypted with a key the owner keeps; rotation 14 daily, 8
weekly, 12 monthly; a restore command, a CI restore test and a periodic restore drill.

It left open how the encryption key is held, the file format, the folder layout, the default
folder, and how the job copes with a PC that is off or asleep at night. The server runs as the
virtual account `NT SERVICE\SpundeeServer` and its data folder is locked down (TREK-107); its
secrets are encrypted with Data Protection and a certificate the owner also keeps as a PFX
export (TREK-109).

## Related decisions

- ADR-0021 — Backend and sync. This record implements its *Backups* section and refines it;
  it changes nothing there.
- ADR-0011 — Entry record store (SHA-256 content-addressed attachments). The backup keeps
  attachments by the same hash and verifies it on restore.
- ADR-0020, ADR-0023 — reviewed; unrelated (Trading 212 CLI, web frontend).
- ADR-0001 to ADR-0019, ADR-0022 — reviewed; unrelated (process, app, entry, tax report).

## Options considered

### Key for encryption

1. **Symmetric key or passphrase stored on the server** (for example in the secret store).
   Pros: simple AES. Cons: the server must hold a secret that decrypts every backup; it would
   live in the database being backed up; a passphrase needs a KDF and an unattended job cannot
   ask for it.
2. **RSA key pair, the server holds only the public key** (chosen). Pros: nothing on the server
   decrypts a backup; the public key is not a secret, so it is a plain file setting; restore
   needs the owner's password-protected private key. Cons: a small custom file format; RSA-OAEP
   adds about 0.5 KB per file.
3. **External tool (age, gpg, 7-Zip)**. Pros: well-known formats. Cons: a separate install on
   the PC and in the container, process plumbing, harder to test in CI.
4. **The Data Protection certificate**. Pros: one key less. Cons: its private key is on the
   server (non-exportable but usable by the service), so it does not meet "a key the owner
   keeps"; a server compromise would decrypt every backup.

### Snapshot layout

1. **One archive (zip) per night.** Pros: one file. Cons: every night copies every attachment
   again; a cloud folder uploads all of it every night.
2. **Snapshot folders plus a shared, write-once attachment store** (chosen). Pros: a night copies
   only new attachments; the cleanup can run without the private key (a plain list of stored
   names per snapshot). Cons: a snapshot is not a single self-contained file.

## Decision

- **Snapshot**: `VACUUM INTO` a file in the private data folder, then copy or encrypt it into
  `snapshots/.partial-<UTC time>/`, with the key ring files and a manifest (database SHA-256,
  row count of every table, attachments, key ring files); the folder is renamed to
  `snapshots/<yyyyMMddTHHmmssZ>` when complete. The manifest holds the SHA-256 and size of the
  database and of every key ring file. Attachments are listed after the database
  snapshot, so every attachment the snapshot refers to is included; each new one is copied once
  into `blobs/` and checked against its hash.
- **Encryption** when `Spundee:Backup:PublicKeyFile` is set: per file a random AES-256 key,
  wrapped with RSA-OAEP-SHA256 to the owner's RSA-4096 public key; the content is AES-256-GCM in
  64 KiB chunks with a counter nonce and a last-chunk flag (STREAM), the header as associated
  data. Encrypted attachment files are named by SHA-256 of the public key and the attachment
  hash. `backup keygen` creates the pair, the private key as PKCS#8 PEM encrypted with the
  owner's password (AES-256-CBC, PBKDF2-SHA256, 600,000 iterations). A target that once held an
  encrypted backup refuses a plain one. Encryption stays optional for a local second disk, as
  ADR-0021 says; the runbook requires it for a cloud folder.
- **Target**: `Spundee:Backup:TargetPath`, default `backups` inside the data folder (same ACL,
  same container volume); `deploy/set-backup-target.ps1` sets another folder with the data
  folder's ACL. The job never touches the PFX export; it warns when key-like files sit in the
  target.
- **Schedule**: a Quartz cron trigger at 02:30 local time with fire-and-proceed misfire handling
  (a night missed during sleep runs at wake-up), plus a one-shot trigger five minutes after
  start (a night missed while the PC was off). Both skip when the newest snapshot is younger
  than 12 hours. The job does not run concurrently; a lock file guards the target against the
  on-demand command.
- **Rotation**: keep the newest snapshot of each of the last 14 UTC days, 8 ISO weeks and 12
  months, and always the newest; then delete attachment copies no kept snapshot lists.
- **Restore**: `Spundee.Server backup restore <snapshot|backup folder> --data <empty folder>
  [--private-key <file>]` checks the database hash, `PRAGMA integrity_check`, the row counts and
  every attachment and key ring file hash, and removes what it wrote when a check fails. With a
  private key it refuses a plain snapshot and a manifest that names another key (a planted
  plain snapshot must not restore as if genuine). CI runs a snapshot-while-writing, restore and secret-read round trip.
  The owner's restore drill is in `server/README.md`.

## Consequences

- No secret on the server can decrypt a backup; losing the private key or its password makes the
  encrypted backups useless. The owner keeps both, with the PFX export, outside the backup.
- The on-demand `backup run` runs as the (elevated) owner, not the service, and does not read the
  service's registry settings, so it takes the folder and key as options.
- The format is ours; `formatVersion` in the manifest and the file magic `SPBKENC1` allow a
  later version. Revisit when the server moves to hosting (an S3-compatible target, ADR-0021).
- Snapshot times and the number of attachments are visible in a cloud folder; contents and
  attachment hashes are not.
- Public-key encryption gives confidentiality, not sender authenticity: anyone with the public
  key can write encrypted files that restore as genuine, and can compute the stored names of
  attachments they know, to test whether the backup holds them. Both hold only while the public
  key stays private in practice, so it is kept on the PC and with the private key, never in the
  backup folder. Signing the manifest with a server-held key was not chosen: a server
  compromise would expose that key as well, and the threat is someone who can write the cloud
  folder only.
