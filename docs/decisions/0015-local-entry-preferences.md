# ADR-0015: Account-specific entry preferences in a local file, with a guided setup

- **Status**: Accepted (owner, 2026-12-03)
- **Date**: 2026-12-03
- **Trekker**: TREK-95

## Context

The repository is public, and anyone who clones it has their own Spendee account, with their own
wallets, category names and habits. Today `entry/mapping.md` is committed and mixes generic rules
(cash payment means the cash wallet, ask for card payments) with names from the owner's test
account (English category names, the cash wallet's name). The owner's real account, connected in
TREK-38, has different and partly Czech names, so the committed hints would be wrong there, and
putting the real account's names into the file would publish them.

The owner decided (2026-12-03, TREK-38) that the repository holds only generic, universally valid
entry rules, and everything specific to one account lives in local, gitignored files. Before the
first real entries, the preferences need a home and a simple way to fill them in.

What counts as an account-specific preference:

- wallet defaults ("unless I say otherwise, use this wallet"), the cash wallet, card wallets;
- words, shops and receipt items mapped to categories;
- payment sources and the joint account (until the payment source registry of TREK-86 exists);
- other defaults (for example how receipts are split, or the usual note style).

The owner does not want extra locks or friction (ADR-0012, accepted exposure).

## Related decisions

- ADR-0006 (Claude chat as entry engine) — refines its component list: the "mapping notes" become
  a committed template plus a local preferences file. The write rules (preview, explicit yes,
  duplicate check, never guess) do not change.
- ADR-0011 (entry record store) — consistent with; the record store keeps data about transactions
  and, with TREK-86, the payment source registry. The preferences file holds only hints for
  choosing wallets, categories and sources; when TREK-86 lands, payment sources move to the
  registry and the preferences keep at most a default source per wallet.
- ADR-0012 (explicit account mode) — consistent with; `entry/CLAUDE.local.md` stays the owner-only
  account lock and is never touched by Claude, including during the setup. Preferences are a
  separate file with a different editing rule, because a wrong preference only changes a
  proposal that the owner still sees in the preview, while a wrong account lock could send writes
  to the wrong account.
- ADR-0001 to ADR-0005, ADR-0007 to ADR-0010, ADR-0013, ADR-0014 — unrelated (process, scope,
  Flutter version, Spendee access, PR merging, models, batch journal, sign-in, review skipping,
  cost tracking).

## Options considered

### Where the preferences live

1. **A separate gitignored file `entry/preferences.md`, read by the skill (chosen).** Pros: plain
   Markdown the owner can read and edit; not in git; separate from the account lock, so it can have
   a looser editing rule. Cons: one Read call at the start of a session.
2. **A section inside `entry/CLAUDE.local.md`.** Pros: loaded automatically. Cons: mixes the
   owner-only account lock with data Claude may update; ADR-0012 says Claude never edits that file.
3. **Rows in the record store (SQLite).** Pros: structured. Cons: needs CLI commands for every
   preference kind; harder for the owner to read and edit; free-form rules ("ask if over 1000 Kč")
   do not fit a table.

### Who may edit the preferences file

1. **The owner, and Claude whenever the owner states a lasting preference (chosen by the
   owner).** No separate yes per change: Claude updates the file when the owner says something
   like "zapamatuj si", "vždycky", "Rohlík je potraviny", or agrees to Claude's offer to remember a
   correction, and reports the change in one line, so the owner can say "vrať to". Pros: no
   friction; the owner on the phone never opens a text editor. Cons: a misunderstood remark can
   end up as a hint; this is cheap, because every hint is still visible in the preview before any
   write.
2. **Claude only after an explicit yes to the exact change.** Not chosen: the owner does not want
   to approve every small preference ("nemusíme to tak betonovat").
3. **Owner only.** Cons: every new hint means opening a text editor.

### Guided setup

1. **A section of the `spendee-entry` skill (chosen).** It runs when the preferences file is
   missing, or when the owner asks ("nastav preference"). Pros: no new skill to keep isolated; it
   sits next to the rules that use the preferences. Cons: makes the skill longer.
2. **A separate skill.** Pros: smaller main skill. Cons: one more skill for a step that runs once
   per PC.

## Decision

**Committed (generic only).** `entry/CLAUDE.md`, the `spendee-entry` skill and a template
`entry/preferences.example.md`. The template shows the structure (default and cash wallets, card
wallets, words and shops to categories, payment sources and joint account, other defaults) with
placeholders and generic Czech words and shop names, but no wallet or category names of any
account. `entry/mapping.md` is removed. No committed file in `entry/` contains wallet names,
category names, emails or ids of an account.

**Local (account-specific).** `entry/preferences.md`, gitignored. The skill reads it from disk at
the start of every entry session, after the account check. It holds hints only: the live
`wallets` and `categories` output always wins, and a hint naming something that does not exist is
ignored and asked about.

**Editing rule.** Lightweight, by the owner's choice. The owner may edit the file at any time.
Claude may create or change it whenever the owner states a lasting preference or agrees to
Claude's offer to remember a choice (for example after the owner corrects a category), and then
says in one line what it changed. No separate approval per change. Claude does not record one-off
choices as preferences without the owner's word. The strict rules stay where they protect the
account and the money: `entry/CLAUDE.local.md` stays owner-only (ADR-0012), Claude never creates
or edits it, also not during the setup, and every Spendee write still needs the preview and an
explicit yes (ADR-0006).

**Guided setup** (in the skill):

1. Trigger: the preferences file is missing (Claude offers the setup, the owner may skip it and
   enter transactions without preferences), or the owner asks for it.
2. Read the account with read-only commands only: `whoami`, `wallets`, `categories`. No dry run,
   no write, no `login` or `logout`. The account check is not needed to read, but the account line
   is shown so the owner knows which account the preferences describe.
3. Ask in one or two short messages: the default wallet, the cash wallet, card wallets (and which
   card goes to which wallet), the joint account if any, and whether to fill the word and shop
   rules from the template's generic groups mapped to this account's categories. Offer the mapping
   Claude proposes; the owner corrects it.
4. Write the file and show its content in short, so the owner can correct anything ("změň…").
   The file records the account email it was set up for, so a later session on another account
   notices the mismatch and warns before using the hints.

## Consequences

- The repository stays free of account data; a new user gets a template and a setup instead of the
  owner's hints.
- Preferences grow from the chat ("zapamatuj si…") without a text editor and without approvals;
  each change is reported in one line.
- Two local files in `entry/` with different rules: `CLAUDE.local.md` (owner only, account lock)
  and `preferences.md` (owner, or Claude when the owner states a preference). The docs and the skill name both rules.
- One more Read at the start of each entry session.
- When TREK-86 adds the payment source registry, the payment source section of the preferences
  moves to the registry; the template and the skill change then.
- After the merge, the owner runs the setup on the real account in an entry session (TREK-95).
