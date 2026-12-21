# Czech tax rules for gains on shares and ETFs (research)

- **Trekker**: TREK-105 (epic EPIC-11, Investments). Input for TREK-104 (realised gains report).
- **Date**: 2026-12-21. Every source below was checked on this date unless a different date is given.
- **Status**: Findings only. Nothing here is a decision record; TREK-104 records the owner's
  choices in an ADR.

> **Not tax advice.** This is background research for a personal bookkeeping tool. It may be
> incomplete or wrong, and the law changes. The owner verifies every conclusion with a tax adviser
> before relying on it. The tool computes figures; it does not decide how to file.

## Scope

A Czech tax resident individual (fyzická osoba, daňový rezident ČR) buys and sells listed shares
and ETFs through a foreign broker (Trading 212), in foreign currencies (USD, EUR, GBP), without a
trade licence and without holding the securities in business assets. Tax years 2025 and 2026.
Dividends get a short summary only.

## Sources

Primary sources (P) and secondary sources (S). Secondary sources are used only to explain or to
locate a primary reference.

| Id | Source | Kind |
|---|---|---|
| P1 | Zákon č. 586/1992 Sb., o daních z příjmů (ZDP), wording valid 2026-08-01 to 2026-12-31 (verze 157), consolidated at <https://www.zakonyprolidi.cz/cs/1992-586> | P (consolidation of the official text) |
| P2 | ZDP, wording valid from 2027-01-01 (verze 158), <https://www.zakonyprolidi.cz/cs/1992-586/zneni-20270101> | P |
| P3 | Finanční správa, consolidated ZDP after the konsolidační balíček (zákon č. 349/2023 Sb.), <https://financnisprava.gov.cz/assets/cs/prilohy/d-zakony/Spojena_verze_ZDP-konsolidacni_balicek.pdf> (the 2025 wording of § 4 odst. 3) | P |
| P4 | Pokyn GFŘ-D-59 on the interpretation of ZDP, č.j. 75325/22/7100-10111-702407, <https://financnisprava.gov.cz/assets/cs/prilohy/d-sprava-dani-a-poplatku/Pokyn_GFR-D-59.pdf>. It still uses the pre-2024 letters: its § 4 odst. 1 písm. w) is now t), its x) is now u). | P (GFŘ guidance) |
| P5 | Pokyn GFŘ-D-66 (uniform exchange rates for 2024), <https://financnisprava.gov.cz/assets/cs/prilohy/d-sprava-dani-a-poplatku/Pokyn_GFR-D-66.pdf> | P |
| P6 | Pokyn GFŘ-D-75 (uniform exchange rates for 2025), signed 2026-01-07, <https://financnisprava.gov.cz/assets/cs/prilohy/d-sprava-dani-a-poplatku/Pokyn_GFR_D-75_podpis.pdf> | P |
| P7 | GFŘ press release "Daňové novinky pro rok 2026", 2026-01-05, <https://financnisprava.gov.cz/cs/financni-sprava/media-a-verejnost/tiskove-zpravy-gfr/tiskove-zpravy-2026/danove-novinky-pro-rok-2026> | P |
| P8 | MF press release on the taxation of sales of company shares and securities, 2025-09-10, <https://mf.gov.cz/cs/ministerstvo/media/tiskove-zpravy/2025/zmeny-v-daneni-prodeje-podilu-ve-firmach-a-akcii-a-61234> | P |
| P9 | Finanční správa, "Oznámení o osvobozených příjmech", <https://financnisprava.gov.cz/cs/dane/dane/dan-z-prijmu/fyzicke-osoby/oznameni-o-osvobozenych-prijmech> | P |
| P10 | Zákon č. 280/2009 Sb., daňový řád (DŘ), wording from 2026-01-01, <https://www.zakonyprolidi.cz/cs/2009-280> | P |
| P11 | Tax return form 25 5405 for 2025, příloha č. 2 (25 5405/P2 vzor 21), příloha č. 4 (P4 vzor 12) and the instructions 25 5405/1 vzor 33, <https://financnisprava.gov.cz/assets/tiskopisy/5405-P2_21.pdf>, `.../5405-P4_12.pdf`, `.../5405-1_33.pdf` | P |
| P12 | GFŘ press release on the 2025 return deadlines, 2026-03-24, `.../tiskove-zpravy-2026/dan-z-prijmu-za-rok-2025-tyden-do-konce-lhuty` on financnisprava.gov.cz | P |
| P13 | Koordinační výbor KDP ČR, record 558/29.01.20 (558B), minutes <https://financnisprava.gov.cz/assets/cs/prilohy/d-prispevky-kv-kdp/ZAPIS_KV_KDP-06_2020.docx> | P (official coordination record, not binding law) |
| P14 | Koordinační výbor KDP ČR, record 310/08.09.10, hosted at <https://www.danovykonzultant.cz/koordinacni-vybory/danovy-rezim-prijmu-plynoucich-ceskemu-danovemu-nerezidentovi-z-prevodu-cennych-papiru-vydanych-obchodnimi-spolecnostmi-se-sidlem-v-cr> | P (record) on a secondary host |
| P15 | Zákon č. 89/2012 Sb., občanský zákoník (OZ), § 605, <https://www.zakonyprolidi.cz/cs/2012-89> | P |
| P16 | GFŘ press release "Vyplňujete daňové přiznání za rok 2025?", 2026-02-24, <https://financnisprava.gov.cz/cs/financni-sprava/media-a-verejnost/tiskove-zpravy-gfr/tiskove-zpravy-2026/vyplnujete-danove-priznani-za-rok-2025> | P |
| S1 | NSS judgment 2 Afs 4/2019-35 of 2019-12-19 (with ÚS IV. ÚS 563/20), as summarised at <https://www.dauc.cz/clanky/7682/revoluce-ve-zpusobu-prepoctu-cizomenovych-vydaju-vynalozenych-v-jinem-zdanovacim-obdobi>. The judgment itself was not opened. | S (summary of a primary ruling) |
| S2 | Tax adviser and investor articles (taxero.cz, fisco.cz, dauc.cz, akcie.cz, svetinvestora.cz, forvismazars.com, money.cz, investnews.cz) | S |

