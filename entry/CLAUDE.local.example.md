# Spendee account for entry sessions

Owner only. Claude never edits this file.

<!--
Template for entry/CLAUDE.local.md (gitignored, ADR-0012). The owner copies this file to
CLAUDE.local.md in this folder and fills in the account(s) from `tool\ledger.cmd whoami`.

- Mode: `test` or `real`. `real` works only while entry/CLAUDE.md says
  `Real account: unlocked` (unlocked by TREK-38 after all its gates were passed).
- Accounts: test mode may list several test accounts; real mode lists exactly one account.
  Both `userId` and `email` must match `whoami`.
- To switch accounts: run `tool\ledger.cmd login` (or `login --google`) in your own terminal,
  then change Mode and Accounts here. Entry sessions read this file again before every write.
-->

- Mode: test
- Accounts:
  - userId: `<userId from whoami>`, email: `<email from whoami>`
