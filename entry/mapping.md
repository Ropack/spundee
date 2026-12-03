# Wallet and category hints

Hints for the `spendee-entry` skill. The live `wallets` and `categories` output of the ledger
CLI always wins; if a hint names something that does not exist there, ignore the hint and ask.
The owner can edit this file; keep it short.

## Wallets

| When | Wallet |
|---|---|
| Cash payment ("hotově", "v hotovosti"), or no payment method said and only one writable wallet | The cash wallet (test account: `Peněženka`) |
| Card payment | Ask, unless the owner names the wallet |

## Words to categories (expense)

| Words | Category |
|---|---|
| potraviny, nákup v Albertu / Lidlu / Kauflandu / Billa / Penny, pekárna, zelenina | Groceries |
| oběd, večeře, restaurace, kavárna, káva, pivo, svačina, rozvoz jídla | Food & Drink |
| MHD, jízdenka, vlak, autobus, taxi, Bolt, Uber | Transport |
| benzín, nafta, tankování, myčka, servis, parkování, dálniční známka | Car |
| lékárna, léky, doktor, zubař | Healthcare |
| nájem, energie, elektřina, plyn, vybavení bytu, opravy doma | Home |
| telefon, internet, poplatek, bankovní poplatek | Bills & Fees |
| Netflix, Spotify, předplatné | Subscriptions |
| oblečení, boty, elektronika, e-shop | Shopping |
| kino, divadlo, koncert, hry | Entertainment |
| sport, posilovna, bazén, kroužek | Sport & Hobbies |
| kadeřník, kosmetika, drogerie | Beauty |
| dárek pro někoho | Gifts (expense) |
| dovolená, ubytování, letenka | Travel |
| kurz, škola, knihy na studium | Education |

## Words to categories (income)

| Words | Category |
|---|---|
| výplata, mzda | Salary |
| dostal jsem dárek / peníze od rodiny | Gifts (income) |
| vrátili mi, přeplatek, prodej věcí | Extra Income (ask if unsure) |