**Lettering trap.** The konsolidační balíček (349/2023 Sb., from 2024-01-01) renumbered § 4
odst. 1. The securities exemptions are now **písm. t)** (100 000 Kč value test) and **písm. u)**
(3-year time test). Pokyn D-59 and many articles still use the old letters w) and x). In the
current text, w) and x) cover unrelated income.

## 1. Income category: § 10 or § 7

- A sale of securities by an individual is other income (ostatní příjmy) under **§ 10 odst. 1
  písm. b) bod 2 ZDP**: "příjmy z úplatného převodu … 2. cenného papíru". § 10 applies only where
  the income is not income under §§ 6 to 9. [P1]
- It becomes business income (příjmy ze samostatné činnosti) under **§ 7 odst. 1** only for income
  from a trade (živnost) or other business that needs a licence (podnikatelské oprávnění). Without
  a licence, private trading stays under § 10 on the text of the statute. [P1]
- **Not found**: any NSS ruling or Finanční správa statement on when frequent trading on one's own
  account becomes a business. Do not assume a threshold.
- Securities in **business assets** (obchodní majetek, § 4 odst. 4: assets that were or are
  accounted for or recorded in tax records) lose both exemptions until 3 years after the business
  activity ended (§ 4 odst. 1 písm. t) and u)). Out of scope for the owner. [P1]

## 2. Exemptions

### 2.1 Time test, § 4 odst. 1 písm. u)

- Text: "příjem z úplatného převodu cenného papíru, přesáhne-li doba mezi nabytím a úplatným
  převodem tohoto cenného papíru při jeho úplatném převodu dobu 3 let". [P1]
- **Length**: 3 years, per security (in practice per lot). Unchanged in 2025 and 2026. [P1, P3]
- **Exclusions**: securities in business assets (see § 1 above), income from capital assets,
  forward transfers agreed within the 3 years, securities from a qualified employee option (§ 6a).
  [P1]
- **Acquisition day** (den nabytí) for book-entry securities (zaknihované cenné papíry): Pokyn
  D-59, at § 4 odst. 1, says it is "den zápisu tohoto cenného papíru na majetkový účet", the day
  the security is credited to the owner's account. That is the **settlement day**, not the trade
  day. [P4] The disposal day is not defined there. Whether the transfer happens at trade or at
  settlement for the end of the period: **not confirmed** by any primary source. A dauc.cz Q&A of
  2026-11-30 on trade vs settlement date is paywalled; its answer is unknown.
- **Counting**: ZDP has no counting rule. OZ § 605 odst. 2: a period in years ends on the day
  whose number matches the day of the starting event. [P15] DŘ § 33 is similar but governs
  procedural deadlines (lhůty), and no source confirms it governs the "doba" in § 4. Because the
  statute requires the period to **exceed** ("přesáhne") 3 years, a sale on the third anniversary
  of the acquisition day is not exempt; the first exempt day is the day after. This is a reading
  of the statute text; secondary sources agree and advise a few days' buffer for settlement. [S2]
