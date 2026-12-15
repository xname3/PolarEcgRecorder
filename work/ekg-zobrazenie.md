# Ako zachovať tvar EKG z Polar H10

Technická analýza zobrazenia v ECG Event Recorder · 15. decembra 2026

**Odporúčanie pre živý náhľad je zatiaľ Stabilné, 5 s, ±2 mV.** Pri porovnávaní kriviek treba najskôr zafixovať čas aj mierku. Pre kontrolu udalosti by som pridal detail jedného úderu s okamžitým prepnutím na pôvodné vzorky. Pri exporte by som umožnil zvoliť pôvodný signál a osobitne označenú stabilizovanú verziu.

## Čo používateľ vidí dnes

[Polar udáva pre H10](https://github.com/polarofficial/polar-ble-sdk/blob/master/documentation/products/PolarH10.md) 130 vzoriek za sekundu v mikrovoltoch. Čas medzi vzorkami je približne 7,7 ms. Pôvodný signál v tomto texte znamená výstup dostupný cez SDK. Vnútorné spracovanie snímača z neho nedokážeme určiť.

| Režim | Čo počíta aplikácia | Dôsledok |
|---|---|---|
| Pôvodné | Zobrazuje platné hodnoty z H10 bez dodatočného filtra. | Zachováva aj pomalé posuny a rušenie. Pri posunutej krivke môže časť ležať mimo grafu. |
| Stabilné | Hornopriepustný Butterworthov filter druhého rádu s medznou frekvenciou 0,67 Hz, aplikovaný dopredu. | Tlmí kolísanie základnej línie. Môže zmeniť pomalšie časti priebehu po výraznej špičke. |
| Vyhladené | Po stabilizácii skladá predchádzajúcu, aktuálnu a nasledujúcu vzorku s váhami ¼, ½, ¼. | Potláča rýchle chvenie aj časť úzkych špičiek. Na začiatku a konci súvislého úseku zostáva stabilizovaná hodnota. |

Príjem a zápis vzoriek sú oddelené od zobrazenia. Prepínanie režimu nemení uložené napätie, čas ani údaje pre externú analýzu. Graf kreslí úsečky medzi meraniami podľa času. Chybnú vzorku, neplatný čas alebo rozostup nad 12 ms nepreklenuje. Pri prerušení vynuluje stav filtra. Tieto pravidlá by som zachoval.

Relevantný kód je v [PolarManager](../PolarEcgRecorder/Services/PolarManager.swift#L626), [ECGDisplayFilter](../PolarEcgRecorder/Services/ECGDisplayFilter.swift#L16), [ECGPlotModel](../PolarEcgRecorder/Models/ECGPlotModel.swift#L29) a [ECGPlotCanvas](../PolarEcgRecorder/Views/ECGPlotCanvas.swift#L112).

## Mierka môže obrátiť dojem z vyhladenia

Pri konštantnej výške grafu určuje rozsah veľkosť zobrazenia. Mierka nemení samotný signál. Špičky mimo zvoleného rozsahu sa odrežú na okraji kresliacej plochy. Aplikácia už ukazuje všeobecné upozornenie.

| Rozsah | Celá výška | Výška rozdielu 1 mV | Veľký dielik | Praktické použitie |
|---|---:|---:|---:|---|
| ±1 mV | 2 mV | 50 % | 0,5 mV | Drobné detaily pri nízkom signáli, pozor na orez špičiek |
| ±2 mV | 4 mV | 25 % | 0,5 mV | Stabilný východiskový pohľad |
| ±5 mV | 10 mV | 10 % | 1 mV | Veľké výkyvy, menšia čitateľnosť drobných vĺn |
| Auto | Premenlivá | Premenlivá | Podľa rozsahu | Rýchle prispôsobenie oknu, citlivé na ojedinelý výkyv |

Auto nájde najväčšiu absolútnu hodnotu, pridá 0,1 mV a zaokrúhli nahor na násobok 0,5 mV. Minimum je ±1 mV. Horná hranica nie je ±5 mV.

- [Živý graf](../PolarEcgRecorder/Views/LiveECGGraphView.swift#L65) pre Vyhladené používa maximum zo stabilizovaných vzoriek pred vyhladením. Rozsah rastie hneď, zmenšiť sa môže po aspoň 8 sekundách od poslednej zmeny mierky. Zmena režimu alebo časového okna ho prepočíta. Pri hľadaní maxima aj orezu sa testuje len začiatok okna. Keďže kreslenie beží s oneskorením 200 ms, výsledok môžu ovplyvniť aj body čakajúce na zobrazenie.
- [História](../PolarEcgRecorder/Views/RecordedECGView.swift#L97) používa maximum po vyhladení, bez časovej ochrany proti zmenám mierky. Pri posúvaní prstom sa preto vie meniť aj výška krivky.

**Príklad z H10, pokoj, 15.–20. sekunda.** Rozkmit medzi minimom a maximom v režime Stabilné je 2,790 mV. Pri Auto ±2 mV zaberá 69,8 % výšky grafu. Vyhladené má rozkmit 2,261 mV. História vyberie ±1,5 mV, takže kresba zaberá 75,4 % výšky. Rozkmit sa zmenšil o 19 %, ale krivka vyzerá vyššia. Pri spoločnej mierke ±2 mV zaberie vyhladená krivka 56,5 %.

**Návrh.** Použiť spoločný výpočet nad presným viditeľným intervalom vrátane začiatku a bez koncového bodu. Pri porovnaní režimov podržať rozsah aj polohu. Pri súčasnom zobrazení dvoch kriviek ponúknuť prispôsobenie obom. Počas posúvania v histórii uzamknúť mierku a prepočítať ju až po uvoľnení. Ponúknuť zámok aj pre automaticky zvolené medzihodnoty, najmä ±1,5 a ±2,5 mV. Pri prekročení pridať malé značky na príslušný okraj, skutočné maximum a akciu „Zobraziť všetko“. Upozornenie má mať vyhradené miesto, aby nemenilo výšku grafu.

Ak sa pri pohybe objaví jediný veľký výkyv, bežné údery sa v Auto stratia. Presne to ukazuje vzorka pri behu s automatickým rozsahom až ±28,5 mV. V prvej verzii by som ponúkol zámok a označenie prekročenia. Pri ďalšom vývoji možno skúsiť rozsah odvodený od typických maxím krátkych úsekov. Samotný percentil všetkých vzoriek môže skryť úzke špičky. Automatické odrezávanie výkyvov bez označenia by som nepoužil.

## Čo ukázali testy

### Tri verejné ukážky z H10

Použil som [anonymizované ukážky BYU PRISM](https://github.com/BYU-PRISM/h10-heart/blob/main/examples/README.md) od dvoch ľudí. Súbory boli `subject-a/rest.csv.gz`, `subject-a/sleep-7.csv.gz` a `subject-b/workout.csv.gz`. Úsek spánku pokrýva len záverečných 3,7 minúty súborov danej noci. Štatistiky sú opisom týchto troch súborov. Na odhad početnosti javov medzi používateľmi by bolo potrebných viac ľudí a meraní.

Pôvodné vzorky som previedol z mV na celé µV a časy na milisekundy od prvej vzorky. Kód aplikácie v Swifte spracoval súbory od začiatku bez prevzorkovania. Výstupy som rozdelil na úplné, neprekrývajúce sa päťsekundové okná. V stĺpcoch s rozsahom je počet okien, v ktorých by aspoň jedna stabilizovaná vzorka prekročila hranicu. Rozdiel Auto porovnáva okamžitý výpočet pred vyhladením a po ňom, bez oneskorenia prehrávania a osemdesekundového pravidla.

| Súbor | Počet okien | ±1 mV | ±2 mV | ±5 mV | Rozdiel Auto | Medián poklesu rozkmitu po vyhladení |
|---|---:|---:|---:|---:|---:|---:|
| Pokoj | 98 | 98 | 1 | 0 | 82 | 20,0 % |
| Záver spánku | 44 | 44 | 38 | 1 | 36 | 19,9 % |
| Beh | 415 | 415 | 16 | 7 | 327 | 22,1 % |

Spolu vyšiel odlišný rozsah v 445 z 557 okien. Toto číslo neudáva počet skokov mierky pozorovaných v telefóne. Pri pokojovom zázname sa jediné prekročenie ±2 mV vyskytlo 15 ms po štarte filtra. V úseku spánku by aj ±2,5 mV zobrazilo 43 zo 44 okien celé. Z toho vyplýva praktická hodnota uzamknutia medzistupňa.

### Kontrola na označených úderoch

V [MIT-BIH Arrhythmia Database 1.0.0, PhysioNet](https://physionet.org/content/mitdb/1.0.0/) som použil zvod MLII záznamov 100, 105, 119, 200 a 208. Z 360 Hz som ho prevzorkoval na 130 Hz cez `scipy.signal.resample_poly(x, 13, 36)` a zaokrúhlil na celé µV. Swift spracoval 1 173 615 vzoriek. Výstup stabilizácie a priemeru som nezávisle porovnal s výpočtom v SciPy.

Po vylúčení prvých a posledných dvoch sekúnd som okolo 12 360 anotácií typu N, V, A, F, S alebo Q meral rozdiel maximum mínus minimum v 21 vzorkách, približne ±77 ms okolo značky. Referenčnou hodnotou bol vždy rovnaký úsek v režime Stabilné. Táto metrika meria zmenu lokálneho rozkmitu pri ďalšom filtrovaní. Nevypovedá o správnosti diagnózy, presnosti detekcie úderov ani o vernosti stabilizácie voči elektrickému signálu na koži.

| Výsledok oproti Stabilné | Dnešné Vyhladené | Skúšobný FIR |
|---|---:|---:|
| Medián poklesu rozkmitu | 11,23 % | 1,88 % |
| Medián absolútnej relatívnej zmeny | 11,23 % | 2,15 % |
| 95. percentil absolútnej relatívnej zmeny | 23,86 % | 9,77 % |
| Nárast rozkmitu o viac než 5 % | 0 % | 0,32 % |

Hodnoty z H10 a MIT-BIH používajú rôzne časové okná a zdroje, preto ich nemožno priamo porovnávať. Výber piatich nahrávok slúži na technickú skúšku. Štatistiky nemožno preniesť na každé EKG.

### Čo získame miernejším filtrom

Dnešný trojbodový priemer má pri 130 Hz hranicu −3 dB približne 23,7 Hz. Samotný priemer zachová pri sínusovke 20 Hz približne 78 % amplitúdy, pri 30 Hz 56 % a pri 40 Hz len 32 %. To vysvetľuje zaoblenie ostrých špičiek. Výška skutočného úderu závisí od zmesi frekvencií.

Skúšobný filter som vytvoril cez `scipy.signal.firwin(11, 38, fs=130, window=("kaiser", 5.0))`. Hodnota 38 Hz je parameter návrhu. Hranica pri −3 dB vychádza na 32,9 Hz. Pri 20, 30 a 40 Hz zachová približne 99 %, 81 % a 42 % amplitúdy. V strede súvislého úseku potrebuje päť vzoriek na každej strane, teda asi 38,5 ms budúcich dát. Pri živej prevádzke treba overiť dostupnosť týchto vzoriek pri kolísaní dodávok cez Bluetooth. Existujúce oneskorenie grafu 200 ms samo osebe nič negarantuje.

V jednoduchej simulácii som pridal tri rušivé sínusové zložky 50, 37 a 23 Hz s amplitúdami 68, 33 a 14 µV. Smerodajná odchýlka pridaného rušenia klesla z 54,4 na 13,1 µV pri dnešnom vyhladení a na 16,4 µV pri návrhu. Miernejší filter ponechá viac tohto rušenia. Pri skokovej zmene môže vytvoriť prekmit približne 7,35 %. V skúške na MIT-BIH asi 19 % úderov mierne zväčšil. Na troch súboroch H10 klesol päťsekundový rozkmit v mediáne o 4,8 %, 4,9 % a 6,3 %. Návrh patrí do porovnávacích testov, zatiaľ by som ho automaticky nezapínal.

## Zobrazenie na iPhone

- **Dva pohľady.** Ponechať 5, 10 a 15 sekúnd na sledovanie rytmu. Ťuknutím otvoriť detail 1–2 s okolo konkrétneho miesta. Na šírke 360 bodov má úsek 100 ms pri 5, 10 a 15 sekundách šírku len 7,2, 3,6 a 2,4 bodu. Pri jednej sekunde je to 36 bodov. Detail využije existujúce merania, nepridá nové vzorky.
- **Orientácia v čase.** Umožniť zmraziť náhľad pri bežiacom zázname. Značka udalosti ostane na skutočnom čase aj pri zmene režimu. Čas a hodnotu v mV ukázať na najbližšej platnej vzorke. Nad výpadkom ponechať čas a stav „Bez vzorky“. V histórii posúvať časový údaj už počas gesta. Dnes sleduje potvrdenú pozíciu po pustení prsta. Oddeliť dočasné priblíženie histórie od uloženého nastavenia živého náhľadu.
- **Kresba.** Zachovať úsečky medzi vzorkami. Pri veľkom priblížení ponúknuť body merania, pri dlhom okne skontrolovať hrúbku čiary na displejoch 2× aj 3×. Značku udalosti kresliť pod krivkou so šípkou mimo nej. Ak bude potrebné znižovať počet bodov, zachovať extrémy aj ich poradie v každom stĺpci pixelov.
- **Mriežka.** Dnešný veľký dielik trvá 200 ms a drobný 40 ms, ak je dosť miesta. Osi sa nezávisle prispôsobujú obrazovke. Voliteľný pohľad „Ako na papieri“ zachová štvorcový pomer 200 ms × 0,5 mV. Dlhší záznam môže rozdeliť do riadkov. Fyzickú veľkosť v milimetroch na rôznych displejoch by som bez kalibrácie nesľuboval.
- **Kvalita signálu.** Rozlíšiť „Chýbajú dáta“, „Mimo rozsahu“ a „Silné rušenie“. Dnešná hranica absolútnej hodnoty nad 500 000 µV zachytáva extrémne chybné údaje. Percento označených vzoriek v [ECGAnalyzer](../PolarEcgRecorder/Services/ECGAnalyzer.swift#L115) preto nevypovedá o všetkom pohybovom rušení. Výzvu na kontrolu pásu zobraziť až po opakovanom potvrdení zlej kvality. Jedna vysoká špička nestačí. Klasifikátor najskôr overiť na záznamoch s označeným pohybom a kontaktom.

## História a PDF

[PDFReportGenerator](../PolarEcgRecorder/Services/PDFReportGenerator.swift#L167) kreslí pri tlači v skutočnej veľkosti 25 mm/s a 10 mm/mV. Obsahuje kalibračný impulz, popis filtra a upozornenie pri oreze nad ±7,5 mV. Vždy aplikuje vlastnú stabilizáciu 0,67 Hz, aj pri voľbe Pôvodné na obrazovke. [Čítanie výseku](../PolarEcgRecorder/Services/RecordingReportData.swift#L94) začína až na hranici požadovanej sekcie. Prvá platná vzorka sa tak pre filter stane nulovou referenciou. Filter pokračuje cez riadky tej istej sekcie.

**Hraničný test.** Na pokojovom H10 som nasimuloval začiatok výseku priamo na špičke v čase 16,037 s. Pri priebežnom filtrovaní mala 1,606 mV, po štarte filtra 0 mV. Po 100 ms zostával rozdiel 0,775 mV a po dvoch sekundách asi 0,005 mV. Pri bežnejšom začiatku výseku v 15. sekunde bol prvý rozdiel iba 0,048 mV. Ide o simuláciu výpočtu pri štarte sekcie, bez fyzickej tlače. Značka udalosti 30 sekúnd od začiatku úplného výseku nie je sama osebe takýmto okrajom.

1. Umožniť export pôvodného signálu, prípadne doplniť samostatne označenú stabilizovanú verziu. Uviesť režim a kalibráciu na každej strane s krivkou.
2. Ak existujú susedné súvislé dáta, začať spracovanie pred výsekom a orezať až hotovú krivku. Pri samostatnom klipe alebo výpadku označiť ovplyvnený okraj a sprístupniť pôvodný priebeh. Neprenášať stav cez medzeru.
3. Pre uložené záznamy otestovať obojsmernú stabilizáciu bez fázového posunu s rovnakým výpočtom v histórii aj v PDF. Pri dvoch priechodoch sa násobí frekvenčná odozva. Treba nanovo navrhnúť medznú frekvenciu, overiť prekmity a okraje krátkych úsekov. [Odporúčania AHA/ACCF/HRS](https://www.jacc.org/doi/full/10.1016/j.jacc.2007.01.024) upozorňujú na zmenu úseku ST pri nevhodnej filtrácii a odlišujú hranicu 0,67 Hz pri nulovom fázovom skreslení od bežného jednosmerného filtra. Ide o technický kontext pre diagnostické EKG. Tento rozbor nepotvrdzuje diagnostickú použiteľnosť H10.

## Inšpirácia z podobných aplikácií

| Produkt | Overiteľné správanie | Čo by som prevzal |
|---|---|---|
| Kardi Ai | [Živá krivka a tep, ručná značka v reporte](https://manual.kardi.ai/en/setting-up-and-using-kardiai/measuring-ecg-with-kardiai). [Český návod, strana 23](https://backend.drmax.cz/media/amasty/amfile/attach/wjCMlMePjZmXEQL3PPZley6eSunxKXEy.pdf#page=23) opisuje mierne oneskorený náhľad na kontrolu kvality a upozornenie na šum. | Jednoduchá výzva na kontrolu pásu pri pretrvávajúcom šume. Ponechať dostupný záznam aj značku udalosti. |
| Apple Watch | [Apple](https://support.apple.com/en-us/120278) opisuje 30-sekundové pokojové meranie, vyhodnotenie nízkej kvality pri ECG verzie 2 a zdieľanie PDF. | Pokyny ku kvalite merania a ľahko dostupný export. Pri hrudnom páse počítať aj s pohybom počas dlhého záznamu. |
| AliveCor Kardia | [Starší návod pre iOS, strana 9](https://alivecor.com/assets/old/previous-labeling/ios/08LB05.U.pdf#page=9) opisuje prepínateľný filter a možnosti rýchlosti papiera a zosilnenia v PDF pre odborníkov. | Oddeliť čitateľnosť náhľadu od kalibrácie výstupu a umožniť spätné porovnanie. |

[Nezávislá štúdia štyroch hodiniek vrátane Apple Watch Series 6](https://www.jacc.org/doi/full/10.1016/j.jacep.2023.03.004) namerala pri −3 dB dolnú hranicu v rozmedzí 0,51–0,87 Hz a hornú 30–45 Hz, spolu s potlačením 50/60 Hz. Pri troch zariadeniach zaznamenala pokles amplitúdy QRS. Intervaly patria skupine skúšaných modelov. Presné aktuálne koeficienty Apple ani Kardi Ai som vo verejných návodoch nenašiel. Na H10 by som plošne nezapínal ďalší filter 50/60 Hz bez dôkazu o konkrétnom rušení.

## Poradie implementácie a overenie

1. **Rovnaká mierka a označený orez.** Overiť hraničnú vzorku tesne pred koncom okna, bod presne na konci, mimoriadnu špičku, posúvanie histórie a zamknutie mierky. Pri porovnaní rovnakého okna majú byť súradnice rovnakej hodnoty identické.
2. **Detail udalosti a PDF.** Testovať začiatok uprostred špičky aj medzery, prvú a poslednú sekundu, hranicu hodinového súboru a viac udalostí. Pri rovnakom spracovaní porovnať čísla vzoriek v histórii a v podklade PDF. Overiť kalibráciu vytlačenej stránky pri 100 % veľkosti.
3. **Filtre a kvalita.** Porovnať šum, rozkmit, čas maxím, prekmity a zmenu pomalých častí na širšom súbore H10 v pokoji, pri dýchaní, chôdzi, behu, výpadku spojenia a zlom kontakte. Na zariadení preveriť plynulosť, latenciu a batériu. Pri falošných upozorneniach sprísniť podmienky alebo funkciu ponechať vypnutú.
4. **Nemennosť dát.** Pri všetkých zmenách porovnať pôvodné časy, napätia, príznaky chýb a čas stlačenia tlačidla. Prepínače zobrazenia nesmú ovplyvniť ukladanie, metriky ani export pôvodných vzoriek.
