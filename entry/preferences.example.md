# Entry preferences

<!--
Template for entry/preferences.md (gitignored, ADR-0015). It holds the preferences of one
Spendee account: default wallets, words and shops to categories, default labels (tags),
payment sources, other defaults. The `spendee-entry` skill fills it in with a guided setup ("nastav preference") and
updates it when you state a preference in the chat ("zapamatuj si ..."). You can edit it too.

Hints only: the live `wallets`, `categories` and `labels` output always wins. A hint that names a
wallet, category or label that does not exist is ignored and Claude asks instead.

This template is committed, so it must stay generic: no wallet, category or label names, emails
or ids of any account. Placeholders are in <angle brackets>.
-->

Set up for: `<email from whoami>`

## Wallets

| When | Wallet |
|---|---|
| Nothing said about the payment | `<default wallet>` |
| Cash ("hotově", "v hotovosti") | `<cash wallet>` |
| Card `<card nickname>` | `<wallet>` |
| ATM withdrawal ("vybral jsem z bankomatu"), money comes from | `<wallet>` |

An ATM withdrawal is recorded as a transfer from that wallet to the cash wallet.

## Payment sources and joint account

Nicknames only, never account or card numbers. Moves to the payment source registry once it
exists (TREK-86).

- `<nickname>`: `<what it is, which wallet, joint or not>`

## Words and shops to categories (expense)

| Words, shops, receipt items | Category |
|---|---|
| potraviny, nákup, Albert, Lidl, Kaufland, Billa, Penny, Tesco, pekárna, zelenina | `<groceries category>` |
| oběd, večeře, restaurace, kavárna, káva, pivo, svačina, rozvoz jídla | `<eating out category>` |
| MHD, jízdenka, vlak, autobus, taxi, Bolt, Uber | `<transport category>` |
| benzín, nafta, tankování, myčka, servis, parkování, dálniční známka | `<car category>` |
| lékárna, léky, doktor, zubař | `<health category>` |
| nájem, energie, elektřina, plyn, vybavení bytu, opravy doma | `<home category>` |
| telefon, internet, poplatek, bankovní poplatek | `<bills and fees category>` |
| Netflix, Spotify, předplatné | `<subscriptions category>` |
| oblečení, boty, elektronika, e-shop | `<shopping category>` |
| kino, divadlo, koncert, hry | `<entertainment category>` |
| sport, posilovna, bazén, kroužek | `<sport category>` |
| kadeřník, kosmetika, drogerie, dm, Rossmann | `<beauty and drugstore category>` |
| dárek pro někoho | `<gifts expense category>` |
| dovolená, ubytování, letenka | `<travel category>` |
| kurz, škola, knihy na studium | `<education category>` |

## Words to categories (income)

| Words | Category |
|---|---|
| výplata, mzda | `<salary category>` |
| dostal jsem dárek, peníze od rodiny | `<gifts income category>` |
| vrátili mi, přeplatek, prodej věcí | `<other income category>` (ask if unsure) |

## Default labels (tags)

Labels added without being named in the dictation. Spendee calls tags labels.

| Words, shops or wallet | Labels |
|---|---|
| `<words, shop or wallet>` | `<label>` |

## Other defaults

- `<for example: split receipts from the drugstore into groceries and drugstore>`