- **Corporate actions**: the test is not interrupted when the issuer exchanges a share for another
  share of the same total nominal value, nor by share exchanges, mergers and divisions meeting
  §§ 23b and 23c, nor by fund mergers. [P1] See section 7 for the gaps.

### 2.2 Value test (yearly gross-proceeds limit), § 4 odst. 1 písm. t)

- Text: "příjmy z úplatného převodu cenných papírů, pokud jejich úhrn u poplatníka nepřesáhne ve
  zdaňovacím období částku 100000 Kč". [P1]
- **Amount**: 100 000 Kč per tax year (calendar year), unchanged in 2025 and 2026; GFŘ confirms the
  value test was kept for 2026. [P1, P7]
- **What counts**: the gross proceeds (úhrn příjmů, the sale price), not the gain. [P1]
- **All or nothing**: the condition is "nepřesáhne". If the proceeds exceed 100 000 Kč, nothing is
  exempt under písm. t), not just the excess. Pokyn D-59 states the all-or-nothing reading
  explicitly only for a different 100 000 Kč limit (majetkový prospěch); for písm. t) it follows
  from the same wording. [P1, P4]
- **Interaction with the time test**: D-59 says the two grounds "nelze kombinovat" and that under
  the value test the acquisition moment is not considered. [P4]
- **Open question: do time-test-exempt proceeds count towards the 100 000 Kč?** The statute counts
  "příjmy z úplatného převodu cenných papírů" without qualification. D-59 does not answer it for
  the current rule. Its bod 20 (at § 4) describes the 2014 rule: "V případě, že uvedený časový test
  není splněn, jsou od daně z příjmu osvobozeny pouze příjmy z prodeje cenných papírů, pokud jejich
  úhrn ve zdaňovacím období u poplatníka nepřesáhne částku 100 000 Kč" (then under § 10 odst. 3
  písm. c)). That hints that only proceeds not exempt by the time test were counted, but it
  concerns the old provision. [P4] Secondary sources differ. **Not resolved**; the report should show both totals (see section 12).
- 100 000 Kč is also used by § 4 odst. 1 písm. t) for payouts on podílové listy when a fund is
  dissolved. [P1]

### 2.3 Changes in 2025 and 2026

**Tax year 2025: 40 000 000 Kč cap on time-test-exempt income.**

- Zákon č. 349/2023 Sb. (konsolidační balíček), as deferred to 2025-01-01, inserted § 4 odst. 3:
  "Pokud úhrn všech příjmů osvobozených podle odstavce 1 písm. q) a příjmů z úplatného převodu
  cenného papíru osvobozených podle odstavce 1 písm. u) přesahuje 40 000 000 Kč ve zdaňovacím
  období, …" the exempt income "není osvobozen v poměrné části". [P3]
- It covers gross income exempt under the time test for securities (u) and for company shares
  (podíly, q), per taxpayer per tax year. It does not touch the value test (t). [P3]
- The non-exempt part is taxed under § 10, and expenses reduce it only in proportion (§ 10 odst. 4,
  second sentence: "výdaje … snižují příjem jen v části odpovídající poměru, v jakém tento příjem
  není od daně osvobozen"). [P1]
- Secondary sources say a holding acquired before 2025 could use its value at 2024-12-31 as the
  expense for the taxable part. [S2] Not checked against the primary text.
- Crypto-assets (písm. zk) were added to the cap during 2025: "Od 14. února 2025 se do tohoto
  limitu započítává rovněž osvobozený příjem z prodeje kryptoaktiv." [P16] The same page confirms
  the 40 mil. Kč cap for securities and company shares from 2025-01-01, with the excess taxable.

**Tax year 2026: cap removed for securities and company shares.**

- Zákon č. 360/2025 Sb. (the act accompanying the law on the single monthly employer report),
  effective 2026-01-01, rewrote § 4 odst. 3 so that it covers only crypto-assets: "Pokud úhrn všech
  příjmů z úplatného převodu kryptoaktiva osvobozených podle odstavce 1 písm. zk) přesahuje
  40000000 Kč …". [P1, P7, P8]
- Its transitional provision (čl. VII bod 1) keeps the old wording for tax periods that began
  before it took effect, so **2025 stays capped and 2026 is not**. [P1]
- The holding periods did not change (3 years for securities, 5 years for podíly). [P1, P3]
- A secondary source (crowe.com) describes the 2026 change as partial; this conflicts with the
  statute text, MF and GFŘ, which all show q) and u) removed from the cap. The primary sources win.
- **2027**: no adopted change to the securities exemptions was found. P2 (wording from 2027-01-01)
  raises the § 38g filing thresholds (section 11), not the exemptions.

**Reporting duty for exempt income, § 38v and § 38w (not changed for 2025 or 2026).**

- Duty: an individual who receives an exempt income "vyšší než 5000000 Kč" must notify the tax
  office by the end of the tax return deadline for that year. [P1 § 38v odst. 1]
- The limit is assessed for **each income separately**, not as a yearly total ("Limit se posuzuje
  u každého příjmu zvlášť"); instalments are assessed separately unless the split is artificial.
  [P9] Whether one sell order, one fill or one settlement is "one income" for a broker sale is not
  addressed: **not confirmed**.
- Content: the amount, the circumstances of acquisition and the date (§ 38v odst. 2). Exempt from
  the duty: income the authority can see in public registers (§ 38v odst. 3). [P1]
- Form: no mandatory form; MF publishes an optional template "Oznámení o osvobozených příjmech
  podle § 38v ZDP". Filed on paper or electronically (data box, qualified signature, identity
  login, daňová informační schránka). Deadlines follow the return: 3 months, 4 months when the
  return is filed electronically, 6 months with a tax adviser. [P9]
- Penalty (§ 38w odst. 1): 0.1 % of the unreported income if the duty is fulfilled late without a
  request, 10 % if fulfilled within the substitute deadline after a request, 15 % if not fulfilled
  even then. It can be waived for justifiable reasons. [P1, P9]

## 3. Cost basis and expenses

- **Base**: income reduced by "výdaje prokazatelně vynaložené na jeho dosažení" (§ 10 odst. 4).
  [P1]
- **Expense for a sale** (§ 10 odst. 5): "cena, za kterou poplatník věc prokazatelně nabyl". For
  securities: "lze kromě nabývací ceny akcie … a pořizovací ceny ostatních cenných papírů uplatnit
  i výdaje související s uskutečněním úplatného převodu a platby za obchodování na trhu s cennými
  papíry při pořízení cenných papírů". [P1]
- So the statute allows two kinds of fee:
  - on the **purchase**: payments for trading on the securities market (platby za obchodování);
  - on the **sale**: expenses connected with carrying out the transfer.
- **Specific fees.** No primary source names them. The mapping below reads the statute text; it is
  not confirmed by GFŘ, KV KDP or a court:

  | Trading 212 charge | Leg | Reading of § 10 odst. 5 |
  |---|---|---|
  | `COMMISSION_TURNOVER` (commission) | buy / sell | Purchase: platba za obchodování. Sale: výdaj související s převodem. Likely deductible. |
  | `STAMP_DUTY` (UK SDRT, buys) | buy | Payment connected with the purchase on the market. Likely deductible, not confirmed. |
  | `FRENCH_TRANSACTION_TAX` (buys) | buy | Same as stamp duty. Not confirmed. |
  | `FINRA_FEE` / SEC fee (sells) | sell | Expense connected with the transfer. Likely deductible, not confirmed. |
  | `CURRENCY_CONVERSION_FEE` (FX fee) | buy / sell | **Unclear.** It is a cost of exchanging money, arguably not a payment for trading. No source found. |

- **Proof**: only prices and fees the taxpayer can prove count (§ 10 odst. 5 "prokazatelně"; burden
  of proof in section 11). [P1, P10]

## 4. Lot matching

- **ZDP prescribes no method** for § 10 income. Neither "FIFO" nor "vážený aritmetický průměr"
  appears in the ZDP text. [P1]
- The FIFO and weighted-average methods for securities of the same kind come from accounting law
  (zákon o účetnictví § 25 odst. 4) and bind accounting entities and business assets. [P14]
- **Official positions conflict:**
  - KV KDP 310/08.09.10 (a non-resident selling shares of Czech companies): the disagreement
    (rozpor) was **not** about lot matching. It concerned the presenter's proposal that the full
    acquisition price be deductible under § 24 odst. 7 "bez jakéhokoliv omezení"; MF rejected that
    (the deduction is limited to the proceeds, § 24 odst. 2 písm. w)). In passing, MF said that for
    foreign accounting entities "lze tudíž použít obdobné metody, jaké připouští zákon o
    účetnictví" (§ 25 odst. 4 ZoÚ), i.e. FIFO or average by analogy. The record does not show MF
    explicitly accepting the presenter's choice of method, and the context is § 24 (business
    income of an accounting entity), not § 10. [P14]
  - KV KDP 558/29.01.20 (558B) (an individual selling a gradually acquired s.r.o. share, partly
    exempt): GFŘ stated "Aplikace účetních metod je v případě příjmu podle § 10 nepřijatelná" and
    allowed only a proportional allocation by acquisition price. Conclusion: partial agreement.
    [P13] It concerns one company share (podíl), not identical listed securities. Whether GFŘ
    would reject FIFO or average for listed shares is **not confirmed**. It is the most recent
    official signal against accounting methods under § 10.
- **Practice (secondary only)**: articles say FIFO or weighted average is used and accepted; some
  say the taxpayer may choose; several note that the average method does not fit the time test,
  which is applied per security, while FIFO does. [S2]
- **Not found**: a rule that the chosen method must be applied consistently across years or across
  brokers; whether specific identification is allowed; any NSS ruling on lot matching. Consistency
  is the safe practice because the burden of proof (section 11) is on the taxpayer, but it is not a
  written rule.
- **Partial sale**: no specific rule. The cost of the units sold follows the method; with FIFO the
  remainder of a partly sold lot keeps its acquisition day and its share of cost and fees.

## 5. Currency conversion to CZK

- **§ 38 odst. 1 písm. b)** (a person who does not keep accounts) converts by: "1. kurzem pro
  přepočet daně pro den vzniku příjmu, výdaje nebo jiné položky pro výpočet daně, nebo 2. jednotným
  kurzem." [P1] Rewritten by the konsolidační balíček from 2024-01-01. [P3]
- **§ 38 odst. 5**: the conversion rate is the ČNB foreign exchange market rate (kurz devizového
  trhu). § 38 odst. 6 covers currencies ČNB does not fix. [P1]
- **§ 38 odst. 7**: the uniform rate (jednotný kurz) is the average of the ČNB rates for the last
  day of each started calendar month of the tax period. "V rámci zdaňovacího období … nelze použít
  kurz pro přepočet daně a jednotný kurz současně." [P1] The statute defines the rate; GFŘ
  publishes the computed values in a pokyn after the year ends.
- **Consequences:**
  - One method for **all** items (income and expenses) in a tax year. Income and expenses of the
    same year cannot use different methods. [P1]
  - Daily method: the rate for the day the income arises (the sale) and the day the expense arises
    (the purchase). Whether that day is the trade day or the settlement/payment day is **not
    confirmed** by any primary source.
  - Buy in one year, sell in a later year: NSS 2 Afs 4/2019-35 held that § 38 lets the taxpayer
    choose the method, not the date; a 2011 USD purchase sold in 2012 had to be converted at the
    **2011** uniform rate, the rate of the period when the expense arose. [S1] That ruling applied
    the pre-2024 wording; the new "den vzniku … výdaje" wording reads consistently with it, but
    this is **not confirmed**. Also not confirmed: whether the method chosen for the sale year
    must match the method used in the purchase year (the bar on mixing reads per tax period).
- **Uniform rates published** (CZK per unit):

  | Tax year | Pokyn | EUR | USD | GBP |
  |---|---|---|---|---|
  | 2024 | GFŘ-D-66 (replaced D-65 to fix a typo) | 25.16 | 23.28 | 29.78 |
  | 2025 | GFŘ-D-75 | 24.66 | 21.84 | 28.80 |
  | 2026 | not yet published (normally January 2027) | | | |

  [P5, P6] TREK-104 should compute the uniform rate from ČNB data with the § 38 odst. 7 formula and
  compare it with the published pokyn once available.

## 6. Losses

- § 10 odst. 4, third sentence: "Jsou-li výdaje spojené s jednotlivým druhem příjmu uvedeným v
  odstavci 1 vyšší než příjem, k rozdílu se nepřihlíží." [P1]
- Pokyn D-59 (at § 10 odst. 4) reads "jednotlivý druh příjmu" at the level of the sale of
  securities ("Jednotlivým druhem příjmu se rozumí např. … příjem z prodeje cenných papírů"), each
  type assessed separately. [P4] The statute groups real estate, securities and other things under
  one letter (písm. b)); D-59 splits them. Follow D-59.
- **Consequences:**
  - Taxable gains and losses on securities sold in the same year **net against each other**.
  - A net loss on securities is ignored: it does not reduce other § 10 income (real estate, crypto,
    other things), other §§, or later years. No carry-forward (§ 34 losses apply to §§ 7 and 9).
    The form instructions give the example that a securities loss cannot offset a house sale. [P1,
    P11]
  - **Exempt sales are outside the netting.** A loss on a lot held more than 3 years, or on any sale
    in a year whose proceeds stay within 100 000 Kč, cannot reduce taxable gains. [P1]
  - Expenses are entered on the form "maximálně do výše příjmů" (příloha č. 2, row 208). [P11]

## 7. Corporate actions

The law covers EU/Czech restructurings; for US and other non-EU issuers there are gaps.

| Event | Finding | Status |
|---|---|---|
| Split / reverse split | Time test not interrupted for "výměně akcie emitentem za jinou akcii o celkové stejné jmenovité hodnotě" (§ 4 odst. 1 písm. u)). Keeping total cost and spreading it over the new count follows by reading; no explicit cost rule. US shares often have no nominal value, so whether the clause applies literally is open. | Partly confirmed [P1] |
| Merger, share exchange, division | New shares take over the cost of the old (§ 23b odst. 3, § 23c odst. 6) and the time test continues, **only** where the companies are Czech or EU tax residents (§ 23b odst. 6, § 23c). | Confirmed for EU; non-EU **gap** [P1] |
| Spin-off (shares received free) | General rule for things acquired free: cost is the value under the valuation act on the day of acquisition (§ 10 odst. 5). Whether the receipt is itself taxable (§ 8 dividend or § 10 free income), and how to split cost and acquisition date, is not settled; secondary sources disagree. | **Not confirmed** [P1, S2] |
| Cash in lieu of a fraction | No specific rule; by general principle a sale of the fraction under § 10 odst. 1 písm. b) bod 2. | Reading only |
| Trading 212 fractional shares | Trading 212 holds fractions for the client. Whether a fraction is a "cenný papír" for the exemptions is not confirmed; secondary practice treats fractional sales like whole-share sales. | **Not confirmed** |
| Return of capital | § 10 odst. 1 písm. g) covers "vrácení emisního ážia, příplatku mimo základní kapitál nebo těmto plněním obdobná plnění", with the acquisition price of the share as the expense (§ 10 odst. 6). How a US "return of capital" maps onto this is open. | **Not confirmed** [P1] |

## 8. ETFs versus shares

- No ETF-specific rule and no deemed-income rule for accumulating funds were found in ZDP. [P1]
- § 4 odst. 1 písm. u) names podílové listy explicitly (fund mergers do not interrupt the time
  test); písm. t) covers payouts on podílové listy at fund dissolution. [P1]
- Foreign ETFs (shares of SICAV/ICAV or fund units) are securities; secondary sources say the time
  test and value test apply to them like to shares. No primary Finanční správa statement on foreign
  ETFs was found. [S2]
- Distributions of a distributing ETF are capital income under § 8 odst. 1 písm. a) ("podíly na
  zisku obchodní korporace nebo podílového fondu"). An accumulating ETF pays nothing until sold.
  [P1]

**Result for TREK-104: treat ETFs exactly like shares.**

## 9. Dividends (short summary, out of scope)

- Capital income, § 8 odst. 1 písm. a). Foreign dividends enter the base without expenses
  (§ 8 odst. 4). [P1]
- Option: include all foreign dividends in a separate base taxed at 15 % (§ 8 odst. 8, § 16a),
  declared on příloha č. 4; all or nothing for the year. Foreign tax credit capped at 15 % on that
  schedule. Otherwise příloha č. 3 with the simple credit method (prostý zápočet, § 38f). [P1, P11]
- Foreign tax is proved by a certificate of the foreign tax authority, or "v odůvodněných
  případech" by the payer or depositary (§ 38f odst. 5). [P1]
- The CZ–US treaty limits withholding on portfolio dividends to 15 % (with form W-8BEN). Not
  checked against the treaty text.
- Dividends use the same § 38 conversion method as the rest of the year's items.

## 10. Exempt amounts not in the return

- Income exempt under the time test or the value test is not entered in the return; § 38g odst. 3
  excludes "příjmů od daně osvobozených" from the filing thresholds. [P1, P11]
- An exempt income above 5 000 000 Kč must instead be reported under § 38v (section 2.3).

## 11. Filing

- **Form**: 25 5405 (přiznání k dani z příjmů fyzických osob). § 10 income goes to **příloha č. 2,
  oddíl 2**, a table with columns for the type of income, income, expenses and the difference, then
  rows 207 (income), 208 (expenses, at most the income) and 209. [P11]
- **Type code** (druh příjmu) for securities: **D** ("prodej cenných papírů"). Other codes: A
  occasional activity, B real estate, C movable things, G free income. Column 5 marks foreign
  income with "z". [P11]
- **Deadlines** (DŘ § 136; weekend or holiday moves to the next working day, DŘ § 33 odst. 4):
  3 months after the year; 4 months when filed electronically; 6 months when filed by a tax
  adviser. [P10]
  - Tax year 2025: 2026-04-01 paper, 2026-05-04 electronic, 2026-07-01 with an adviser. [P12]
  - Tax year 2026 (computed from DŘ, not yet published): 2027-04-01, 2027-05-03 (1 May is a
    Saturday), 2027-07-01.
- **Duty to file** (§ 38g): for tax years up to 2026, a return is required when taxable income
  (excluding exempt income) exceeds 50 000 Kč; for an employee with a signed declaration
  (prohlášení), when other income under §§ 7 to 10 exceeds 20 000 Kč. These count § 10 gross
  income (proceeds), not gains. [P1] From 2027-01-01 the thresholds become 100 000 Kč and
  40 000 Kč (P2); a transitional provision keeps the old values for periods started earlier, so
  they apply from tax year 2027. Which amending act made the change was not confirmed.
- **Burden of proof** (DŘ § 92 odst. 3): "Daňový subjekt prokazuje všechny skutečnosti, které je
  povinen uvádět v daňovém tvrzení". The taxpayer proves the acquisition day (time test), the
  acquisition price and the fees. [P10]
- **Records**: the tax can be assessed within 3 years from the filing deadline, extended by 1 year
  or restarted by certain acts, at most 10 years (DŘ § 148). Lots can be many years older than the
  sale, so proof of purchase must be kept for the whole holding period plus that window. [P10]
- **Broker documents**: no primary rule names documents. Foreign-language documents are submitted
  in the original together with a Czech translation; the tax office may declare that it does not
  need the translation, or that it requires an officially certified translation (úředně ověřený
  překlad), also generally on its official notice board (DŘ § 76 odst. 2). [P10] Check the local
  tax office's requirement before filing.
  Whether Finanční správa accepts Trading 212 statements and trade confirmations as sufficient proof
  is **not confirmed**; keep the broker's own exports (annual statement, trade history CSV) next to
  any computed report.

## 12. Implications for TREK-104

These are the choices the law leaves open, with a recommendation. **The decisions are the
owner's**, to be recorded in the TREK-104 ADR after the owner's adviser has seen them.

### 12.1 Owner decisions

1. **Lot matching method.**
   - *FIFO*: works naturally with the per-security time test; widely used in practice; MF mentioned
     accounting-method analogies in passing for foreign accounting entities (KV 310). Weak point:
     GFŘ called accounting methods "nepřijatelná" for § 10 in KV 558B (a company share, not listed
     securities).
   - *Weighted average*: simpler totals; but it blurs acquisition days, so the time test needs an
     extra per-lot rule, and the same GFŘ objection applies.
   - *Specific identification*: closest to "the price at which this security was acquired"
     (§ 10 odst. 5), and lets a seller pick lots older than 3 years. But Trading 212 does not let
     the client choose lots at sale, so the choice would be made after the fact, which is hard to
     prove. No source confirms it is allowed.
   - **Recommendation: FIFO per instrument (ISIN) within the broker account, applied to all
     history and kept for all years.** Make the method a parameter so an adviser's answer can
     switch it, and show the average-cost result next to it for comparison.
2. **Scope of matching.** Per ISIN within the Trading 212 account (recommended), or per ISIN
   across all brokers (Degiro, Portu later). No rule found; per-account is easier to prove from one
   broker's records. Owner decision; revisit when other brokers are imported.
3. **CZK conversion method for the tax year.** Daily ČNB rate or uniform rate, one method for all
   items of the year (§ 38 odst. 7).
   - *Daily*: exact; needs a rate per day; the trade-day vs settlement-day question stays open.
   - *Uniform*: one rate per currency and year; known only after GFŘ publishes it (or computed from
     month-end rates); the purchase leg uses the uniform rate of the **purchase** year (NSS
     2 Afs 4/2019).
   - **Recommendation: compute both** and let the owner pick per tax year; default to the daily rate
     for the trade day, purchase leg at the purchase day's rate, sale leg at the sale day's rate.
4. **Exchange rate day.** Trade day (recommended default; the day the price and the expense are
   fixed) or settlement day. Owner decision, open in the law. This choice is separate from the
   time-test days in item 6.
5. **Fees in cost and proceeds.** Recommendation: commission, stamp duty and French FTT added to the
   purchase cost of the lot; commission and FINRA/SEC fees deducted as sale expenses; the
   currency conversion fee shown **separately** with a switch, default excluded until the adviser
   confirms. Fees of a buy are split across partial sales pro rata by quantity.
6. **Time-test days.** Recommendation:
   - **Acquisition day = settlement day**, as Pokyn D-59 places acquisition at the credit to the
     owner's account (section 2.1). Compute it as the trade day (Europe/Prague date) plus the
     market's settlement lag in business days: **T+1 for US trades** (since 2024-05-28; T+2
     before), **T+2 for EU and UK trades**. These lags are an **assumption to check**: the Trading
     212 API and CSV export do not contain a settlement date, and exchange holidays shift the real
     day. Keep the lag per market configurable.
   - **Sale day = trade day.** The law does not say whether the transfer happens at trade or at
     settlement; the earlier day is the cautious choice, because it can only make a sale taxable,
     never wrongly exempt.
   - A lot is exempt only if the sale day is **after** the third anniversary of the acquisition
     day. Using the trade day as the acquisition day would end the period 1 to 2 business days too
     early and could mark a sale exempt that the guidance does not allow.
   - Flag sales within a few business days of the boundary as "borderline, check settlement
     dates" instead of deciding them silently.
7. **100 000 Kč value test totals.** Recommendation: show (a) gross proceeds of all sales and
   (b) gross proceeds of sales not exempt by the time test, and say which one is under 100 000 Kč;
   the question is open in the sources, so the owner's adviser decides which counts.
8. **2025 cap.** For tax year 2025 only, show the gross time-test-exempt proceeds against
   40 000 000 Kč. Not needed from 2026.

### 12.2 Inputs the report needs

Per buy fill (lot): ISIN and ticker; instrument currency and account currency; quantity (fractions,
decimal text); price; fill time (UTC, converted to Europe/Prague for the date); itemised charges
with name, amount and currency (TREK-103 `trade_charges`); the broker FX rate if the account
currency differs; order id. Per sell fill: the same plus the broker's realised P/L for a sanity
check. Splits and other quantity changes (TREK-103 fill type). ČNB daily rates (api.cnb.cz) for
every trade day and every month-end, for every currency involved, cached; the published uniform
rates as a check. Current positions per ISIN (TREK-103) for the open-lot check. The tax year and
the owner's settings from 12.1, including the settlement lag per market (an assumption; the
Trading 212 data has no settlement date) and the exchange or market of each instrument so the lag
can be chosen. A business-day calendar for that market (at least weekends; exchange holidays
improve the estimate).

### 12.3 Report output

Per sale: matched lots (buy trade day, assumed settlement day, quantity, cost in instrument currency and CZK, rate used, fees by
type), proceeds in CZK, sale fees, gain, holding days, time-test flag (exempt, taxable,
borderline). Per year: gross proceeds (both totals of 12.1 item 7), taxable gains, taxable losses,
net taxable result (floored at zero for the return, with the ignored loss shown), exempt proceeds,
any single exempt income above 5 000 000 Kč (§ 38v reminder), the conversion method used. The
output should show the values that go into příloha č. 2 (code D, income, expenses) but must not
claim to fill the form.

### 12.4 Edge cases to test

- Sale (trade day) exactly on the third anniversary of the settlement day (taxable), the day
  after (exempt), and on the anniversary of the trade day but before that of the settlement day
  (taxable). 29 February acquisitions (anniversary in a non-leap year: OZ § 605 places it on the
  last day of February).
- Settlement lag: a US buy on a Friday settles on Monday (T+1); an EU/UK buy on a Thursday settles
  on Monday (T+2); a US buy before 2024-05-28 uses T+2.
- A fill late in the US session whose UTC date differs from the Prague date.
- Partial sale of one lot; a sale closing several lots; several partial sales of one lot over
  years.
- Fractional quantities (many decimals) with no rounding drift; a lot fully sold leaves exactly
  zero.
- Split and reverse split: count changes, total cost and acquisition day kept.
- Buy and sell in a currency different from the account currency (USD instrument, EUR account),
  with conversion fee on both legs.
- Buy in one year and sell in another under the uniform method: purchase leg at the purchase
  year's rate.
- Year with gross proceeds just below and just above 100 000 Kč; the same with some proceeds
  exempt by the time test (both totals).
- Net loss year: the result is floored at zero and the loss is not carried to the next year.
- Loss on an exempt lot does not reduce taxable gains.
- Missing ČNB rate on a weekend or holiday trade (ČNB publishes on working days; the rate valid
  for a non-working day is the last published one). Confirm this rule in TREK-104 against ČNB's
  own description before relying on it.
- A sale with no matching buy (history incomplete): the report must stop or flag, never assume
  zero cost.
- Open lots after matching equal current positions per ISIN.

### 12.5 Open questions for the owner's tax adviser

1. FIFO acceptable for § 10 sales of listed securities, given KV 558B?
2. Is the broker's currency conversion fee a deductible expense?
3. Trade day or settlement day for the time test end, and for the exchange rate?
4. Do time-test-exempt proceeds count towards the 100 000 Kč value test?
5. Treatment of spin-offs, non-EU mergers and return of capital, if any occur.
