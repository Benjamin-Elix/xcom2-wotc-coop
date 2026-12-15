# Design: XCOM 2 WotC Co-op

Co-op-mod for **XCOM 2: War of the Chosen** (UnrealScript, WotC SDK + X2WOTCCommunityHighlander).
Dette dokumentet er kilden til sannhet for designet. Alle tall som nevnes her skal ligge i
[`XComCoop/Config/XComCoop.ini`](XComCoop/Config/XComCoop.ini), ikke hardkodes.

---

## 1. Nettverk

- **Over Steam (P2P)**, hvem som helst av spillerne kan hoste. Ingen Steam-lobby (se fase 1).
- **Verten regner ut** odds og RNG. Klienten viser bare resultatet. Ett unntak (04.12.2026): terningkastet når
  klientens egen soldat hacker, kommer fra klientens hack-skjerm (se fase 5, «Hacking og plyndring»).
- Alt skjer **automatisk**, uten godkjenn-knapper.
- **Kampanjen synkes til begge** etter lagring og etter hvert oppdrag, slik at den andre kan hoste neste gang.
- **Modliste og versjon sjekkes ved tilkobling.** Avvik gir en tydelig feilmelding, ikke en halvveis synket kampanje.

## 2. Strategi / Geoscape

- **Avenger er felles.** Klikker én av spillerne for å flytte skipet, flyttes det hos begge.
- **Tiden går når en av spillerne skanner.** Den andre får varslene (hendelser, ferdig forskning osv.).

## 3. Avenger (menyer og basebygging)

- **Begge kan bruke alle menyer samtidig.** Endringer synkes som game state-deltaer.
- **Konflikter:**
  - Ressurser og rom: **først til mølla**.
  - Soldat som redigeres: **myk lås**. Den andre ser at soldaten er i bruk.
- **Optimistisk samtidighet** via objektversjoner. **Verten avgjør** ved konflikt.

## 4. Oppdrag (alene)

- **Hvem som helst kan starte et oppdrag alene.** Det kjøres på PC-en til den som startet det.
- Mens oppdraget pågår:
  - Geoscape-tiden er **fryst**.
  - Soldatene på oppdraget er **låst**.
  - Avenger kan fortsatt brukes (forskning, bygging, covert ops).
- **Ett oppdrag om gangen.**
- **Resultatet flettes additivt:** supplies, intel osv. *legges til* den felles kampanjen, de overskriver den ikke.

## 5. Taktisk co-op

- Starter spillerne oppdraget sammen (valgt på troppvalget av den som starter), **deles troppen likt**: 4 soldater gir 2 + 2.
  Ved oddetall får **den som startet** oppdraget den ekstra soldaten.
- **Troppen velges sammen** (bestemt 04.12.2026, fase 5 steg 6): oppstillingen på troppvalget deles på midten. Venstre
  side er vertens, høyre side klientens. Hver spiller velger soldatene og utstyret på sin side, og styrer de soldatene
  i oppdraget.
- **Hver spiller eier sine soldater.**
- **En soldats handling tar bare kameraet og kontrollen fra spilleren som styrer den** (bestemt 04.12.2026). Den
  andre spilleren ser soldaten flytte seg og skyte på kartet, men beholder kameraet sitt og styrer videre. Det
  fienden gjør, en pod som våkner og overwatch-skudd vises hos begge.
- **Hacking og plyndring hører til spilleren som eier soldaten** (bestemt 04.12.2026): hack-skjermen åpner bare hos
  den spilleren, som velger belønning. Vinduet som viser hva en soldat plukket opp, åpner bare hos eieren.
- **En soldat under fiendens tankekontroll** styres av ingen av spillerne til den er fri igjen. **En fiende XCOM tar
  kontroll over**, styres av spilleren som eier soldaten som tok den (bestemt 04.12.2026).
- **Felles XCOM-tur.** Turen slutter når alle soldater er ferdige, eller når begge har trykket *Avslutt tur*.
- **Handlinger behandles i den rekkefølgen de kommer inn** hos verten.
- **Oppdraget kjører alltid i vertens spill**, også når klienten valgte det og troppen (bestemt 02.12.2026, fase 5 steg 4).

## 6. Bli med underveis (join in progress)

- Den som blir med kommer inn som **forsterkning med 2 soldater via Skyranger etter 2 turer**.
- **GTS-kjøp, Rapid Deployment:**

  | Nivå | Effekt | Krav | Pris |
  |------|--------|------|------|
  | Rapid Deployment I  | +1 soldat | Sergeant | 75 supplies |
  | Rapid Deployment II | +1 soldat | Major    | 150 supplies |

- **Resistance Order «Hot Drop»:** −1 tur ventetid.
- **Avveininger:**
  - ADVENT får forsterkninger som **skalerer** med forsterkningen.
  - Det **koster intel/supplies** å bli med.
  - **Ingen ekstra belønning** for å bli med.
  - Maks antall soldater er **troppstørrelse + forsterkning**.
  - Bare **én gang per oppdrag**.
  - Ikke mulig **under evakuering**.

## 7. Standardvalg

- **Ved brudd** går soldatene til den andre spilleren, og den som falt ut kan koble til igjen.
- **Ingen Ironman i v1.**
- **Kampanjen kan spilles alene.**
- **Soldatene er felles** (begge kan bruke alle soldater i strategilaget).
- **Pinger** kommer senere.
- **Angrep på Avenger og siste oppdrag krever begge spillerne fra start.**
  Gjelder `MissionSource_AvengerDefense`, `MissionSource_ChosenAvengerAssault` og `MissionSource_Final`.
  Verten starter dem, og de spilles alltid sammen når den andre er med i kampanjen (fase 5 steg 4).

## 8. Åpne spørsmål

Disse tallene er ikke bestemt ennå. De har foreløpige verdier i `XComCoop.ini`, merket `FORSLAG`:

- Hva det koster å bli med underveis (intel/supplies).
- Hvordan ADVENT-forsterkningene skalerer (antall, timing).
- Hvor lenge en myk lås på en soldat varer uten aktivitet.
- Tidsgrenser for heartbeat, brudd og ny tilkobling.

---

## Plan

### Fase 0: Grunnlag og usikkerheter
- Installer SDK og Highlander. Sett opp repo-strukturen.
- Test de største usikkerhetene:
  1. **Egne data over Steam fra UnrealScript.** Reserveplan: hjelpeapp via `TcpLink`/lokal TCP.
  2. **Sende og laste hele `XComGameStateHistory`.**
  3. **Strategi og taktisk parallelt på to maskiner**, med fletting.
  4. **Gå inn i strategidelen fra en mottatt historikk**, uten lagring bak. Spillet gjør det bare for taktisk.
- Kartlegging av klassene og forslag til testene: [docs/KARTLEGGING-NETTVERK.md](docs/KARTLEGGING-NETTVERK.md).

### Fase 1: Lobby
Lobby, invitasjon, sjekk av mods og versjon.
- Sjekken (`XComCoop_CompatInfo`) sammenligner protokollversjon, byggversjon av moden, Highlander-versjon og
  listen over aktive moder og DLC. Byggversjonen er git-commit pluss byggetidspunkt og skrives av `build.ps1`
  ved hvert bygg. Den fanger opp at én spiller ikke har fått siste Workshop-oppdatering.
- Sjekken sammenligner bare commit-delen av byggversjonen, så to spillere kan bygge selv fra samme commit.
  Er minst ett av byggene laget med ucommittede endringer (`-dirty`), gir ulik byggversjon en advarsel.
- Avvik i spillets byggversjon gir bare en advarsel. `bRequireIdenticalModList=false` gjør avvik i modlisten om til advarsler.
- Flyten (`XComCoop_Session`, skjerm `XComCoop_UILobby`):
  1. Verten trykker CO-OP i pausemenyen på Avengeren. Det starter tjeneren (Steam sockets), som lytter på spillerens
     egen Steam-ID. Ingen Steam-lobby: en lobby starter en Steam-spillserver som tar over spillets Steam-tilkoblinger
     til spillet lukkes, og ID-en dens kan ikke leses fra skriptet. Spillets egen kode krasjer dessuten hos verten
     når et nytt medlem blir med i en lobby (begge funnet 22.11.2026, se
     [docs/KARTLEGGING-NETTVERK.md](docs/KARTLEGGING-NETTVERK.md)).
     Begge slår på Steams relé før tilkoblingen og av igjen etterpå (`XComCoop_Util.SetSteamRelay`). Spillet slår
     det av når Steam starter, og uten relé nådde ikke to vanlige hjemmenett hverandre.
  2. Verten inviterer en venn fra listen på skjermen. Invitasjonen er en Steam-chatmelding som begynner med
     `[XComCoop invite]`, og spillet til vennen gjør den om til et JOIN-spørsmål.
     **Virker ikke:** `SendMessageToFriend` åpner bare Steam-chatten i overlayet og sender ingenting (testet
     22.11.2026). Vennen må klikke på verten i hovedmenyen (punkt 3) inntil dette er avgjort.
  3. Vennen trykker JOIN, eller åpner CO-OP i hovedmenyen og klikker på verten i vennelisten. Spillet kobler rett
     til vertens Steam-ID.
  4. Begge sender `XComCoop_CompatInfo`. Svaret er «klar», eller en liste over hva som er feil.
  5. All spilltrafikk går gjennom `XComGameStateNetworkManager`.
- Invitasjoner tas bare imot i hovedmenyen i fase 1. Oppstart av spillet fra en Steam-invitasjon kommer i fase 7.
- Over IP i stedet for Steam: verten trykker USE IP på co-op-skjermen mens den venter, og vennen trykker JOIN BY IP i
  hovedmenyen og skriver vertens adresse. Det virker over et VPN som Hamachi (testet mellom to PC-er 27.11.2026), på et
  lokalnett og mellom to kopier av spillet på samme PC. Steam kobler ikke en konto til seg selv, så to kopier må gå
  over IP. Verten må slippe inn XCom2.exe på offentlige nettverk i Windows-brannmuren, for Hamachi regnes som offentlig.
  - Verten kan ikke tilby begge veier samtidig. Med `steamsockets` lager nettverksmanageren også en «RedirectNetDriver»
    som sender IP-tilkoblinger videre til Steam (sett i loggen 27.11.2026).
  - Spillet husker valget til verten og adressen vennen skrev sist (`XComCoop_Prefs`, en egen fil i My Games som
    moden ikke leverer, så en ny versjon nullstiller den ikke).
  - Konsollkommandoene `CoopHostLocal` og `CoopJoinLocal [adresse]` gjør det samme som knappene.
- Tilkoblingen over Steam må fortsatt testes mellom to PC-er med reléet på hos begge. Feiler den, peker skjermen
  til klienten på IP-veien, og loggen viser for hvert forsøk om Steam har en P2P-økt med verten.
  Bestemt 27.11.2026: Steam-veien tas til slutt. Til da går testene mellom to PC-er over IP (Hamachi).
- Et tilkoblingsforsøk som feiler, får spillet selv til å gå tilbake til hovedmenyen («Failed; returning to Entry»)
  og stopper modens timer for nye forsøk. Hovedmenyen sier nå fra til økten (`OnShellLoaded`), så CO-OP-skjermen viser
  hvorfor i stedet for å bli stående på «Connecting…».
- Godkjenningstest over Hamachi 27.–28.11.2026: alt i fase 1 er godkjent over IP. USE IP hos en vert som allerede ventet
  over Steam, svarte først ikke på tilkoblinger. Tjeneren ble stengt og startet igjen i samme øyeblikk. Nå startes den
  et halvt sekund senere (`ServerRestartDelaySeconds`, som etter at en spiller har gått), og det virket i testen.

### Fase 2: Strategisynk én vei
Verten sender, klienten speiler.
- Første steg: klienten får en kopi av kampanjen.
  1. Verten laster inn kampanjen, velger CO-OP i pausemenyen på Avengeren (rett før EXIT GAME) og inviterer.
  2. Når begge er koblet til og sjekket, trykker verten START CO-OP. `XComCoop_Session.StartCampaign` sender
     fingeravtrykket og så hele historikken med `SendHistory`.
  3. Klienten bekrefter med sitt fingeravtrykk, setter `bPerformingStandardLoad` og laster Avengeren som om den lastet
     en lagring (fase 0, test 4). Fremme sier den fra til verten, hvis forbindelsen fortsatt er oppe.
- Speiling: verten fanger opp hver ny tilstand (`RegisterOnNewGameStateDelegate`), venter `MirrorSendDelaySeconds`
  og sender kommandoen `XComCoopMirror` fulgt av `SendPartialHistory`. Én oppdatering om gangen; klienten svarer med
  historikkindeks og fingeravtrykk. Er avtrykket ulikt vertens, sendes hele kampanjen på nytt og klienten laster
  Avengeren igjen (høyst `MirrorMaxResyncs` ganger).
- Klienten ser bare på. Det den lager selv (rom besøkt, popup-er sett, tid på jordkloden) fjernes med
  `ObliterateGameStatesFromHistory` (fase 2, test 5): når `XComCoopMirror` kommer, og av en vakt hvert
  `MirrorGuardSeconds`. Etter hver oppdatering tegnes ressurslinjen på nytt.
- Bare verten kjører tiden. Klientens jordklode står stille gjennom Highlanders `PreventGeoscapeTick` (issue #425,
  `X2EventListener_XComCoop`): den tegner bare, og kjører verken tiden eller spillets egen logikk (romvesener, motstanden,
  spillbrettet med avsløringer og popup-er). Oppdateringen av spillbrettet like etter at jordkloden åpnes, hoppes også
  over. I tillegg holdes tempoet på stopp (`XGGeoscape.m_fTimeScale = PAUSED` hvert `ClientTimeFreezeSeconds`), så
  knappene viser at tiden står. Klokken på jordkloden går bare i minnet
  og lagres i historikken når tiden stopper (`XGGeoscape.Pause`). Verten sender derfor klokken selv, med tempoet
  (`XComCoopClock`, hvert `MirrorClockSeconds` når den har flyttet seg), og klienten viser den uten å endre historikken.
  Mellom to klokker går klokken hos klienten videre i vertens tempo, hvert bilde, høyst `ClientClockLeadSeconds` forbi
  den siste. Mens tiden går, hopper den aldri bakover på skjermen. Slik hakker ikke nedtellingene når verten scanner.
- Flyging: Avenger, Skyranger og UFO-er flytter seg ved å endre sine tilstandsobjekter direkte hvert bilde
  (`XComStrategyMap.UpdateMovers`), uten nye tilstander. Mens noe flyr, sender verten posisjon og retning med sin egen
  tid (`XComCoopMove`, hvert `MirrorMoverSeconds`). Klienten viser skipet `MoverInterpDelaySeconds` bak vertens nyeste
  posisjon, mellom to posisjoner den allerede har, og tegner det hvert bilde (`XComCoop_Timers.Tick`). Da gir ujevn
  ankomst over nettet ingen rykk. Kameraet følger Avenger eller Skyranger, slik `XGGeoscape.UpdateUI` gjør hos verten.
- Sonar-animasjonen når verten scanner, vises ikke hos klienten. Spillet viser den bare når jordkloden selv går i
  scantempo (`XGGeoscape.IsScanning`), og da ville tiden gått hos klienten også. Den kommer når klienten får kjøre tiden
  sammen med verten, i fase 3.
- Popup-er: de legges i en kø i XComHQ og fjernes i samme bilde som de vises, så speilingen fanger dem ikke. DLC-kroken
  `DisplayQueuedDynamicPopup` ser hver popup hos verten, og verten sender den (`XComCoopPopup`) etter oppdateringen den
  hører til, med sin egen historikkindeks. Klienten viser den når den oppdateringen er kommet og spillet sier at den
  passer (`IsPropertySetApplicableForDisplay`). Knappefunksjonen er
  en delegat og kan ikke sendes; klienten slår den opp på popup-navnet (`XComCoop_PopupCallbacks`, laget fra
  `BuildUIAlert`-kallene i Highlanders `XComHQPresentationLayer`). Knapper som viser noe virker hos klienten; knapper
  som endrer kampanjen angres til fase 3.
- Skjermer som kommer én gang: noen øyeblikk er skjermer spillet viser selv, ikke popup-er i køen. Det gjelder en
  fraksjon som møtes eller får mer innflytelse (`UIFactionPopup`), en Chosen som møtes (`UIChosenEncountered`) og
  klassefilmen (`UISoldierIntroCinematic`, for eksempel når en fraksjon møtes). Hos verten ser
  `XComCoop_UIScreenForwarder` dem, og de går i popup-køen med rutingnøkkelen `XComCoopScreen` (protokoll 5), så de
  venter på oppdateringen sin og kommer i samme rekkefølge som popup-ene. Klienten viser egne kopier som bare vises og
  lukkes (`XComCoop_UIFactionPopup`, `XComCoop_UIChosenEncountered`), og filmen uten tilbakekall. Verten har allerede
  sendt hendelsene skjermene sender, og popup-ene som følger dem, kommer som vanlige popup-er.
  `bClientShowsClassMovies=false` slår av filmen. Bygget 29.11.2026, ikke testet. Juksekommandoer til testen:
  `MeetAllFactions` (avsløringen kommer når verten åpner jordkloden) og `MeetChosen Chosen_Assassin`.
- Månedsskiftet: rådets popup («eAlert_CouncilComm») kom til klienten, og knappen åpnet spillets egne skjermer der. De
  nullstiller månedens data når de lukkes, og hver åpner den neste: rapporten, så Chosen, så Dark Events, så ordrene
  og oppdragene i det skjulte. Nå lukker knappen bare popupen hos klienten. Verten sender hver skjerm i rekken når den
  åpnes (`UIResistanceReport`, `UIResistanceReport_ChosenEvents` og `UIAdventOperations` i rapportmodus), og klienten
  viser egne kopier som bare lukkes (`XComCoop_UIResistanceReport` osv.). Avslører klienten et hemmelig Dark Event,
  går det som en forespørsel. Kommer klienten sent til en skjerm, kan månedens aktiviteter alt være nullstilt hos
  verten, og da står de tomme. Bygget 29.11.2026, ikke testet.
- Popup-er som verten sender, men som klientens eget spill også lager (`ClientHostOnlyAlerts`: nye ordrer og
  introduksjonen til ordrene), kom to ganger. De kom også på nytt hver gang klienten åpnet ordrene, for det som
  fjerner dem, angres hos klienten. Klienten merker vertens popup-er (`XComCoopFromHost`), og `XComCoop_UIAlertListener`
  lukker klientens egne av disse typene med en gang. Bygget 29.11.2026, ikke testet.
- Etter hver oppdatering tegnes også Avenger-oversikten (`UIFacilityGrid.UpdateData`) og rommenes rekvisitter
  (`XGBase.UpdateFacilityProps`) på nytt, og skjermen klienten ser på, høyst hvert `OpenScreenRefreshSeconds`:
  inventarskjermene (Research, Proving Ground, Black Market, Engineering, lager), `UIArmory.PopulateData`,
  `UIPersonnel.RefreshData`, `UIFacility.RealizeFacility` (rommene) og `UIResistance.UpdateData`.
  - Inventarskjermene leser HQ-en én gang, når de åpnes (`UIInventory.XComHQ`), og lager listene sine av den.
    `PopulateData` alene tegnet derfor den gamle lista (testet 29.11.2026: vertens lager viste ikke granaten klienten
    hadde laget, før det ble åpnet på nytt). `RefreshInventoryScreen` gir skjermen HQ-en slik den er nå og bygger lista
    på nytt: `GetItems` for Research, Proving Ground og klassevalget, salgslista for Black Market (dens `GetItems` endrer
    kampanjen og lukker skjermen når den er tom) og `PopulateGameData` for Engineering. Raden spilleren sto på, blir valgt
    igjen. Gjelder begge sider. Bygget 29.11.2026, ikke testet.
- Rommene: hvert rom på Avengeren er et eget kart. Spillet bytter kartet bare når Avengeren blir synlig og rommet er
  merket (`XGBase.SetAvengerVisibility`, `UpdateRoomMap`). Verten fjerner merket så snart den har byttet, så rommet kom
  som regel til klienten uten merke, og klienten beholdt det gamle kartet. Skjermene som hører til et rom, er en del av
  kartet: Proving Grounds prosjektliste vises inne i rommet (`UIBlueprint_ProvingGrounds`), så klienten fikk ikke opp
  noe å starte der (29.11.2026, etter vertens `GiveFacility`). `SyncRoomMaps` bytter nå hvert rom som ikke har kartet
  kampanjen sier (`XGBase.GetMapname`), slik `XGBase.QueueRoomSwap` gjør: etter hver oppdatering og fra vakten, mens
  Avengeren vises. Rom som fortsatt er merket, bytter spillet selv; et bytte til ville lastet samme kart to ganger.
  `bClientSyncsRoomMaps=false` slår det av. Bygget 29.11.2026, ikke testet. Mannskapet i rommene stilles ikke opp på
  nytt etter et bytte.
- Klienten har et merke øverst på Avenger-skjermen: «Watching … campaign».
- Speilingen gjelder strategi. Går verten på oppdrag (`OnPreMission`), får klienten beskjed, og verten lukker
  forbindelsen og tjeneren til den er tilbake (tilstanden `HostAway`). Sist ble verten stående på lasteskjermen med
  tjeneren oppe og klienten koblet til.
  - Klienten blir stående på Avengeren med kampanjen slik verten forlot den, og angrer fortsatt sine egne endringer.
  - Når verten er tilbake (`OnExitPostMissionSequence`, eller en lastet lagring), lytter den igjen på samme måte som før.
    Klienten trykker REJOIN, og verten sender hele kampanjen med resultatene av seg selv (`bResendOnRejoin`). Det gjør
    den også når en klient som hadde kampanjen, kobler til igjen etter et brudd.
  - Klienten må ta initiativet: et mislykket forsøk sender spillet til hovedmenyen, og hos verten ville det kostet
    Avengeren. Derfor prøver ikke klienten på nytt av seg selv.
  - Laster verten en annen lagring mens klienten ser på, sendes hele kampanjen på nytt som før.
  Klienten kan ikke åpne troppvalget, for et oppdrag hos klienten ville laste et nytt kart og ikke kunne angres. I fase 4
  leder klienten et oppdrag den har valgt og verten har godtatt; se fase 4.
- Testet 27.11.2026 mellom to PC-er over Hamachi. Kampanjen kom fram uendret, forbindelsen overlevde at klienten lastet
  Avengeren, og speilingen virket. Rettet etter testen (se [docs/KARTLEGGING-NETTVERK.md](docs/KARTLEGGING-NETTVERK.md)):
  - Klienten krasjet i `FinishLoadGame` hvis den hadde lastet en lagring tidligere i samme økt.
    `XComCoop_Util.PrepareStandardLoad` setter `LoadGameContentCacheIndex` til 0 før innlastingen. Det krever minst én
    lagring på PC-en; uten lagringer får klienten en tydelig melding i stedet for en krasj.
  - Rundt skjermen klienten ser på tegnes nå også det spillet ellers bare tegner når en skjerm får fokus
    (`UIStrategyScreenListener`): hendelseslisten, gjøremålsikonene, målene og snarveislinjen med listen som er åpen.
    På jordkloden også toppfeltet (dommedagsmåleren) og, når de har endret seg, oppdragene og Dark Events.
  - Når klienten angrer noe spilleren selv gjorde, viser den en melding nederst til venstre om at bare verten kan endre
    kampanjen ennå. Det gjelder tilstander som endret et objekt av klassene i `ClientActionClasses`
    (gjenstander og ressurser, prosjekter, bemanning, oppdrag i det skjulte, ordre). Hver angret tilstand logges med
    konteksten sin, så loggen viser hva klienten lager av seg selv.
  - Tegn som spillets skrift mangler, vises ikke som firkanter lenger. Stjerner og stjernelignende tegn blir `*`, andre
    symboler og emoji fjernes.
- Rettet etter testen 27.11.2026 kl. 21:
  - LEAVE hos klienten, eller et brudd mens den ser på, sender klienten til hovedmenyen. Før ble den stående i en kopi
    av vertens kampanje uten forbindelse. Ved brudd sier en dialog hvorfor.
  - Prosjektene spillet starter selv (`HeadquartersProjectHealSoldier`, `HeadquartersProjectRecoverWill`), er tatt ut
    av `ClientActionClasses`. De kunne gi meldingen uten at spilleren gjorde noe.
- Kjent, ikke rettet:
  - Tutorial-samtaler som verten ikke har sett ennå (for eksempel Tygan i laboratoriet), spilles på nytt hver gang
    klienten går inn, fordi angringen også fjerner at de er spilt. Det forsvinner i fase 3, når det klienten gjør, teller.
  - Et nytt POI viste 5 dager hos verten og 0 hos klienten. Årsaken ble funnet i godkjenningstesten (se under).
  - Verten ble stående på lasteskjermen da den tok et oppdrag med klienten koblet til (27.11.2026). Klienten trykket
    LEAVE uten at det hjalp. Årsaken er ikke bekreftet. Verten lukker nå forbindelsen før oppdraget (se over) og logger
    nettverksmodusen og tilkoblingene før og etter.
- Godkjenningstest over Hamachi 27.–28.11.2026 (resultatene ligger i testguiden):
  - Godkjent: kampanjen kommer fram, og Avengeren lastes uten krasj, også etter at klienten har lastet en lagring.
    Forskning, bygging, flyging, klokken, oppdragslisten og popup-ene følger med. LEAVE sender klienten til hovedmenyen.
    Kobler klienten til igjen etter et brudd, sender verten kampanjen av seg selv.
  - Oppdrag: oppdraget lastet hos verten begge ganger, uten å henge. Klienten ble likevel kastet til hovedmenyen i det
    verten dro. Spillets egen flerspillerkode tolker at verten lukker forbindelsen, som en nettverksfeil
    (`XComGameViewportClient.SetProgressMessage`, så `XComPlayerController.NotifyConnectionError`, som går tilbake til
    «MP main menu»). Rettet: mens klienten laster, ser på eller venter, ignorerer den spillets nettverksfeil
    (`GuardNetworkErrors`, `PlayerController.bIgnoreNetworkMessages`). Mislykkede tilkoblingsforsøk går fortsatt til
    hovedmenyen som før. Bygget 28.11.2026, ikke testet ennå.
  - Da den som bygger moden var vert, ble også verten kastet til hovedmenyen, ca. 25 s ut i oppdraget, etter at
    forbindelsen var lukket. Loggen viser det pausemenyens EXIT GAME gjør (`UIPauseMenu.Disconnect`): kommandoen
    `disconnect` alene, 3 s etter at spilleren fikk kontroll. Spillets vei for nettverksfeil skriver først «Can't destroy
    a null online session» og kobler fra nettverksmanageren, og det står ikke der. Trolig trykket verten EXIT GAME selv.
  - Klientens eget spill viste popup-er det lagde selv. «Resistance Faction Located» kom tilbake hver gang klienten lukket
    den, til vertens versjon kom. Årsak: klientens jordklode kjørte spillets egen logikk i enkeltbilder der tiden ikke
    sto stille. Spillet starter tiden igjen hver gang kartet får fokus, for eksempel når en popup lukkes, og oppdaterer
    spillbrettet like etter at jordkloden åpnes. Vertens kampanje sa at fraksjonen ventet på å bli avslørt, så
    avsløringen startet på nytt hver gang. Rettet (bygget 28.11.2026, ikke testet): klientens jordklode står helt stille
    (`PreventGeoscapeTick`, se over). Viser klientens eget spill likevel en popup, står det i loggen.
  - Avsløringen av en fraksjon (`BeginFactionRevealSequence`, til slutt skjermen `UIFactionPopup`) er en egen skjerm hos
    verten, ikke en popup i køen, så klienten ser den ikke (testet 29.11.2026). Ønsket: begge skal se den, for den kommer
    bare én gang i en kampanje, og to som spiller sammen for første gang, skal få den med seg begge to. Avsløringen av en
    Chosen (`UIChosenEncountered`) og klassefilmen er bygget på samme måte. Alle tre sendes nå (se «Skjermer som kommer
    én gang» over). Kameraturen på jordkloden og Centrals replikker før skjermen kommer ikke med.
  - Et nytt sted å undersøke viste igjen 0 dager hos klienten. Popupen kom fra verten, men klienten viste den før
    oppdateringen med det nye stedet var kommet fram: popupen er en kort kommando og kom forbi den store oppdateringen
    (logg 28.11.2026 kl. 01:13). Rettet (bygget, ikke testet): popup-ene har med vertens historikkindeks, og klienten venter
    til den oppdateringen er kommet (protokoll 4). Klokken på 1. mars var riktig: kampanjen var ikke kommet lenger.
  - Velger klienten selv et sted å fly til, angres alt, men jordkloden ble stående i flymodus (kartet skjult, Esc virker
    ikke) til konsollkommandoen `disconnect`. Rettet (bygget, ikke testet): etter angringen går jordkloden ut av flymodus,
    og klienten får meldingen om at bare verten kan endre kampanjen. Trykker klienten scan, kommer samme melding, og
    knappen viser «scan» igjen. Flyging og scan fra klienten kommer med forespørsler i fase 3, steg 5.

### Fase 3: Strategisynk begge veier
Deltaer fra begge, objektversjoner, konflikthåndtering, myke låser.

Verten eier kampanjen også i fase 3. Det klientens spiller gjør, går til verten som en forespørsel, og verten gjør det
selv. Speilingen fra fase 2 sender resultatet tilbake, så begge alltid har vertens versjon. Bestemt 28.11.2026, etter at
spillets egen fletting krasjet verten (steg 1).

- **Hva klienten sender.** Klientens spill gjør handlingen som vanlig. Blant klientens egne tilstander kjenner
  `XComCoop_Requests.Recognize` igjen dem verten kan gjøre, på navnet på endringen og det den inneholder: «Adding Research
  Project» (forskning), «Adding Facility Project» (rom), «Adding Item Project» (utstyr i Engineering), «Adding Proving
  Ground Project» og «Buy Black Market Item». Forespørselen (`XComCoopRequest`) har med teknologien, rommet, malen eller
  belønningen, og indeksen den bygger på. Hver egen tilstand ses på én gang (`ExaminedUntil`).
- **Hva verten gjør.** `XComCoop_Requests.Execute` sjekker forespørselen mot vertens kampanje slik den er nå, med de samme
  sjekkene som skjermene (pris og krav, strøm, ingeniører og forskere, ledig rom), og kaller de samme spillfunksjonene.
  Bare verten lager nye objekter, så ID-er kan ikke kollidere. Svaret (`XComCoopRequestResult`) sier om den ble gjort,
  eller hvorfor ikke. Verten får en melding nede til venstre om hva den andre gjorde.
- **Uten blink.** Klienten beholder sin egen versjon til vertens kommer (`bClientKeepsSentActions`). Nekter verten, angres
  den med en gang, og klienten får grunnen. Kommer ingenting innen `ClientActionHoldSeconds`, angres den med en melding.
  Sender verten en oppdatering før den har fått forespørselen, blinker endringen bort til neste oppdatering.
- **Rom som blinket (02.12.2026):** vertens oppdatering for én forespørsel tok bort klientens versjon av den neste, og
  rommet byttet kart frem og tilbake. Nå byttes ikke romkartene mens en forespørsel er på vei (`RequestOnItsWay`,
  `ClientActionHoldSeconds`). Testet samme kveld med 165206Z: blinker ikke lenger.
- **Konflikter** (fra kapittel 3): ressurser og rom går til den som kom først, for verten sjekker mot sin egen kampanje
  når forespørselen kommer. En soldat som redigeres, får en myk lås, så den andre ser at den er i bruk (steg 4).
- **Tid og flyging** (fra kapittel 2): bare verten kjører tiden. Trykker klienten scan eller velger et mål for
  Avengeren, går det som en forespørsel til verten (steg 5). Det virker når verten har jordkloden åpen.
- Alt annet klienten gjør, angres som i fase 2, med meldingen om at bare verten kan gjøre det ennå. Mens verten er på
  oppdrag, angres alt. `bClientRequestsToHost=false` gir fase 2 igjen.

Steg:
1. **Forsøk med spillets egen fletting (27.–28.11.2026, forkastet):** klienten sendte ferdige tilstander med
   `SendMergeGameState`, og spillets egen kode flettet dem inn hos verten. Verten krasjet: da klienten åpnet jordkloden,
   lagde spillet der et nytt sted å undersøke med nye gjenstander, og flettingen tålte ikke de nye objektene. Å bytte
   utstyr lager også én ny gjenstand, og en forfremmelse lager to. Fjernet. Endringer spillet gjør av seg selv, teller
   ikke som spillerhandlinger (`ClientAutomaticChanges`).
2. **Forespørsler for forskning, rom, Engineering, Proving Ground og Black Market (bygget 28.11.2026, testet 29.11.2026).**
   Med konfliktsjekken hos verten og uten blink hos klienten, som over. Forskning, rom og Engineering virket mellom to
   PC-er, også at verten nekter når rommet allerede er i bruk. Proving Ground: lista kom ikke opp hos klienten, for
   rommet var ikke lastet der (se fase 2, «Rommene»; rettet, ikke testet). Black Market er ikke testet.
3. **Resten av Avengeren (bygget 29.11.2026, ikke testet), på samme måte som steg 2:**
   - Bemanning: «Fill Staff Slot» og «Empty Staff Slot». Verten gjør det `AssignStaffToSlot` gjør: enheten ut av den
     gamle plassen, så inn i den nye. Fyllingen skjer i en egen tilstand, så verten ikke får popupen klienten allerede
     har sett. En GREMLIN fra Workshop er ingeniøren bemannet en gang til, og den kjennes igjen på at enhetens egen
     plass er en annen. Har verten satt noen andre i plassen siden klienten så den, nektes det. Det samme gjelder
     soldatplasser som starter et prosjekt selv (respec, fjerne svakheter, psi-trening for nye soldater) og plassene i
     oppdrag i det skjulte.
   - Rom: rydding («Start Clearing Room», også rask rydding) og oppgraderinger («Start Facility Upgrade»). Verten
     bytter kartet til rommet bare når den selv er på Avengeren.
   - GTS: kjøp («OTS Ability Unlock - …») og trening av nye soldater til en klasse («Staffing Train Rookie Slot»).
   - Psi Lab: trening i en evne («Staffing Train Psi Operative Slot»), etter fyllingen av plassen.
   - Oppdrag i det skjulte: kjøp av kostnadsplasser, tømming når skjermen lukkes uten start (bare når klienten hadde
     satt inn noe, og ikke mens verten selv har skjermen oppe) og start («Launch Covert Action», ett om gangen).
   - Bånd mellom soldater («Confirm Soldier Bond Project»). Et første bånd settes med en gang, uten plass. Et høyere
     nivå fyller en plass i Training Center med begge soldatene, og det starter prosjektet. Verten sjekker med
     spillets egen `CanHaveBondAtLevel` (nok samhold, ett nivå opp, ingen annen partner).
   - Ta en soldat ut av trening: plassens `EmptySlotStopProject` sender en avbryt-ordre (`XComGameStateContext_
     HeadquartersOrder`: CancelTrainRookie, CancelPsiTraining, CancelRespecSoldier, CancelRemoveTraits), eller lager
     «Pause Psi Ability Training» eller «Stop Soldier Bond Project». Verten kaller den samme `EmptySlotStopProject`,
     så hver plass stopper prosjektet sitt på sin egen måte.
   - Avbryte bygging, rydding og oppgraderinger av rom: ordrene CancelFacilityConstruction, CancelClearRoom og
     CancelUpgradeFacility. Verten kaller XComHQ sine `Cancel…Project`, som også betaler tilbake.
   - Resistance Orders kan bare endres når ordreskjermen er åpnet i rapportmodus ved månedsskiftet (fra Dark Events,
     `UIAdventOperations`). Da sier verten fra (`XComCoopOrders`), og klienten får den samme skjermen
     (`XComCoop_UIStrategyPolicy`) når den står ledig. Kortene klienten legger inn eller tar ut, går som forespørsler.
     Vertens Continue setter alle de nye ordrene i spill, også klientens. Klientens kopi lagrer ikke de gamle ordrene og
     setter ingenting i spill selv. Den lukkes med en melding når vertens skjerm lukkes. Begge skjermene tegnes på nytt
     når den andre flytter et kort. Juksekommandoen `TestPolicyScreen` åpner ordrene i rapportmodus.
   - Bygget 29.11.2026, ikke testet. Klientens kopi av ordreskjermen viser ikke popupene for nye ordrer selv; de kommer
     fra verten (se fase 2, månedsskiftet).
   - Lagt til 01.12.2026, ikke testet: salg på Black Market («Trading Post Exchange», hver gjenstand og antall; verten
     oppdaterer prisene først, som salgsskjermen), varer fra Resistance HQ («Buy Resistance Good»; en ny modus tar de
     andre modusene av lista, og den som ble kjøpt, er den som er aktiv etterpå), og køen i Proving Ground (avbryte et
     prosjekt, og ny rekkefølge).
4. **Soldater (bygget 01.12.2026, ikke testet).** Armory går som forespørsler, på samme måte:
   - Utstyr («Equip Item»): soldaten, plassen, det som ble tatt av og det som ble satt på. En gjenstand fra en stabel,
     eller en som aldri tar slutt, er et nytt objekt hos klienten; verten tar sin egen fra samme stabel
     (`GetItemFromInventory`). `ValidateLoadout` kan fylle andre plasser i samme tilstand (tungt våpen med ny rustning),
     og verten gjør det samme selv. Plassen spilleren valgte, er den der noe gikk av og noe annet på. Det som ble tatt
     av, må fortsatt sitte der hos verten, ellers nektes det (først til mølla).
   - Ta av utstyr («Drop Item From Unit Loadout»), gjøre utstyr tilgjengelig fra de andre soldatene («Strip Gear», med
     hvilke plasser) og gi det tilbake når skjermen lukkes («Reset Available Equipment»).
   - PCS inn og ut, våpenoppgraderinger («Weapon Upgrade»), navn og farger på våpen («Weapon Customize»).
   - Utseende, navn, land og biografi («Unit Customize»). Tilpasningsskjermene endrer soldaten i historikken mens
     spilleren blar, så klienten sender alt slik det er nå, og verten setter det i en egen tilstand.
   - Forfremmelser («Soldier Promotion», og «Resistance Hero Promotion» med AP): rang og gren. Verten regner ut prisen
     som skjermen (`GetAbilityPointCost`).
   - Rekruttering («Order Recruit») og avskjed (ordren FireStaff). Verten nekter å avskjedige en soldat den selv har åpen.
   - **Myk lås:** begge sier fra hvilken soldat spilleren har åpen i Armory eller tilpasningen (`XComCoopLock`). Har den
     andre samme soldat åpen, får spilleren en linje øverst og en melding. Låsen hindrer ingenting; den slipper etter
     `SoldierSoftLockTimeoutSeconds` uten aktivitet (åpne, bytte skjerm, endre soldaten).
   - Data fra 28.11.2026: utstyr lager «Equip Item» (soldaten, gjenstanden, HQ og en ny gjenstand). En forfremmelse lager
     «Soldier Promotion» (HQ, soldaten og to nye gjenstander), og nytt navn lager «Unit Customize» (bare soldaten).
5. **Jordkloden (bygget 01.12.2026, ikke testet).**
   - Scan: klientens tid står stille, så tempoet er «scan» hos klienten bare rett etter at spilleren trykket scan.
     `FreezeClientTime` ser det og sender forespørselen; om tilstanden startet eller stoppet scanningen, er skjult i
     spillets kode. Bare start sendes: klientens spill stopper scanningen selv når en popup åpner seg på jordkloden
     (`XGGeoscape.Pause`), og da ville vertens tid stoppet også. Stopp gjør verten.
   - Flyging («Set Pending Point Of Travel»): verten kaller `ConfirmSelection` på målet, som klienten bekreftet.
     Klientens egen flytur angres uten melding; vertens vises med flyene. Et oppdrag klienten velger, leder klienten selv
     (fase 4).
   - Kontakt med en region og radiomast («Initiate Making Contact», «Initiate Building Outpost»): verten kaller
     regionens egen knapp-funksjon, som også flyr dit.
   - Scan og flyging krever at verten har jordkloden åpen uten noe oppå, for tiden går bare der. Ellers nektes det med
     grunnen (fra 02.12.2026 venter det i stedet, se under). Verten stopper sin egen scan før den flyr for klienten.
   - Popup-knapper som bestemmer noe, virker hos begge: klienten har samme knappefunksjon som verten (fase 2), og det
     knappen gjør (fly dit, forske, bemanne) går nå som forespørsler. Popup-er som bare er et spørsmål til den som
     klikket hos verten (kontakt, radiomast, scan forbi et oppdrag med tidsfrist, start av oppdrag i det skjulte),
     sendes ikke til klienten (`HostOnlyAlerts`).
   - Data fra 28.11.2026: scan endrer stedet som scannes («Update Scanning Site»). Flyging er en kjede på 13 tilstander
     fra «Set Pending Point Of Travel» til «Airship Flight Beginning».
- Rettet 01.12.2026, ikke testet: en handling som viste en popup med en gang hos klienten (for eksempel en forskning som
  blir ferdig med en gang), viste den igjen når vertens popup kom. Popup-er som en forespørsel fra klienten setter i gang
  hos verten, sendes ikke tilbake: de som vises med en gang (mens verten gjør forespørselen), og de som legges i køen
  da (kjent igjen på nøkler og verdier når de vises). Typene i `ClientHostOnlyAlerts` sendes alltid.
- Testet 01.12.2026 over Hamachi (runde E, kompisen vert): forskning, rom, Engineering, bemanning, rydding, rekruttering,
  avskjed, utstyr, tilpasning, flyging og Black Market kom fram hos verten. Rettet etter testen (bygget, ikke testet):
  - Forfremmelse: Promote-knappen i Armory lager også «Soldier Promotion», men som et nytt rang-opprykk, for en rookie med
    klassen klientens spill valgte. Det ble sendt som et valg av evne, og verten nektet (soldaten var rookie der), så
    klientens forfremmelse ble stående midt i animasjonen. Nå er opprykket en egen forespørsel (`RankUp`) med klassen, og
    verten gjør det som spillet (`X2StrategyGameRulesetDataStructures.PromoteSoldier`, klassen tatt fra klassekortstokken).
  - Soldaten tegnes på nytt i alle Armory-skjermene når den ser annerledes ut, og bare da (`UnitLookSignature`): ikke
    lenger T-pose når vertens versjon er lik klientens, og våpenbytte vises også utenfor loadout.
  - Tilpasning: endrer den andre spilleren samme soldat, fortsetter tilpasningen med den nyeste versjonen og viser den med
    en gang, og den gamle lagres ikke over den (`RefreshCustomizeScreen`).
  - Lagerlistene under en popup tegnes på nytt også (vertens lager etter klientens kjøp på Black Market).
  - Mens vertens Avenger flyr, er klientens jordklode i flymodus som vertens, med ikonene skjult (`SyncFlightUI`).
    Prosjektene står på pause under flyturen (spillet setter sluttdatoen til år 9999), så listen viste tusenvis av timer
    hos klienten inne i Avengeren. Nå viser den tiden de hadde igjen da Avengeren lettet (`HoldPausedProjects`).
  - Soldater på den andres oppdrag står som «ON MISSION», grå, i soldatlistene (Highlanders `OverridePersonnelStatus`).
  - Å fly fra klienten krever fortsatt at verten står på jordkloden: tiden og flyturene går bare der.
- Andre økt 01.12.2026 (bygg 205902Z): scan fra klienten virket, «ON MISSION» vises, og flymodusen ble ikke nevnt som
  feil. Forskningstiden viste fortsatt millioner av dager mens vertens Avenger fløy. `HoldPausedProjects` rettet tiden,
  men først på vaktens timer, etter at listene alt var tegnet med pausen (år 9999), og de ble ikke tegnet på nytt. Rettet
  (bygget 213458Z): den kjører før tegningen etter hver oppdatering, og ber om ny tegning når den holder et nytt prosjekt.
  Testet 02.12.2026 (bygg 153458Z): ikke lenger millioner av timer.
- Samme grunn for et nektet eller angret ønske vises høyst hvert `ClientUndoNoticeSeconds` (`ShouldShowReason`): fire
  forsøk på å fly på fem sekunder ga fire meldinger. Loggen har alle.
- **Flyturen venter på vertens jordklode** (bestemt og bygget 02.12.2026, bygg 145342Z; testet samme dag med 153458Z:
  flyturen sto til verten gikk ut på jordkloden, så lettet den). Før ble flyging,
  scan, kontakt og radiomast fra klienten nektet når verten sto inne i Avengeren («kan fortsatt ikke fly hvis han ikke
  er på kartet»). En flytur kan ikke gå i bakgrunnen hos verten: tiden går bare på jordkloden, og spillet flytter
  kameraet dit når Avengeren letter (`XComGameState_HeadquartersXCom.OnTakeOff`, `UIFocusOnEntity`). Nå:
  - Nekter verten bare fordi den ikke er på jordkloden eller har noe åpent der (`NotOnGeoscape`, `HostBusy`), holder
    verten på forespørselen (`WaitForGeoscape`) og svarer «venter» (`WaitsForGeoscape`). Klientens egen versjon angres
    uten advarsel.
  - Begge får et banner én gang og en linje øverst mens den venter. Et nytt valg fra klienten tar plassen; samme sted
    to ganger gir ikke nytt banner.
  - Når verten har vært på jordkloden uten noe oppå og med tiden i gang i `GeoscapeWaitSettleSeconds`, gjør verten
    forespørselen (`WatchGeoscapeWait`) og svarer på nytt. Fra Avengeren er kartet åpent før kameraet er nede, og tiden
    starter først etter det, sammen med jordklodens egne popup-er (`StrategyMap_TriggerGeoscapeEntryEvent`). Flyturen
    vises hos klienten med speilingen, som før.
  - Flyr verten et annet sted først, er den av (`HostFlewFirst`), ellers ville den tatt Avengeren videre rett etter
    landing. Velger klienten et oppdrag, eller går en av dem ut av kampanjen, er den også av.
  - Klokka er felles: står verten inne i Avengeren, står tiden for begge, og flyturen venter til han går ut.
    Oppdrag trenger ikke vertens jordklode: klienten kan lede et oppdrag mens verten er inne i Avengeren (fase 4),
    for klientens egen klokke går fra troppvalget.
  - Innstillinger: `bGeoscapeRequestsWait`, `GeoscapeWaitSettleSeconds`. Protokoll 10.

### Fase 4: Oppdrag alene
Frys tid, lås soldater, additiv fletting av resultatet. Bygget 01.12.2026. Vertens oppdrag ble testet to ganger samme
kveld: første gang virket REJOIN bare med en omvei, andre gang ble klienten med igjen av seg selv (se «Forbindelsen» og
«Andre økt»). Klientens oppdrag er ikke testet.

Den additive flettingen gjøres med forespørslene fra fase 3, ikke ved å flette tilstander: kampanjen til den som spilte
oppdraget, blir grunnlaget, og det den andre gjorde imens, gjøres på nytt oppå den som forespørsler. Spillet regner selv
ut alt oppdraget fører med seg (belønninger, sår, forfremmelser, Chosen, regioner). Det den andre gjorde, legges til,
og verten avgjør hver handling mot kampanjen slik den er etter oppdraget (først til mølla). Objekter som ble laget på den
ene siden imens, har ID-er som betyr noe annet på den andre. En handling på et slikt objekt kan derfor ikke føres over
(`ReferencesNewObjects`), og det samme gjelder handlinger på oppdragets soldater og på jordkloden.

- **Verten tar et oppdrag.** Forbindelsen lukkes som før (fase 2), og verten sender troppen (`XComCoopHostMission`).
  Klienten blir på Avengeren og kan fortsette: det spilleren gjør, blir stående hos klienten og samles som forespørsler
  (`KeepQueuedChanges`). Flyging og scan (tiden står), oppdragets soldater og ting laget imens angres med en melding.
  Når klienten blir med igjen (REJOIN), går forespørslene først (`FlushQueuedRequests`, så `XComCoopQueueDone`), verten
  gjør dem på kampanjen med oppdragets resultater, og så sender verten hele kampanjen. Det verten nektet, får klienten
  vite når kampanjen er lastet.
- **Klienten tar et oppdrag.** Velger klienten et oppdrag på jordkloden (UIMission sin Launch setter Skyrangerens mål, og
  troppvalget åpner seg), spør klienten verten (`XComCoopMissionAsk`, med historikkindeksen den bygger på). Verten sier
  ja hvis ingen andre oppdrag er i gang, oppdraget finnes, det ikke krever begge spillerne (kapittel 7), og ingen
  oppdatering er på vei til klienten. Da stopper speilingen, tiden står stille hos verten, og troppvalget er sperret der.
  - Fra da av er klientens kampanje dens egen: troppvalg, Skyrangerens flytur (tiden går hos klienten), oppdraget og
    rapporten etterpå skjer hos klienten. Går klienten ut av troppvalget, er oppdraget av, og alt hos klienten angres.
  - Ved oppskyting sender klienten troppen (`XComCoopMissionStarted`) og lukker forbindelsen. Verten lytter igjen og viser
    en linje øverst; soldatene på oppdraget er låst (en linje når verten har en av dem åpen).
  - Tilbake på Avengeren lagrer klienten (autolagring, hvis den er slått på), kobler til verten og sier fra
    (`XComCoopMissionDone`). Verten leser først sine egne handlinger siden indeksen klienten bygde på (`BuildHostReplay`),
    for kampanjen den tar imot, erstatter vertens. Så sender klienten hele kampanjen (`XComCoopSendCampaign`), verten
    lukker forbindelsen, laster Avengeren med klientens kampanje, gjør sine egne handlinger på nytt, lagrer og lytter.
    Klienten trykker REJOIN og får kampanjen tilbake; det den gjorde imens, går først, som over.
  - Feiler tilkoblingen etter oppdraget, blir klienten på Avengeren med REJOIN. Kastes spillet til hovedmenyen, ligger
    resultatene i autolagringen; da kan klienten være vert med den. Kommer ikke kampanjen fram innen
    `CampaignTransferTimeoutSeconds`, gir begge opp med en melding.
- **Ett oppdrag om gangen:** troppvalget lukkes med en melding hos den som ikke leder oppdraget.
- **Verten mens klienten leder:** tiden står stille hos verten (`PreventGeoscapeTick`), og da flytter jordkloden ingen
  fly. En flytur verten startet selv, også til et oppdrag, ble derfor stående i flymodus til klienten var tilbake. Nå
  angres den med en melding, som klientens egne flyturer (`GuardHostGeoscape`), og en scan går tilbake til vanlig tid.
  Flyr Avengeren når klienten spør, sier verten nei (`InFlight`). Lagt til 01.12.2026, før testen.
- **Usikkert til det er testet:** at verten tar imot en hel historikk mens strategidelen går (spillet legger den rett i
  den levende historikken), og at verten laster Avengeren med den.
- **Forbindelsen (testet 01.12.2026):** etter vertens oppdrag ble klienten aldri med igjen. Spillet meldte den lukkede
  forbindelsen hvert bilde i sju minutter, og REJOIN vises bare uten forbindelse. Konsollkommandoen `CoopNetDisconnect` tok
  den bort, og da virket REJOIN: verten gjorde klientens 15 endringer, og klienten fikk oppdragets resultater. Etterpå
  røk forbindelsen to ganger, ca. 20 s etter siste ord, mens et vindu lå i bakgrunnen (spillets `ConnectionTimeout` er
  20 s), og klienten havnet i hovedmenyen. Hvilken side som tiet, viser ikke klientens logg. Rettet (bygget, ikke testet):
  - Klienten tar ned den lukkede forbindelsen selv når verten drar (`ClearClosedConnection`, fra en timer).
  - Mens verten er borte, prøver klienten å koble til igjen hvert `RejoinRetrySeconds` uten å forlate Avengeren
    (`AutoRejoin`, `QuietConnect`). Når verten svarer, går det som med REJOIN. REJOIN fungerer fortsatt.
  - Ryker forbindelsen mens klienten ser på, blir den på Avengeren, beholder det spilleren gjør som under vertens
    oppdrag, og kobler til igjen selv (`EnterLostConnection`). Verten sender kampanjen på nytt som før. Går en spiller med
    vilje (LEAVE), sier den farvel (`XComCoopBye`), og da går klienten til hovedmenyen som før.
  - Livstegn begge veier hvert `HeartbeatIntervalSeconds` (`XComCoopPing`). Loggen sier når den andre har tiet i
    `HeartbeatSilenceLogSeconds`, og om vinduet hadde fokus. Modens tidtakere går også i pausemenyen (`bAlwaysTick`).
  - Spillets nettdriver gir opp en forbindelse etter 60 s uten noe (`ConnectionTimeout` i modens `XComEngine.ini`).
  - **Brudd hvert halve minutt (02.12.2026, kveld):** forbindelsen ble lukket 2–10 s etter vertens oppdateringer, 15–45 s
    etter hver tilkobling, mest mens tiden gikk eller Avengeren fløy hos verten. Pingen over Hamachi var 14 ms, og
    klienten hørte fra verten hele tiden. Med `XCom_Net` på i loggen: lukket 20 ms etter at `XComCoopMirror` kom, mens
    vertens oppdatering var på vei. Første forklaring: spillet tillater 10 000 byte/s per forbindelse over internett
    (`ConfiguredInternetSpeed`, `MaxInternetClientRate`), og Hamachi regnes som internett. Derfor 200 000 byte/s i
    modens `XComEngine.ini` (begge sider), klokken hvert 0,5 s (`MirrorClockSeconds`) og flyene hvert 0,25 s
    (`MirrorMoverSeconds`); klienten jevner ut mellom dem (`ClientClockLeadSeconds`, `MoverInterpDelaySeconds`). Med
    165206Z holdt den første forbindelsen i 142 s, også mens Avengeren fløy, til verten tok et oppdrag. Det ble stående.
  - **Egentlig grunn: fremmede forbindelser hos verten (funnet 02.12.2026 kl. 18.15, i klientens logger).** Neste økt
    røk forbindelsen igjen, også når ingen gjorde noe. Tidene mellom bruddene var faste: uten trafikk 60,93 s fra ett
    brudd til det neste, seks ganger på rad i én logg (17.36–17.43), og det samme i tre andre. Med klokke, flyging
    eller oppdateringer kom bruddet før (16–45 s). Det er spillets 60 s for en forbindelse som ikke hører noe
    (`InitialConnectTimeout` i spillets `DefaultEngine.ini`), pluss 0,5 s til klienten tar ned sin lukkede forbindelse
    og 0,5 s til verten starter tjeneren på nytt. Lest fra klientens side (vertens logg manglet):
    - Spillets tjener tar enhver pakke fra en ukjent adresse for en ny forbindelse, og nettverksmanageren melder den
      som godtatt og senere lukket, akkurat som den andre spillerens. Hver forbindelse fra klienten har sin egen port.
    - Verten tok hver lukket forbindelse for at klienten hadde gått, og startet tjeneren på nytt. Det lukker også den
      ekte forbindelsen. Klientens gamle forbindelse sender videre i et halvt sekund, til den nye tjeneren, som tar
      det for en ny forbindelse. Ingen svarer på den. Den dør etter 60 s, eller før når meldinger ingen kvitterer
      for hoper seg opp på den, og verten starter tjeneren på nytt igjen. Derfor en fast rytme, og fortere jo mer
      verten sendte. Færre klokke- og flymeldinger gjorde bare at den fremmede forbindelsen levde lenger.
    - Rettet på vertssiden (bygg 173508Z, ikke testet): er en annen forbindelse fortsatt åpen når en lukkes, venter
      verten på et ord fra klienten (`StartClosedReview`). Kommer det, var den lukkede en fremmed, og ingenting skjer
      (`EndClosedReview`). Kommer ingenting på `ClosedConnectionReviewSeconds` (eller `CampaignTransferTimeoutSeconds`
      mens klienten laster), var det klientens (`WatchHostConnections`, `HostPlayerLeft`). En forbindelse som lukkes før
      noen har sagt hvem de er, rører ikke et oppdrag klienten er på. Samme melding om lukking innen ett livstegn
      teller én gang.
    - Testet 02.12.2026 kl. 18.39–18.45 med 173508Z hos begge: forbindelsen holdt i 304 s, også uten trafikk (før: ca.
      45 s, og så hvert 61. sekund). Rytmen er borte. Ett brudd gjensto: 11,5 s etter at verten begynte å fly, 2 s
      etter den fjerde oppdateringen under flyturen. Klientens kvitteringer kom fram til verten helt til da, så det
      var ikke ventingen over som slo feil. Grunnen er ikke funnet; vertens logg trengs. Samme type brudd som den
      første i økten 17.45 (30 ms etter `XComCoopMirror`, mens klokke og fly gikk ti ganger i sekundet).
    - **Utløseren: en kommando som er for stor (funnet 02.12.2026 kl. 19.05, da brukeren var vert og vertens logg lå
      her).** Spillet sender en fjernkommando som én «bunch», og den må få plass i én nettverkspakke. Er parametrene
      for store, skriver spillet `Error: XCom channel bunch overflowed` og lukker forbindelsen. I oppdraget skjedde
      det ti ganger på seks minutter, hver gang rett etter `popup UIWorldMessage/None queued`: spillet viser sine
      flytende meldinger i et oppdrag gjennom samme krok som popupene på Avengeren (`DisplayQueuedDynamicPopup`),
      blant annet når en evne gir evnepoeng, og verten sendte dem videre. Popup-formatet er romslig (hver egenskap
      har navn, tall, tekst og tre vektortall som tekst), så en popup med noen få egenskaper blir større enn en
      pakke. 397 byte går gjennom (kompatibilitetsdataene med 8 mods). Det samme forklarer bruddene på Avengeren
      hele kvelden: varsler med ansatte eller bytte i (et ryddet rom, en ferdig scan) er store. Ikke bekreftet i en
      vertslogg fra Avengeren ennå; loggen sier nå fra når en kommando deles.
      - Etter lukkingen kom neste pakke fra klienten inn som en ny forbindelse hos verten (samme adresse), og
        klientens meldinger kom ikke fram på den. Ventingen over ga da 11 s uten kontakt før verten lyttet på nytt.
      - Rettet (bygg 185733Z, protokoll 12, ikke testet): alt moden sender, går gjennom `SendCommand`. En
        kommando med mer enn `MaxCommandBytes` parametre sendes i deler (`XComCoopPart`) og settes sammen hos
        mottakeren (`HandlePart`). Verten sender ikke popuper i et oppdrag (`OnPopupShown`). Lukker spillet
        likevel forbindelsen mens moden sender, står kommandoen og størrelsen i loggen, og verten lytter på nytt
        med en gang i stedet for å vente.
    - Hvorfor det begynte 02.12: feilen hos verten er fra 26.11, og klokke- og flymeldingene fra 22.11. Nytt 01.12
      om kvelden var at klienten kobler til igjen av seg selv. Før endte et brudd i hovedmenyen; nå ble ett brudd til
      en sløyfe med nytt brudd hvert minutt. WATCH-testene 02.12 krasjet klientens spill flere ganger mens det var
      tilkoblet, og verten ble stående i sitt spill. 01.12 om kvelden røk aldri forbindelsen, så sløyfen startet ikke.
  - Kobler klienten til igjen før verten har merket at den gamle forbindelsen er død, svarte ikke verten på
    versjonssjekken, og klienten prøvde igjen senere (`CompatAnswerTimeoutSeconds`). Fra 02.12.2026 tar verten
    versjonssjekken som tegn på at klienten er tilbake på en ny forbindelse, og begynner på nytt med den uten å starte
    tjeneren (`HostClientReconnected`). Klienten sender den én gang per forbindelse.
- **Andre økt 01.12.2026 (bygg 205902Z, kompisen vert):** forbindelsen holdt hele økten, også når klienten tabbet ut i
  opptil 26 s. Under vertens oppdrag prøvde klienten å koble til hvert 15. sekund i sju minutter, og ble med av seg selv
  da verten var tilbake: verten gjorde alle 15 endringene, og kampanjen kom. Soldatene på oppdraget sto som «ON MISSION».
  - Feil: hver bygging, forskning og Proving Ground-prosjekt mens verten var borte, ga «ONLY THE HOST CAN CHANGE THIS»,
    selv om handlingen ble holdt. Å bygge noe regner også ut bemanningen av alle prosjektene på nytt i en egen tilstand
    («Handle PowerState/Staffing Change»), og `KeepQueuedChanges` tok den for en handling bare verten kan gjøre. Spilleren
    trodde byggingen var angret og bygde samme granat seks ganger. Rettet (bygget 213458Z, ikke testet): det en handling
    setter i gang i samme øyeblikk, hører til den, som på den tilkoblede veien. `BuildHostReplay` (vertens egne handlinger
    mens klienten leder) teller det som kommer innen `RequestFollowUpFrames` tilstander etter en handling, som en del av
    den, i stedet for som tapt.
  - Utstyr bygget mens verten var borte, kunne ikke settes på en soldat («made while … was away»): gjenstanden har en
    ID som betyr noe annet hos verten. Rettet (bygget, ikke testet): forespørselen navngir den med typen
    (`UseTemplatesForNewItems`), og verten tar sin egen fra lageret. Byggingen gjøres først, så den er der. Et slikt
    utstyr som tas av igjen, navngis med typen også, og verten finner det i samme plass på soldaten. Protokoll 9.
  - En flytur klienten valgte mens verten var borte, ga to meldinger: grunnen («time stands still …») og «ONLY THE HOST
    CAN CHANGE THIS» når jordkloden gikk ut av flymodus (`ResetClientFlightUI`). Nå bare grunnen.
  - Lasteskjermen når kampanjen kommer tilbake: verten sender hele kampanjen etter oppdraget, og klienten må laste
    Avengeren på nytt (ca. 2 s) for å vise den. Uten lasteskjerm må bare det nye sendes og legges til i klientens
    historikk mens Avengeren står. Spillets nettverkskode holder rede på hva hver tilkobling har fått
    (`ConnectionInfo.CurrentSendHistoryIndex`, `HistoryMirror`), og en ny tilkobling starter på null. Ikke forsøkt.
- **Ønsker etter testen 01.12.2026:**
  - **At tiden går hos den som blir igjen** mens den andre er på oppdrag, så den kan scanne, fly og hente ting.
    Bestemt 02.12.2026: venter til etter fase 5. Kapittel 4 sier at tiden står. To kampanjer der tiden har gått hver for
    seg, kan ikke flettes med forespørsler: tiden lager tilfeldige hendelser (nye oppdrag, steder, Dark Events) som ikke
    blir like når de gjøres på nytt, og begge spillene lager nye objekter med de samme ID-ene.
  - **Hvert sitt oppdrag samtidig** (spurt 02.12.2026): hører til punktet over og venter også til etter fase 5. Det er
    én Avenger og én Skyranger, og kapittel 4 sier ett oppdrag om gangen. To oppdrag samtidig gir to kampanjer med hvert
    sitt resultat, og et oppdragsresultat (belønninger, sår, forfremmelser, Chosen, regioner) kan ikke gjøres på nytt som
    forespørsler. Fase 5 fjerner ventingen på en annen måte: begge spiller samme oppdrag, og i fase 6 kan den som venter,
    bli med underveis som forsterkning. Til da går det på omgang: den ene på oppdrag, den andre i basen.
    - Mulig vei senere, ikke prøvd: det andre oppdraget sender selve resultatet (seier, drap, XP, sår, døde, bytte), og
      vertens spill legger det inn slik spillet gjør etter et oppdrag. Spillets testfunksjon `SimCombat`
      (`X2StrategyGame_SimCombat`: `ProcessMission`, `SquadTacticalToStrategyTransfer`) gjør det uten kamp, med
      tilfeldige tall. Det WotC legger til (Chosen, bånd, vilje, traumer, fangede soldater) og historieoppdrag må tas for
      seg. Tiden som går under den andres Skyranger-flytur, kan ikke tas med (punktet over).
  - **At klienten kan fly og scanne når verten står inne i Avengeren:** bestemt 02.12.2026 som en flytur som venter på
    vertens jordklode. Bygget, se fase 3, «Flyturen venter på vertens jordklode».
  - **Ingen lasteskjerm når kampanjen kommer tilbake.** Ikke bestemt. Den som spilte oppdraget, får alltid spillets
    vanlige lasteskjerm fra oppdraget til Avengeren, også alene. Lasteskjermene som kan fjernes, er hos den som ble
    igjen: klienten etter vertens oppdrag, og ved klientens oppdrag både verten (tar over klientens kampanje) og klienten
    etterpå (REJOIN gir hele kampanjen på nytt). Veien: bare det nye sendes (`SendPartialHistory`), og klienten tar bort
    sine egne tilstander først (`ObliterateGameStatesFromHistory`, som speilingen gjør). Usikkert: oppdragets mange
    taktiske tilstander kommer da inn mens strategidelen går, og spillets nettverkskode starter på null for hver ny
    tilkobling. Hele kampanjen må kunne sendes som før hvis det ikke virker.
- Innstillinger i `XComCoop.ini`: `bClientMayStartMissions`, `bClientActsWhileHostAway`, `bFreezeTimeDuringClientMission`,
  `bAutosaveAfterClientMission`, `MissionAskTimeoutSeconds`, `QueuedRequestsWaitSeconds`, `RequestFollowUpFrames`,
  `CampaignTransferTimeoutSeconds`, `HeartbeatIntervalSeconds`, `HeartbeatSilenceLogSeconds`, `bClientRejoinsByItself`,
  `RejoinRetrySeconds`, `RejoinConnectAttempts`, `CompatAnswerTimeoutSeconds`. Protokoll 11.

### Fase 5: Taktisk co-op
Deling av troppen, eierskap til soldater, felles tur, handlingskø hos verten. Startet 02.12.2026.

Verten spiller oppdraget med spillets vanlige regler for én spiller (Highlander, AI, kismet, mål). Klientens spill er et
vindu inn i vertens oppdrag, og etter hvert en fjernkontroll for egne soldater. Verten regner ut alt (kapittel 1).
Spillets egen flerspiller er forbilde, men der regner den som har turen, og det er ingen AI.

Grunnlaget i spillets kode (kartlagt 02.12.2026):
- Moden kan ikke ha sin egen spilltype: `XComGameInfo.SetGameType` overser et `?game=` den ikke kjenner, og velger
  `XComTacticalGame` for alle oppdragskart (funnet i testen 02.12.2026).
- En historikk midt i et oppdrag lastes som en lagret kamp: uten starttilstand øverst går `XComTacticalGRI.InitBattle`
  til `LoadGame`, og `LoadTacticalGame` bygger kartet fra kampdataene og setter alt til nyeste ramme. Til slutt spør
  Highlander modene (`OnLoadedSavedGameToTactical`), og så går regelsettet til `PerformingReplay` hvis en avspilling
  er i gang (`GetNextTurnPhase`).
- `PerformingReplay` kjører ingen turer og ingen AI. Flerspillerens avspilling (`XComMPReplayMgr`, `PlayingReplay`)
  viser nye rammer etter hvert som de kommer over nettet (`XComReplayMgr.StepReplayForward`: verdensdata, synlighet,
  visning). Det er det klienten trenger for å se vertens handlinger.
- Overgangskartet (`CIN_Loading_Interior`, Skyrangeren mellom Avengeren og et oppdrag) starter ingen kamp
  (`bDropshipLaunch`). Hovedmenyen bryter alle forbindelser når den åpner (`UIShell.OnInit`).
- Hovedmenyens `XComShellGRI` arver `XComTacticalGRI`. `XComCoop_Util.IsInTactical` holder derfor hovedmenyen utenfor
  (feil til 165206Z: `CoopCompatInfo` sa «on a mission» i hovedmenyen).
- Kontekster som kommer over nettet, går rett til vertens regelsett (`XComGameStateNetworkManager.SubmitContextToRuleset`).
- `XComTacticalGame` kan kalle `StartMatch` to ganger når verden ikke er «standalone», altså når en forbindelse er
  åpen (`PendingMatch.Tick`). Kan være grunnen til at vertens oppdrag hang 27.11.2026 med tjeneren oppe.

Plan (steg 1–5 er bygget 02.12.2026, bygg 224314Z, protokoll 13, og prøvd sammen 03.12.2026: oppdrag sammen virket;
steg 6, rettingene etter testen, «eget kamera per spiller», «hacking og plyndring», «slutten av et oppdrag» og
«meldt av en spiller på Workshop» er bygget 04.12.2026 og 05.12.2026, bygg 203901Z, protokoll 15, og prøvd sammen
05.12.2026: troppvalg sammen, to oppdrag (ett tapt, ett vunnet), og veien hjem virket; rettingene etter de to
øktene er bygg 222051Z, der klientens del ikke er testet, se «Testen 05.12.2026» under steg 5; Skyrangeren og
etterrapporten hos klienten er bygg 225610Z, ikke bekreftet, se «Skyrangeren og etterrapporten» samme sted; rettingene
etter testene 06.12.2026 er bygg 172702Z, ikke testet, se «Testen 06.12.2026», «Andre økt 06.12.2026» og «Tredje økt
06.12.2026: to kopier på én PC»; brukerens sju ønsker fra den økta er bygg 182152Z og flyvningen i bakgrunnen bygg
183654Z, ikke testet, se samme sted; rettingene etter testen 10.12.2026 er bygg 213117Z, fallet fra Skyrangeren
samtidig bygg 215807Z og reparasjonen av oppdateringer som står fast bygg 223857Z, alt med i 223857Z og ikke testet,
se «Testen 10.12.2026» under steg 6; store overføringer sendes i porsjoner fra 11.12.2026, ikke testet, se
«Rapporten 11.12.2026» samme sted):
1. **Klienten ser på vertens oppdrag.** Bygget 02.12.2026, se under. Å laste oppdraget og se oppdateringene virket i
   testen; å komme tilbake til Avengeren er ikke prøvd (se «Slutten av et oppdrag» under steg 5).
2. **Klienten styrer sine soldater.** Troppen deles, klienten kan bare velge sine. Når klienten bruker en evne, går valget
   (evne, mål, sti) til verten, som sjekker at soldaten er klientens og at det er XCOMs tur, og gjør det. Resultatet
   kommer med speilingen. Bygget, ikke testet.
3. **Felles tur.** XCOMs tur slutter når alle soldatene er ferdige, eller når begge har trykket Avslutt tur. Verten gjør
   handlingene i den rekkefølgen de kommer. Bygget, ikke testet.
4. **Starte sammen fra troppvalget.** Den som starter, velger sammen eller alene. Sammen: troppen deles likt (ekstra
   soldat til den som startet), og begge går inn i oppdraget. Da kan også oppdragene som krever begge (kapittel 7),
   startes. Bygget, ikke testet.
5. **Tilbake til Avengeren sammen.** Etter oppdraget får klienten kampanjen med resultatene, som etter vertens oppdrag
   i fase 4. Bygget, ikke testet.
6. **Troppen velges sammen.** Når verten åpner troppvalget for et oppdrag for begge, får klienten sin egen kopi av
   skjermen. Hver spiller fyller og utstyrer sin side av oppstillingen. Bygget 04.12.2026, ikke testet.

**Test 03.12.2026 (bygg 224314Z hos begge, brukeren vert, kompisen klient over Hamachi):** to oppdrag startet sammen
fra vertens troppvalg. Troppen ble delt 2 + 2, klienten lastet oppdraget av seg selv (ca. 7 s i det første), ordrene
kom fram og ble utført (flytting, granat, skudd, overwatch), og END TURN fra klienten kom fram. Ingen av oppdragene
ble spilt ferdig. Funnet, og rettet 04.12.2026 (bygget, ikke testet):
- **Tankekontroll:** en av klientens soldater kom under fiendens tankekontroll. Klienten kunne fortsatt velge den og
  sikte, men bare på sine egne, og verten nektet skuddet («NotYourTurn», to ganger i vertens logg). Spillets egen sjekk for om en
  soldat kan handle (`UnitHasActionsAvailable`) spør ikke hvilken side den er på. Nå regnes en soldat bare som
  spillerens når den lever, er i spill og er på XCOMs side (`IsOnXComSide`): den velges ikke, får ikke ordre, og står
  som «(mind-controlled)» på panelet. Verten svarer `NotUnderCommand`, og avslagene vises med ord i stedet for koden.
  En fiende XCOM tar kontroll over (`X2Effect_MindControl`: Domination, en hacket robot), går til spilleren som eier
  soldaten som tok den, så lenge det varer (`UpdateBorrowedUnits`, `BorrowedUnitIDs`; klienten får listen på nytt).
- **Bildet frøs i ca. ti sekunder hos klienten når en pod våknet.** Årsak (lest i spillets kode, ikke sett i klientens
  logg): i en avspilling velger spillet soldaten som flytter seg (`X2Action_MoveBegin.Init`), og hvert valg ber alle
  handlinger som går eller venter, om å slippe kameraene sine (`HandleNewUnitSelection`). Filmen som viser poden
  (`X2Action_RevealAIBegin`, en `X2Action_PlayMatinee`), flyttes bare fram mens den har kameraet sitt, så den sto
  stille til handlingens tidsgrense (filmens lengde pluss 15 s). Det skjer når en XCOM-soldats flytting vekker poden,
  ikke når fienden selv går inn i synsfeltet, derfor «av og til». Rettet på to måter (`GuardActions`, som het
  `GuardMatinees` i bygg 184427Z):
  - Mens en handling med film venter eller spilles, er opplæringsflagget på hos klienten, og da velger ikke spillet
    soldaten som flytter seg. Filmen spilles som hos verten. I de sekundene er zip-modus av (og soldatenes replikker,
    når spillet ikke står på engelsk).
  - En film som likevel har mistet kameraet, avsluttes med en gang (`ForceImmediateTimeout`).
  - Brytere: `bClientGuardsMatinees`, `bClientFreesStuckMatinees`, `MatineeCheckSeconds`. Loggen hos klienten sier
    når vakten slår inn («a film waits or plays») og når en film avsluttes.
- **Vertens spill krasjet på vei til hovedmenyen** (EXIT GAME i pausemenyen midt i det første oppdraget): ingen av
  oppdragets kart kunne ryddes bort («World … not cleaned up by garbage collection»). En lagring lastet fra det andre
  oppdraget, etter at klienten hadde gått, krasjet ikke; forskjellen var den åpne forbindelsen. Nå lukker verten
  forbindelsen før spillet forlater oppdragets kart på en annen måte enn at oppdraget slutter: `GlobalTick` ser at
  motoren har et kartbytte på vent (`GameEngine.TravelURL`) og kaller `CloseMissionForTravel`. Tilstanden blir som
  etter et oppdrag (`HostAway`), så verten lytter igjen av seg selv på Avengeren eller i oppdraget (lastet lagring,
  oppdraget startet på nytt). Antatt, ikke sett: at tikken kommer mellom kommandoen og kartbyttet i samme bilde.
- **Klienten ble bare dratt med når verten skjøt opp.** Se steg 6.
- **Verten fikk kameraet på alt klientens soldater gjorde** (kameraet som følger en flytting, actionkameraet på et
  skudd), og klienten på vertens. Se «Eget kamera per spiller».

**Steg 1: klienten ser på** (bygget 02.12.2026; nåværende utgave bygg 170339Z, ikke testet forbi overgangskartet):
- Når vertens oppdrag er i gang (`OnTacticalBeginPlay`, eller `PlayerTurnBegun` etter en lastet kamp), lytter verten
  igjen (`StartMissionServer`). Klienten på Avengeren finner den selv (`AutoRejoin`). Versjonssjekken sier at verten er
  på et oppdrag (`bOnMission`), så klienten sender ikke det den har holdt på. Den blir på Avengeren, tilkoblet, og
  fortsetter som under vertens oppdrag i fase 4 (`LinkToHostMission`).
- WATCH MISSION på CO-OP-skjermen (eller `CoopWatchMission`) sender `XComCoopWatch` og åpner overgangskartet i samme
  bilde (`OpenWatchMap`). Verten sender historikken med oppdraget så langt (`SendCampaign` sier fra at det er et
  oppdrag); den kommer over flere bilder, og da er klienten ute av Avengeren. Derfra åpner klienten oppdragets kart
  (`OpenTacticalWatch`), og spillet laster det som en lagret kamp. Ved Highlanders krok tar modens avspilling over
  (`OnTacticalLoaded`, `XComCoop_WatchReplayMgr`), regelsettet går til `PerformingReplay`, og vertens nye tilstander
  vises når de kommer med speilingen, slik som på Avengeren.
- Klienten kjører ingen regler. Tilstander klientens spill likevel lager, logges og tas ut før neste oppdatering
  (`DropOwnWatchStates`), så vertens rammer kommer rett etter vertens forrige.
- Avvik i fingeravtrykket under oppdraget logges, men oppdraget sendes ikke på nytt: da ville kartet lastes en gang til.
- `TacticalGameEnd` hos verten: klienten får vite at oppdraget er over (`XComCoopMissionOver`) og viser resten. Når
  oppsummeringen vises (`XComCoop_UIMissionSummaryListener`), lukker verten forbindelsen før den går til Avengeren
  (`EndMissionServer`). Klienten blir i oppdraget til verten er tilbake, kobler så til igjen av seg selv, sender det den
  holdt på fra Avengeren, og laster Avengeren med resultatene, som etter vertens oppdrag i fase 4.
- Ryker forbindelsen mens klienten ser på, og verten fortsatt er i oppdraget, ber klienten om det igjen og laster det
  på nytt.
- Usikkert til det er testet: at lastingen virker uten lagringsdata (`bWatchAsStandardLoad` kan slås av), at kartet blir
  likt, at avspillingen tåler rammer over nettet, at klientens spill ikke lager egne tilstander, og at forbindelsen
  holder mens klienten laster kartet (ingen livstegn da; spillets nettdriver gir opp etter 60 s).
- Ikke i steg 1: å bli med fra hovedmenyen mens verten er på oppdrag, og at verten laster en lagret kamp mens klienten
  ser på.
- Innstillinger: `bHostListensDuringMission`, `bWatchAsStandardLoad`. Protokoll 11.
- **Test 02.12.2026 (bygg 153458Z, kompisen vert):** klienten ble koblet til verten under oppdraget og ble på
  Avengeren (G1 virket). WATCH krasjet klientens spill 0,13 s etter at vertens oppdrag var kommet inn i historikken, mens
  Avengeren fortsatt gikk: en nullpeker i spillets egen kode, kalt fra script (`XCom2.exe+0xCCC6A7`). Strategidelen tåler
  ikke historikken til et oppdrag: oppdragets starttilstand er den nyeste, så spillets oppslag finner ikke lenger
  kampanjens objekter. Spillet laster selv en lagret kamp i motsatt rekkefølge: kartet først, så historikken inne i det
  nye kartet (`InitBattle`, `FinishLoadGame`). Hovedmenyen kan ikke være venterom: den bryter alle forbindelser når den
  åpner (`UIShell.OnInit`).
  - Første retting (bygg 160206Z): WATCH åpnet oppdragets kart først, med en egen spilltype der kampen skulle vente på
    historikken. Andre forsøk samme dag: spillet brukte ikke spilltypen (`SetGameType`), startet kampen med en gang fra
    den gamle kampanjen, og klienten fikk riktig kart (T-banetunnel) uten bygninger og med kameraet fast. Klienten ba
    aldri om oppdraget.
  - Andre retting (bygg 161627Z, bare hos klienten, samme protokoll): overgangskartet er venterom, spillets egen
    spilltype brukes, og modens avspilling tas inn ved Highlanders krok (se over). Modens spilltype, GRI og regelsett er
    fjernet. `bWatchAsStandardLoad` er false som standard, som spillets flerspiller.
  - Tredje test (bygg 165206Z): spillet stoppet i det overgangskartet åpnet. `open` tar med valgene fra kartet før, og
    fra Avengeren er det `?game=XComGame.XComHeadQuartersGame`. Overgangskartet ble da strategispillet, som ikke fant
    noe startpunkt der («Could not find a starting spot», `XComHeadquartersGame.Login`). Rettet (bygg 170339Z): begge
    `open` sier `?game=XComGame.XComTacticalGame` (`WATCH_GAME_OPTION`); `XComTacticalGame.Login` klarer seg uten
    startpunkt. Klientens oppdragskart startet kampen bare én gang i testen med 160206Z, så `PendingMatch.Tick` (over)
    slo ikke til der.
  - Fjerde test (bygg 173508Z, kl. 18.58–19.08, brukeren vert og kompisen klient, så vertens logg lå her): **WATCH
    virket.** Klienten ble koblet til under oppdraget etter 3,6 s (G1), ba om oppdraget, fikk historikken (indeks
    1931) og meldte seg inne i oppdraget 6 s senere (G2). Oppdateringene gikk ut og ble kvittert på 0,4–0,6 s.
    Forbindelsen røk så ti ganger på seks minutter, hver gang på en popup som var for stor for én kommando (se fase
    1/4, «Utløseren»). Klienten koblet til igjen og lastet oppdraget på nytt hver gang (ca. 6 s). Rettet samme kveld.
  - Åpent etter den testen: da verten var tilbake på Avengeren, kom en forbindelse inn 0,15 s etter at tjeneren
    startet, men ingen sa noe på den, og den levde i 126 s. Klienten hadde bedt om oppdraget en gang til etter at det
    var over (verten sendte det, 3 s etter `TacticalGameEnd`) og lastet det da verten lukket for å dra hjem. Hva
    klienten gjorde etterpå, står i dens logg, som ikke er lest. G3 (se handlingene) og G4 (tilbake) er ikke godkjent.

**Steg 2: klienten styrer sine soldater** (bygget 02.12.2026, første del i bygg 193208Z og resten i 224314Z, ikke testet):
- Bygget:
  - Troppen deles én gang per oppdrag (`AssignClientUnits`): verten har de første soldatene i troppens rekkefølge,
    klienten resten, og den ekstra ved oddetall går til den som startet oppdraget (`bExtraSoldierToMissionStarter`).
    Et oppdrag som er startet sammen (steg 4), deles når det er i gang hos verten. Et oppdrag verten startet alene,
    deles bare med `bWatcherGetsSoldiers` (av som standard), når klienten kommer inn. Klienten får listen
    (`XComCoopOwners`).
  - Hos klienten veksler avspillingen mellom å vise (`Watching`) og å ta imot én ordre (`WaitForPlayerInput`, med
    opplæringsflagget på). Ordre tas imot når det er XCOMs tur (`IsXComTurn`: nyeste turstart eller turslutt i
    historikken), alt verten har sendt er vist, forrige ordres resultat har kommet, og en av klientens soldater kan
    handle (`ClientMayGiveOrders`). Moden velger soldaten (`OnOrderModeBegan`): den som handlet sist hvis den kan
    mer, ellers neste. `CoopSoldier` i konsollen bytter.
  - Det HUD-en sender inn, blir en ordre (`SubmitOrder`, `XComCoopOrder`): soldat, evne, hovedmål, flere mål, steder,
    sti og veipunkter, og indeksen den bygger på. Verten sjekker og utfører (`DoOrder`, `DoMoveOrder`) og svarer med
    grunn og sin indeks etterpå (`XComCoopOrderResult`). Klienten gir ikke ny ordre før oppdateringen opp til den
    indeksen er vist. Har kampanjen endret seg siden klienten tegnet stien, finner verten stien til samme rute på nytt.
  - Uten svar på `OrderTimeoutSeconds` får klienten gi ordre igjen.
  - **Co-op-panelet** (`XComCoop_UITacticalPanel`, til venstre på skjermen i oppdraget, hos begge). Klienten: en linje
    om hva som skjer, én knapp per egen soldat (spillets egne måter å bytte soldat på er av i ordremodus) og END TURN
    (steg 3). Verten: bare linjen (hvilke soldater som er klientens, hvem som er ferdig). Panelet spør økten med sin
    egen timer (`TacticalPanelInfo`); økten lager det ved å slå opp HUD-en (`EnsureTacticalPanel`). Konsollen gjør det
    samme: `CoopSoldier`, `CoopEndTurn`.
  - **Verten holdes unna klientens soldater** (`GuardHostSelection`, hvert bilde). Vertens eget spill lar spilleren
    bruke alle soldatene og velger neste som kan handle selv. Skriptet kan ikke hindre selve valget, så en soldat som
    er klientens, byttes straks ut med neste av vertens egne som kan handle, eller med ingen (ingen soldat under
    kontroll, som når den andre siden spiller). Bryter: `bHostKeepsOffClientSoldiers`. Gjelder mens klienten er inne i
    oppdraget, og mens den laster et oppdrag som er startet sammen (`ClientUnitsReserved`); etter et brudd styrer
    verten alle (`bTransferUnitsOnDisconnect`, kapittel 7).
  - **Handlingskø hos verten** (`OrderQueue`, `ProcessOrderQueue`): ordrene gjøres i den rekkefølgen de kom. Er
    vertens regler midt i noe eget (en flytting som regnes ut, en soldat som fortsatt går), venter ordren i opptil
    `OrderQueueSeconds` og prøves hvert bilde. Før ble den nektet med en gang.
  - Sender ikke HUD-en ordren (én om gangen, eller ikke klientens soldat), blir siktet stående åpent, slik
    opplæringen gjør det (`bTutorialMgrInvalidSubmission`, `KeepTargetingOpen`).
- Kommer det noe fra verten som klienten må se (fienden, en pod som våkner, turen som skifter, klientens egne
  soldater), avbrytes klientens ordremodus til det er vist. Til 04.12.2026 gjaldt det alt verten gjorde; vertens egne
  soldater avbryter den ikke lenger (se «Eget kamera per spiller»).
- Spillets egen Avslutt tur virker ikke hos klienten: reglene der kjører ingen tur, så `XGPlayer.EndTurn` slipper bare
  kontrollen. Knappen på panelet tar den tilbake.
- Kartleggingen bak:
- Der spillet avgjør om en handling legges inn (`X2GameRuleset.SubmitGameStateContext`): mens en avspilling går, er
  `AddNewStatesAllowed()` usann (`X2TacticalGameRuleset`), og handlingen kastes uten spor. Ett unntak: i opplæringen
  (`REPLAY.bInTutorial`) går den til `TUTORIAL.HandleSubmittedGameStateContext`. `TUTORIAL` er
  `XComTutorialMgr(GRI.ReplayMgr)`, så avspillingen må være av den klassen.
- Regelsettet kan ikke byttes ut: `XComTacticalGame.GetGameRulesetClass` er fast, og Highlander har ingen krok der.
  Klienten kan heller ikke gjøre handlingen selv og angre den: en taktisk handling vises med en gang, med klientens
  terningkast.
- Opplæringen gir spilleren kontrollen slik (`XComTutorialMgr.SetupForPlayerInputUsingFrame`): `TACTICALRULES.EndReplay()`
  (regelsettet går til `TurnPhase_Begin` og så `TurnPhase_WaitForTutorialInput`, som bare venter),
  `Visualizer_SelectUnit`, `SetInputState('ActiveUnit_Moving')`. Etter handlingen: `TACTICALRULES.ResumeReplay()` og
  `StepReplayForward`.
- Plan: `XComCoop_WatchReplayMgr` arver `XComTutorialMgr` (uten dens `PostBeginPlay` og `StartReplay`, som laster
  opplæringens merker). To moduser: se på (`bInTutorial` av) og gi ordre (`bInTutorial` på, tilstanden
  `WaitForPlayerInput`, `bIsTutorialAllowingControls`). `HandleSubmittedGameStateContext` sender handlingen til verten.
  Ordremodus når det er XCOMs tur, alt som har kommet er vist, og klienten har en soldat med handlinger igjen.
- Det opplæringsmodusen stenger, og svaret:
  - Evner og mål går bare hvis `IsNextAbility` og `IsTarget` sier ja: overstyres til alltid ja.
  - Flytting går bare i tilstanden `WaitForPlayerInput` (`XComTacticalController.PerformPath`).
  - Bytte soldat med Tab eller klikk er av (`Visualizer_CycleToNextAvailableUnit`, `XComTacticalInput` ved linje
    2846): moden velger neste soldat selv og trenger egne knapper for å bytte.
  - Tasten for å avslutte turen er av (`Back_Button`): egen knapp, hører til steg 3.
  - Ingen veipunkter (`XComPathingPawn`), zip-modus av, og pausemenyen er opplæringens. Må ses i spillet.
- Verten utfører: flytting med `XComTacticalController.GameStateMoveUnit` og stien fra klienten. Andre evner med
  `XComGameStateContext_Ability.ActivateAbility` på handlingen i regelbufferen (`GetGameRulesCache_Unit`), med
  hovedmål, flere mål, steder og sti fra klienten, slik `UITacticalHUD_AbilityContainer.ConfirmAbility` gjør. Treffet
  regnes ut når verten bygger konteksten (`BuildContextFromAbility`, `RollForAbilityHit`), så verten kaster terningen.
  Verten sjekker at soldaten er klientens og at evnen er tilgjengelig (`AvailableCode`).
- Kommandoen fra klienten: soldat, evne (objekt-ID, lik hos begge), hovedmål, flere mål, steder, sti og veipunkter.
- En klient som bare ser på et oppdrag verten startet alene, får ingen soldater (`bWatcherGetsSoldiers=false`); fase 6
  gjør det til forsterkninger.
- Usikkert til det er sett i spillet: om HUD-en kommer fram hos klienten i ordremodus, og om panelets knapper tar imot
  klikk på den taktiske HUD-en. Flytting ser ut til å gå samme vei som evner: opplæringens egen mottaker sjekker
  stien i det som sendes inn (`XComTutorialMgr.ValidateMovement`), så også flyttinger (`LatentSubmitGameStateContext`)
  kommer til `HandleSubmittedGameStateContext`.
- Testes alene med to kopier av spillet på én PC (`.scripts\two-copies.ps1`): den ene er vert, den andre kobler til
  127.0.0.1, og begge loggene ligger her (`Launch.log` og `Launch_2.log`). Ikke prøvd ennå.

**Steg 3: felles tur** (bygget 02.12.2026, bygg 224314Z, ikke testet):
- Turen slutter av seg selv når ingen XCOM-soldat kan gjøre mer. Det gjør spillet (`TurnPhase_UnitActions`), og det
  gjelder alle soldatene, uansett hvem som styrer dem.
- **Vertens Avslutt tur** er spillets egen: kontrolleren sender en «hopp over turen»-regel (`XGPlayer.EndTurn`,
  `eGameRule_SkipTurn`), som tar handlingene fra alle XCOM-soldatene. Ingen krok ligger foran den. Men reglene spør
  observatørene sine rett før hver handling gjøres om til en tilstand (`X2GameRuleset.SubmitGameStateContext`,
  `PreBuildGameStateFromContext`), og Highlander har åpnet listen over observatører for moder (issue #481). Moden
  legger inn sin egen (`XComCoop_TurnObserver`, i `OnPostTemplatesCreated`). Der holder økten regelen igjen
  (`OnPreBuildContext`) mens klientens soldater fortsatt kan handle og klienten ikke har trykket END TURN: regelen
  gjøres om til en type som ikke lager noen tilstand (`eGameRule_ClaimCover`), og trykket teller som vertens stemme.
  Verten står da uten soldat under kontroll til turen er over.
- **Klientens END TURN** er knappen på panelet (eller `CoopEndTurn`) og går som `XComCoopEndTurn` med XCOMs turnummer.
  Klienten kan fortsatt gi ordre etterpå.
- Når begge er ferdige, avslutter vertens spill turen på vanlig måte (`EndSharedTurn`, `PerformEndTurn`), så snart
  reglene kan ta det og alt så langt er vist. Ferdig = har trykket, eller har ingen soldat som kan handle. Verten
  sier fra til klienten hvem som har trykket (`XComCoopTurnState`), til panelet. Stemmene gjelder én tur
  (`VoteTurn`, spillerens turteller).
- En klient som har falt ut, holder ikke turen. En klient som fortsatt laster et oppdrag som er startet sammen, gjør
  det i opptil `TogetherStartWaitSeconds` (`WaitingForClientArrival`), så verten ikke avslutter første tur av vane.
- Nødutgang: `CoopForceEndTurn` hos verten avslutter turen uten å vente (den andre er borte fra tastaturet).
  `bSharedEndTurn=false` gir vertens Avslutt tur tilbake slik den var.
- Usikkert til det er sett i spillet: at en regel uten tilstand går stille gjennom reglene, og at verten får
  kontrollen tilbake som den skal når turen holdes og neste tur begynner.

**Steg 4: starte sammen fra troppvalget** (bygget 02.12.2026, bygg 224314Z, ikke testet):
- Troppvalget har en knapp øverst hos den som starter oppdraget: CO-OP: TOGETHER eller CO-OP: ALONE
  (`OnSquadSelectOpened`, `CoopTogether` i konsollen; `bMissionsTogetherByDefault`). Den vises når den andre spilleren
  er med i kampanjen. For oppdragene som krever begge (kapittel 7), er den låst på sammen.
- Oppdraget kjører alltid i vertens spill: verten regner ut alt (kapittel 1), og klientens spill viser det og gir
  ordre (steg 1–3). Kapittel 4 («på PC-en til den som startet det») gjelder oppdrag alene.
- **Verten starter:** meldingen om vertens oppdrag sier at det er for begge (`XComCoopHostMission`). Når vertens
  oppdrag er i gang og lytter, laster klienten det av seg selv i stedet for å vente på WATCH MISSION
  (`LinkToHostMission`, `bJoinHostMission`). Troppen deles fra første tur (`StartMissionServer`), og klientens soldater
  venter på klienten mens den laster.
- **Klienten starter:** klienten har valgt oppdraget og leder det i sin egen kopi av kampanjen fra troppvalget, som i
  fase 4. Når spilleren trykker LAUNCH (`WatchTogetherLaunch` ser det mens troppen går til Skyrangeren), ber klienten
  verten starte oppdraget i vertens spill, med troppen klienten valgte (`XComCoopTogetherAsk`). Det spilleren endret
  siden kampanjene skilte lag (utstyr i troppvalget), går først, som forespørsler (`SendForkRequests`).
  - Sier verten ja, forkaster klienten sin egen kopi og sin egen oppskyting (`AbandonLocalMission`: troppvalget tar
    veien ut som et avbrutt troppvalg, Skyrangerens flytur angres) og sier «gå» (`XComCoopTogetherGo`). Verten setter
    inn troppen og starter oppdraget slik spillets egen oppskyting gjør (`LaunchTogetherMission`:
    `PrepareTacticalBattle`, troppen, `ConfirmMission`), uten Skyrangerens flytur. Derfra er det et oppdrag verten
    startet sammen, og klienten får den ekstra soldaten.
  - Vertens kampanje er hele tiden den som gjelder, så ingenting må tas over etterpå (i motsetning til fase 4).
  - Kan ikke verten (ikke på Avengeren, troppen er endret), eller rakk klientens egen oppskyting for langt først,
    fortsetter oppdraget som klientens eget (fase 4). Verten gir opp ventingen etter `TogetherGoTimeoutSeconds`.
- Oppdragene som krever begge (Avenger-angrep, siste oppdrag), må startes av verten. Klienten får fortsatt nei når den
  velger et slikt (`BothPlayersMission`); Avenger-angrepene utløses uansett hos verten.
- Usikkert til det er sett i spillet: at oppskytingen hos verten virker fra hvor som helst på Avengeren og uten
  Skyrangerens flytur, at klientens avbrutte oppskyting rydder pent opp, og hvor knappen havner på skjermen.

**Steg 5: tilbake til Avengeren sammen** (bygget 02.12.2026, bygg 224314Z, ikke testet):
- Veien er den fra steg 1 og fase 4: verten lukker forbindelsen når oppsummeringen vises, klienten blir i oppdraget til
  verten er tilbake, kobler til av seg selv, sender det den holdt på med fra Avengeren før oppdraget, og får kampanjen.
- Nytt: når kampanjen meldes (`XComCoopCampaign`), forlater klientens spill oppdraget for overgangskartet før den kommer
  (`LeaveMissionForCampaign`, `bLeaveMissionBeforeCampaign`), og laster Avengeren derfra. Et oppdrags historikk som
  kom mens Avengeren gikk, krasjet spillet 02.12.2026; dette er samme forsiktighet den andre veien.
- Klienten ser ikke oppsummeringen og etterrapporten; den får en melding og venter i det ferdige oppdraget.
- Ryker forbindelsen mens klienten venter på overgangskartet på en historikk som aldri kommer, går den til hovedmenyen
  med grunnen (`LeaveTransitionMap`). Der er det verken HUD eller pausemeny.

**Slutten av et oppdrag** (gjennomgått 04.12.2026 fordi brukeren spurte om krasjet fra 02.12.2026 fortsatt kan skje;
bygg 222023Z, protokoll 15, ikke testet):
- **Ingen oppdrag er spilt ferdig med klienten inne i det siden 02.12.2026.** Begge oppdragene 03.12.2026 ble avbrutt.
  Alt under er lest ut av koden og av vertens logger.
- **Det som skjedde 02.12.2026** (bygg 173508Z, brukeren var vert, vennen så på; vertens logg, klokka 19:05):
  - Klienten hadde mistet forbindelsen (en for stor melding, rettet i 185733Z). Den koblet til igjen 1,5 s etter at
    oppdraget var ferdig, og ba om å se på. Verten sendte det ferdige oppdraget (3039 tilstander).
  - Klienten bekreftet aldri at oppdraget kom. De andre gangene den kvelden tok det rundt 2 s. Livstegnene dens kom
    likevel hvert 2. sekund uten opphold, så spillet dens gikk og sto på samme kart.
  - 14 s senere lukket verten forbindelsen for å dra til Avengeren. Klientens spill sendte fortsatt på den døde
    forbindelsen da verten lyttet igjen på Avengeren 40 s senere, og etter tidsavbruddene hos verten å dømme i
    1 min 46 s i alt. Vertens nye tjener tok pakkene for en ny forbindelse og svarte på dem, så forbindelsen ble aldri
    stille nok til at klientens spill lukket den selv. Ingen sa noe på den.
  - Så ble klientens spill borte og kom ikke tilbake den økten. Om det krasjet eller ble lukket, står ikke i vertens
    logg. Klientens logg er aldri lest.
- **Rettet før denne gjennomgangen:** verten sender ikke et oppdrag som er ferdig (`HandleWatchRequest`, 185733Z), de
  for store meldingene er delt opp (185733Z), og klienten forlater oppdraget før kampanjen kommer (steg 5, 224314Z).
- **Nytt i 222023Z, alt hos klienten:**
  - **Vakt over forbindelsen** (`WatchHostLink`, i livstegnet). Har verten ikke sagt noe på `HostSilenceTimeoutSeconds`
    (70 s, over spillets egne 60), regner klienten forbindelsen som lukket: tilstanden skifter som ved et vanlig brudd
    (`HandleConnectionClosed`), forbindelsen tas ned, og klienten kobler til igjen selv. Etter at verten har sagt at
    oppdraget er ferdig, er grensen `MissionOverSilenceSeconds` (12 s), så den døde forbindelsen er borte før verten
    lytter igjen på Avengeren.
  - **En varslet historikk som ikke kommer.** Har verten varslet en kampanje eller et oppdrag som ikke er kommet innen
    `CampaignTransferTimeoutSeconds` (60 s, talt i livstegn), gjør klienten det samme.
  - **Overgangskartet kan ikke bli stående** (`WatchOwnTransition`, i `GlobalTick`). Slutter økten mens klienten står
    der eller er på vei dit, eller har verten ikke sagt noe på `TransitionMapWaitSeconds` (300 s), går klienten til
    hovedmenyen med grunnen. Før kunne et brudd i samme bilde som kartet ble åpnet, etterlate klienten der for godt.
  - **Brudd mens klienten står i oppdraget og kobler til igjen**, eller venter på oppdraget en gang til: den blir
    stående og prøver igjen selv (`EndTacticalWatch`). Før sluttet økten, og spilleren sto i et oppdrag som sto stille.
  - **De siste skuddene vises.** Verten sier at oppdraget er ferdig idet den bygger tilstanden som avslutter kampen
    (`ELD_Immediate`), så beskjeden kommer før oppdragets siste rammer. Avspilleren stoppet så snart ingenting var
    igjen å vise, altså ofte før skuddet som avgjorde oppdraget var kommet. Nå stopper den når tilstanden som avslutter
    kampen er vist (`MissionEndFrameIn`), eller når forbindelsen er lukket. Meldingen om at oppdraget er ferdig, vises
    først da (`OnWatchOver`).
- **Funnet i spillets kode, ingen endring nødvendig:**
  - Rammen som avslutter kampen gjør ingenting i en avspilling utenom utfordringsmodus (`XComReplayMgr.HandleGameState`).
    Klientens regelsett står i `PerformingReplay` og går aldri til `EndTacticalGame`.
  - Var en Chosen med, viser spillet først `UIChosenMissionSummary` og så `UIMissionSummary`, så verten lukker
    forbindelsen på samme sted.
  - Siste oppdrag og Lost and Abandoned har ingen oppsummering. Der drar verten hjem med `open`
    (`NextSessionCommand`; `bUseSeamlessTravelToStrategy=false` gjør `servertravel` om til `open`), som setter
    `TravelURL`, så `CloseMissionForTravel` skal lukke forbindelsen. Ikke prøvd.
  - Er laget slått ut, viser spillet `UICombatLose` i stedet for oppsummeringen. Avslutt der er `disconnect`. Ta
    oppdraget på nytt er spillets `RestartLevel`, som er maskinkode: om den setter `TravelURL`, er ikke kjent. Derfor
    lukker verten forbindelsen allerede når den skjermen vises (`XComCoop_UICombatLoseListener`, ny i 222023Z), som
    ved oppsummeringen. Et oppdrag som tas på nytt, lytter igjen når første tur begynner, og klienten kobler seg på.
  - Overgangskartet starter aldri en kamp, uansett hvilken historikk som ligger der (`bDropshipLaunch` settes av
    kartnavnet alene).
- **Sett i loggene:** 03.12.2026 gikk klientens spill fra oppdraget til hovedmenyen midt i andre oppdrag, og koblet til
  igjen 6 s senere. Forbindelsen ble lukket først etter kartbyttet, så det ser ut til at klientens spill tåler å
  forlate oppdragskartet med forbindelsen åpen. Vertens spill gjør ikke det (krasjet 03.12.2026).
- **Ikke sett i spillet, og første ting å se etter i neste test:** hele veien hjem hos klienten. Linjene i klientens
  logg, i rekkefølge: «... mission is over», «the last of ...'s mission has been shown», «the mission is over (N
  updates ...)», «trying to join ... again by itself», «leaving the mission for the transition map», «campaign
  received», «loading the host's campaign». Kommer «taking the connection for closed», var det vakten som reddet det.

**Meldt av en spiller på Workshop** (05.12.2026; bygg 203901Z, protokoll 15, ikke testet):
- **Meldingen:** alt virker på Avengeren, men når verten starter et oppdrag, blir vennen stående «in the ship» og kommer
  aldri med. Senere samme kveld skrev han til brukeren: han er selv verten, CO-OP sto på i troppvalget, spillet
  krasjer ikke, og vennen blir stående «som om han ble avvist». **Årsaken er ikke kjent.** Det finnes ingen logger, og
  mod-listen er ukjent.
- **At vennen følger med av seg selv, er aldri endret.** Det kom i 224314Z (steg 4) og gjelder fortsatt. Bare et
  oppdrag startet med CO-OP: ALONE gir vennen en knapp i stedet (WATCH MISSION).
- **Tidene da det virket** (vertens logg 03.12.2026): verten lyttet igjen 13,6 s etter at oppdraget startet, og
  klientens første forsøk kom 15 s etter starten (`RejoinRetrySeconds`), så det traff med en gang. Med lengre lasting
  hos verten treffer de første forsøkene ingen; at senere forsøk da når fram, er sett på Avengeren (01.12.2026, etter
  7 minutter), ikke i et oppdrag.
- **Workshop har koden fra 224314Z.** Steams egen logg (`<Steam>\logs\workshop_log.txt`) viser hver opplasting; den
  siste er 04.12.2026 kl. 01:18. Der virket oppdrag sammen 03.12.2026, mellom to PC-er med bare Highlander og denne
  moden. Andre spillere har andre mod-er, større kampanjer og lengre lasting. Ingenting av det er prøvd.
- **To svakheter på denne veien, rettet i 203901Z:**
  - **Bare én beskjed sa at oppdraget var for begge** (`XComCoopHostMission`), og den går ut i samme bilde som verten
    lukker forbindelsen. Kom den ikke fram, eller var forbindelsen alt brutt, koblet klienten seg på oppdraget og ble
    stående på Avengeren med tilbud om å se på. Nå sier verten det også når den svarer fra oppdraget
    (`XComCoop_CompatInfo.bMissionForBoth`, sist i formatet, satt i `SendCompat`), og klienten går dit selv
    (`CheckCompat`). Loggen hos klienten: «says its mission is for both players».
  - **Skjermlytterne var satt til én skjermklasse.** Har en annen mod byttet ut skjermen (et annet troppvalg er
    vanlig), regnes den etter det moddere melder ikke som klassen den erstatter, og lytteren går aldri av. Hos verten
    betyr det ingen knapp og ingen deling av troppvalget. Hos klienten betyr det at verken spørsmålet til verten eller
    sperren på troppvalget slår til, så klienten kan starte et oppdrag i sin egen kopi av kampanjen. Nå lytter alle
    lytterne på alle skjermer og sjekker typen selv (CLAUDE.md). Et troppvalg fra en annen mod deles ikke
    (`ShareSquadSelect` sjekker `Screen.Class`): plassene, låsen og klientens kopi bygger på spillets egen skjerm.
    Troppen deles da når oppdraget starter, som før steg 6.
- **Trengs for å finne årsaken:** hvem som var vert, hva vennens skjerm viste, mod-listen, og `Launch.log` fra begge.
  I vertens logg: «the mission is for both players» eller «ours alone», og «listening during the mission». I
  klientens: «is on a mission ... for both players», «trying to join ... again by itself», «loading it here».

**Testen 05.12.2026** (bygg 203901Z hos begge, brukeren var vert, vennen klient over Hamachi; vertens logg er lest,
klientens finnes ikke; rettingene er bygg 214258Z, protokoll 15, ikke testet):
- **Virket, sett i vertens logg for første gang:**
  - Troppvalget sammen (steg 6): vennen fylte 2 av 4 plasser, utstyrte en soldat, meldte seg klar, og fikk de to
    soldatene i oppdraget.
  - `XComCoop_XGPlayer` er i bruk («the game's player object is the co-op one»), og verten måtte aldri få en av
    klientens soldater tatt fra seg igjen (`GuardHostSelection` slo ikke til én gang).
  - Alle 13 ordrene fra klienten ble utført: flytt, skudd, sverd og granat.
  - Veien hjem: oppdraget endte 893 s, verten lyttet på Avengeren 958 s, klienten koblet til 964 s og var på Avengeren
    973 s, og fortsatte å bygge derfra.
- **Meldt av brukeren, og hva som er gjort:**
  - **Tab bytter ikke soldat hos klienten, og boksen til venstre er uønsket.** Spillet tar ikke imot bytte av soldat
    eller avslutt tur så lenge det finnes en opplæringsbestyrer (`XComTacticalController.
    Visualizer_CycleToNextAvailableUnit`, `XComTacticalInput.Back_Button`, `ClickSoldier`), og klientens avspiller er en.
    Nå ber økten skjermstakken om tastene taktisk HUD ville fått (Highlander #501, `SubscribeToOnInputForScreen`) og
    gjør det selv (`OnTacticalHudInput`): Tab, venstre Shift, musetast 4 og 5 og skulderknappene bytter mellom
    klientens egne soldater; Backspace, End og Select er klientens «ferdig med turen». Avslutt tur-knappen på spillets
    HUD går samme vei (`XComCoop_XGPlayer.EndTurn`). Panelet er slått av (`bTacticalPanel=false`); meldingene om turen
    kommer som bannere. Å klikke på en soldat for å velge den virker fortsatt ikke.
  - **Granaten skadet ingen.** En evne som siktes på et sted, har ingen mål i reglenes liste. Verten fant derfor
    ingen plass å legge klientens treff i og sendte ordren uten dem (`DoOrder`), og spillet tar da ingen mål
    (`ActivateAbility_Internal`): granaten sprengte, men ingen ble truffet. Nå legges treffene i første plass, slik
    spillets egen HUD gjør (`ConfirmAbility`).
  - **Kameraet følger ikke egne soldater, hos noen av dem.** Lest ut av koden, ikke sett: hos klienten velger
    spillet soldaten på nytt når et flytt begynner i en avspilling (`X2Action_MoveBegin.Init`), og hvert valg tar
    kameraene fra alt som vises. Vakten mot det (`GuardActions`) kom først etter at rammene var lagt inn, og de
    første handlingene kjører mens de legges inn. Nå står opplæringsflagget oppe mens rammene legges inn
    (`StepHostFrames`; ikke ved evakuering). Flagget «spilleren byttet soldat mens noe ble vist» sto dessuten oppe
    for godt hos klienten, og hos verten nesten hele tiden når klienten ga ordre; da blir kameraet ikke stående hos
    soldaten når handlingen er ferdig. Hos klienten tas det nå ned for hver oppdatering, hos verten settes det bare
    når ingenting av vertens eget vises (`AnythingLoudShown`). Kameraet som følger den andre spillerens flytt,
    tas av igjen om det alt var satt opp (`QuietOtherPlayersActions`).
  - **Fire Weapon grått hos klienten.** Årsaken er ikke funnet; klienten skjøt to ganger i oppdraget, så det
    gjelder ikke alltid. Knapperaden tegnes bare på nytt av spillet der en tur går, og det gjør den ikke hos
    klienten. Nå tegner moden den når ordrene begynner og når alt er vist (`RefreshHudForOtherPlayer`). Trenger
    klientens logg, eller å vite når knappen er grå.
  - **Klienten henger etter.** Vertens logg: 71 oppdateringer i oppdraget, bekreftet etter 0,3–2,5 s (median 1,0 s;
    på Avengeren 0,1 s), og hver gikk ut 0,5 s etter endringen. Nå går de ut etter 0,1 s i oppdrag
    (`MirrorSendDelayTacticalSeconds`), og med en gang etter en ordre fra klienten (`MirrorSendNow`). Hvorfor
    overføringen selv tar rundt ett sekund i oppdrag, er ikke kjent. Verten venter fortsatt på kvittering før neste
    oppdatering, så klienten ser fiendens trekk et øyeblikk etter verten.
  - **Klienten fikk ikke «mission lost» og trodde spillet sto fast.** Klientens spill avslutter ingenting selv.
    Nå står en boks på skjermen fra oppdragets siste rammer er vist til kartet forlates: resultatet med spillets
    egne ord, og at spillet følger verten hjem (`XComCoop_UIMissionResult`). Spillets egen oppsummering og
    Skyranger-scenene (lasteskjermene til og fra oppdraget, etterrapporten) får klienten fortsatt ikke; det er
    ikke bygget.
  - **Lang vei hjem.** Klienten sto 80 s i det ferdige oppdraget, hvorav 55 s var vertens egen vei gjennom
    «mission lost» og etterrapporten. Klienten prøver nå å koble til hvert 5. sekund (`RejoinRetrySeconds`, før 15).
  - **«Watching»-linjen manglet på Avengeren etterpå.** Årsaken er ikke kjent; speilingen og klientens handlinger
    virket. Linjen lages nå først når HUD-en er ferdig laget, og lages på nytt om den aldri kommer opp
    (`UpdateWatchBanner`).
- **Andre økt samme kveld (22:46–23:07): klienten hadde fortsatt det gamle bygget.** Verten hadde 214258Z, men
  loggen sier «1 warnings» ved hver tilkobling, og opplastingen til Workshop var ferdig 22:45:57, sekunder før økten.
  Steam henter ikke en oppdatering mens spillet går. Alt som er rettet hos klienten (tastene, boksen, kameraet,
  knapperaden, resultatboksen) var derfor ikke med, og er fortsatt ikke prøvd. Vertens del var med: granaten gikk ut
  med målene sine («2 more targets»), og oppdraget ble vunnet og veien hjem virket igjen.
- **Meldt etter andre økt, rettet i 222051Z (ikke testet):**
  - **Skyteknappen er grå hos klienten selv om den sikter på en fiende.** Funnet: med opplæringsflagget oppe gjør
    spillet knappen grå etter hver oppdatering av skudd-HUD-en, med mindre opplæringen ba om akkurat det skuddet
    (`UITacticalHUD_ShotHUD.Update` ender i `HideShine`, som slår den av). Flagget er oppe hele tiden klienten gir
    ordre. Nå setter moden knappen selv etter spillets egen regel (`KeepShotButtonEnabled`). Det var altså knappen i
    skudd-HUD-en, ikke ikonet i knapperaden.
  - **Verten får ikke skutt med mellomrom.** Knapperaden tar ikke taster for soldaten som sist brukte den mens noe
    som helst vises (`CanAcceptAbilityInput`), og med en klient som gir ordre vises det noe nesten hele tiden. Nå
    slippes tastene til igjen når bare klientens soldater vises (`FreeHostAbilityKeys`). Lest ut av koden.
  - **Begge skjøt på samme fiende; klientens kamera eller soldat hang.** Vertens logg: ordre 17, «REFUSED,
    TargetGone». Siktet gir kameraet over skulderen og siktestillingen videre til skuddet som skal vises, og bare
    det skuddet tar dem ned. Når ordren avvises, kommer det ikke noe skudd. Nå tar moden dem ned (`ReleaseRefusedAim`).
  - **Klienten kan starte skanning, men ikke stoppe den.** Forespørselen var bare «start». Nå sender klienten «stopp»
    når den trykker mens vertens klokke går i skannefart (`bFlag` på `Scan`, `StopScan`).
  - **Forsinkelsen vokser utover i oppdraget.** Målt i begge loggene: bekreftelsen kom etter 0,3–0,7 s i starten av
    oppdraget og 1,5–2,4 s etter 1500–2000 rammer. På Avengeren rett etter oppdraget (historikken er da pakket
    sammen) 0,1 s, før oppdraget 0,4–0,6 s. Tiden følger altså hvor mye historikk som ligger åpen, ikke hvor mye
    som er nytt. Hvem som bruker tiden, er ikke kjent. Gjort nå: sammenligningen etter hver oppdatering leser ikke
    lenger hele historikken i oppdrag (`MirrorFingerprint`), og loggen sier hvor lang tid verten bruker på å gi fra
    seg oppdateringen og hvor lang tid klienten bruker fra varselet til rammene er inne. Hjelper ikke det, må
    oppdrag sendes på en annen måte enn spillets «delvise historikk», og det må prøves ut steg for steg.
  - **Klienten fikk ikke filmen etter Alien Biotech.** Spillet starter historiefilmene bare hos verten. Nå sier
    verten fra når en slik film starter, og klientens spill spiller den samme (`WatchStoryFilms`, `HandleFilm`,
    `bClientGetsStoryFilms`).
- **Skyrangeren og etterrapporten hos klienten** (bygget 05.12.2026 sent, bygg 225610Z, protokoll 15; lest ut av
  spillets kode og **ikke testet**, verken alene eller med to spillere):
  - **Skyrangeren på vei til oppdraget.** Før ventet klienten på Avengeren til vertens oppdrag lyttet, og passerte
    så overgangskartet på noen sekunder med lastefilmen over. Nå går klienten dit med en gang verten starter et
    oppdrag for begge (`HandleHostMission` → `RideSkyranger`), og scenen spillet viser der under sine egne
    lastinger, settes opp for hånd (`TrySkyrangerScene`): flyturen, troppen i setene
    (`XComPlayerController.SetupDropshipMatinee`, som leser `XComHQ.AllSquads`; er den tom hos klienten, settes
    soldatene verten nevnte ved starten, `SeatMissionSquad`) og oppdraget på skjermen i kabinen
    (`XComCoop_UIDropShipBriefing`, som leser `XComHQ.MissionRef` i stedet for kampdataene, for de lages i
    vertens spill). Resten er som før: klienten finner vertens oppdrag selv (`AutoRejoin` går også der), ber om
    det (`LinkToHostMission`) og åpner det (`EnterCampaign`).
    - Verten er taus så lenge spillet dens laster, så ventingen i Skyrangeren har sin egen grense
      (`SkyrangerWaitSeconds`, 15 minutter) før klienten gir opp og går til hovedmenyen.
    - Av: `bClientRidesSkyranger=false`. **Vertens innstilling gjelder for begge** (den sendes med meldingen om
      oppdraget), så verten kan slå det av alene. Da venter klienten på Avengeren som før.
  - **Etterrapporten med Skyrangeren som lander.** Spillets `UIAfterAction` holder både landingen på Avengeren og
    rapporten. Klienten får en kopi (`XComCoop_UIAfterAction`) når den er tilbake på Avengeren etter et oppdrag i
    vertens spill (`OnLoadedToStrategy` → `NoteAfterActionDue`, vist fra vakten med `TryShowAfterAction` når
    Avenger-oversikten står klar).
    - Verten er ferdig med sin egen rapport før klienten får kampanjen, og da har vertens spill tatt døde og
      sårede ut av `XComHQ.Squad` og nullet `XComHQ.MissionRef`. Kopien leser derfor hovedkvarteret slik det var
      i historikkbildet før det (`FindAfterActionFrame`: bildet før endringen «After Action» som inneholder
      hovedkvarteret). Finnes ikke det bildet i kampanjen som kom, vises ingen rapport.
    - Kopien endrer ingenting i kampanjen: ingen spilltilstand lages. Continue lukker bare skjermen og setter
      Avengeren tilbake. Utelatt: skjermen med byttet etterpå (den legger byttet i lageret), stemmene under
      oppstillingen (de settes i gang av spilltilstander), bildene av falne, og forfremmelse fra rapporten
      (knappen sier at det gjøres i Armory).
    - Kommer landingsscenen aldri til «vis kortene», vises rapporten likevel etter `AfterActionSceneSeconds`.
    - Av: `bClientGetsAfterAction=false`, og vertens innstilling gjelder for begge.
  - **Det som skal ses etter i første test:** kommer klienten inn i oppdraget som før når den har sittet i
    Skyrangeren; sitter soldatene i setene; står det riktig oppdrag på skjermen; kommer rapporten opp på
    Avengeren med riktig tropp, og kommer klienten tilbake til Avenger-oversikten med Continue.
- **Testen 06.12.2026** (15:42–15:57, begge på 225610Z, lest fra vertens logg; klientens logg mangler):
  - **Virket:** klienten koblet seg til oppdraget 0,2 s etter at verten lyttet, og hadde lastet det 6,7 s senere.
    Den sto altså klar på overgangskartet (`RideSkyranger`). Om scenen i Skyrangeren ble vist, er ikke bekreftet.
    Klienten ga 16 ordre (flytt, skudd, granat, sverd, lading), alle utført, ingen avvist.
  - **Krasj hos verten etter ti minutter i oppdraget.** Lesefeil på adresse 0xE0 (nullpeker) i `XCom2.exe+0x4ce235`,
    i en annen tråd enn spilltråden (tråd 3 av 87; spilltråden skrev videre i loggen i tre sekunder etterpå). Det
    skjedde idet en AI-spiller begynte å handle (turen gikk videre 0,1 s før). Adressen finnes ikke i noen av de
    tolv eldre krasjdumpene, som alle er i spilltråden. Årsak ukjent.
  - **Ingen autosave ble skrevet den dagen**, verken før oppdraget eller ved de ni turstartene. Spilleren hadde slått
    av autosave selv. Dagen før skrev spillet autosave ved hver turstart, også i oppdrag sammen.
  - **Forsinkelsen er målt.** Verten bruker 20 ms på å gi fra seg en oppdatering ved 2000 bilder og 75 ms ved 3700.
    Klientens spill bruker 0,3–0,5 s og 0,9–1,0 s fra varselet til bildene er inne. Oppdraget startet på bilde 1946,
    for strategidelen av historikken følger med inn i oppdraget, og vokste med om lag 180 bilder i minuttet.
    Spillets delvise historikk er en binær forskjell mot hele historikken slik den sist ble sendt
    (`BaseHistoryData`, `eGDT_HistoryDelta`), og mottakeren tar den imot som en hel historikk
    (`ProcessIncomingHistory`). Arbeidet hos mottakeren følger derfor historikkens lengde, ikke det som er nytt.
    Om tiden går med på linja eller i klientens spill, er ikke skilt ennå.
  - **Skudd samtidig:** vertens spiller måtte vente på klientens skudd før sitt eget ble vist. Spillet legger det en
    ny handling viser, etter alt som allerede vises; bare spillerens flytt starter med en gang
    (`bVisualizationOrderIndependent`).
  - **«Bare Resisted» på mind control:** moden rører ikke terningkastene. Testen avgjøres i vertens spill.
  - **Bygget etter testen, bygg 151914Z (ikke testet):**
    - **En spillers egen handling vises ved siden av den andre spillerens** (`ShowSideBySide`, fra
      `OnPreBuildContext`, `bPlayersActSideBySide`): en evne spilleren selv har valgt, får spillets merke for å
      starte med en gang når alt som vises er det den andre spilleren har bestilt, og ikke gjelder de samme
      enhetene (soldaten, målet, de andre den treffer). Fiendens tur, reaksjonsskudd, filmer, samme spillers
      handlinger etter hverandre og to handlinger mot samme enhet går som før.
    - **Måling som skiller linja fra klientens arbeid:** verten logger hvor mange byte og deler hver oppdatering
      er (`OutDataSize`), og klienten melder med bekreftelsen hvor lenge bildet som tok imot oppdateringen hadde
      kjørt, og når nettverkslaget sist fikk mer av den (`WatchIncomingUpdate`, `HandleWatchUpdate`).
    - **Forsøk: oppdragets bilder ett og ett** (`CoopFrameSync 1` i vertens konsoll, `bFrameSync` i ini-en, står
      av). Verten sender hvert nytt bilde som en egen spilltilstand (`SendGameState`, som spillets flerspillerlobby
      bruker for en spillers utrustning), og klienten legger dem i historikken selv (`HandleReceiveGameState`).
      Hva spillets nettverkslag gjør med en slik tilstand hos mottakeren, er ikke kjent. Klienten melder hvordan
      det gikk med hver bekreftelse. Går det galt, eller slås det av midt i et oppdrag, sender verten oppdraget på
      nytt som helhet (klientens spill laster det én gang til), og resten går på spillets egen måte: spillets
      nettverkslag teller selv hvilke bilder mottakeren har, og har ikke sett de som gikk ett og ett.
- **Andre økt 06.12.2026** (16:21–16:32, begge på 151914Z, lest fra vertens logg og krasjdumpen):
  - **Samme krasj igjen, og årsaken er modens.** Samme adresse (`XCom2.exe+0x4ce235`, lesing av 0xE0), igjen i en
    annen tråd enn spilltråden, og begge gangene mens spilltråden sto i modens `SendPartialHistory`, en tidel etter
    at fiendens tur hadde begynt med et trekk. Begge gangene telte historikken én tilstand mer enn nyeste indeks
    («frames=3317» ved indeks 3315). Spillet bygger trekk som kan avbrytes i en egen tråd
    (`X2GameRuleset.LatentSubmitGameStateContext`, `BuildingLatentGameState`), og nekter selv å lagre mens det
    pågår (`X2TacticalGameRuleset.IsSavingAllowed`). Å sende historikken leser den på samme måte. Oppdateringene i
    oppdrag gikk ut 0,1 s etter en endring fra 05.12 (før 0,5 s), og det er akkurat da turens første trekk bygges.
    **Rettet:** verten venter med å sende mens reglene bygger (`HistoryBeingBuilt`, `SendWhatWaited` fra
    `TacticalFrame`), både oppdateringer og hele oppdraget. Selve krasjet ligger i spillets egen kode; at de to
    møttes, er lest ut av to logger og to dumper.
  - **Målingene kom:** en oppdatering etter spillets egen måte var 264–306 KB i 430–500 deler ved 3300 bilder, for
    noen få nye bilder. Av klientens 0,5–0,8 s gikk 0,3–0,6 s med til at dataene kom fram og om lag 0,2 s i bildet
    som tok dem imot. Det er altså mest overføring. Forsøket med bilder ett og ett (`CoopFrameSync 1`) ble ikke prøvd.
  - **Hvorfor oppdateringene vokser** (regnet ut av vertens logg etterpå): størrelsen følger antall bilder siden
    historikken sist ble sendt i sin helhet, ikke det som er nytt. Med ett til fire nye bilder var en oppdatering
    43–81 KB rett etter at oppdraget ble sendt, 65–78 KB 170–190 bilder senere og 108–148 KB 600–740 bilder senere.
    Tilpasset alle 62 oppdateringene i oppdraget: om lag 44 KB + 180 byte per bilde siden hele historikken + 1,6 KB
    per nytt bilde (R² 0,78). På Avengeren var stigningen den samme. Spillets delvise historikk regner altså
    forskjellen mot noe som vokser med alt siden siste hele sending, trolig grunnlaget `BaseHistoryData`.
    Loggen sier fra 06.12.2026 hvor stort grunnlaget er og hvor langt nettverkslaget regner den andre siden
    (`NetBaseInfo`), så neste test viser om grunnlaget står stille. Bilder ett og ett sender bare det nye.
  - **Skudd side om side virket én gang i loggen** («StandardShot by soldier 445 is shown beside 5 of ALIEN 2's
    actions»); spilleren sa det gikk jevnere.
  - **«Echo2k's game did not do that» hos klienten: funnet og rettet.** Verten sendte årsaken som tekst, og et
    tomt navn blir teksten «None», ikke «». Klienten sammenlignet med «», så **hver ordre verten utførte ble lest
    som avslått** siden steg 2 ble bygget: meldingen kom hver gang, siktets kamera og stilling ble tatt ned under
    skuddet som skulle vises (`ReleaseRefusedAim`), og neste ordre ventet ikke på resultatet. Verten sender nå «»
    for utført, og klienten godtar også «None» (`AnswerOrder`, `HandleOrderResult`). De andre svarene (forespørsler,
    oppdrag) har et eget ja/nei-felt og var ikke rammet.
  - **«OPPONENT LEFT» hos klienten ved oppdragets start:** spillets egen flerspillermelding. Klienten dro til
    Skyrangeren i samme øyeblikk som vertens melding kom, og hørte vertens lukking av forbindelsen først på
    overgangskartet, med en ny spillerkontroller som ennå ikke overså nettverksmeldinger. **Rettet:** klienten
    venter `SkyrangerLeaveSeconds` på Avengeren, tar ned resten av forbindelsen og drar så (`LeaveForSkyranger`).
    Lest ut av spillets kode.
  - **Mind control «bare Resisted»:** spillets egne tall. Sektoidens Mindspin treffer med 75 + psi (40) − soldatens
    vilje prosent, og av fem utfall er bare det øverste mind control, og det veies ned når viljen er høyere enn
    psi. Med vilje 50 er det om lag 65 % treff og 10 % mind control per forsøk; med vilje 70 er det 45 % og 4 %.
  - **Nedslippet fra Skyrangeren hos klienten** (ønsket i samme melding, bygget, ikke testet): moden spiller
    spillets egen film etter innlastingen, i XCOMs første tur (`XComCoop_WatchReplayMgr`, tilstanden `DropIn`).
    Filmens kart strømmes inn som spillet gjør det (`StreamDropInMaps`), og de tre handlingene spillet legger sist
    i oppdragets første bilde bygges av en kontekst som ikke ligger i historikken (`XComCoop_DropInContext`) og
    legges inn for visning (`BuildDropIn`). Vertens bilder venter i historikken til filmen er over. Filmen bruker
    egne figurer, så troppen står der vertens spill har den etterpå. Av: `bClientGetsDropIn=false` (vertens
    innstilling gjelder for begge).
- **Tredje økt 06.12.2026: to kopier på én PC** (17:28–18:11, bygg 161111Z, brukeren spilte begge; kopi to var
  verten). To kopier av spillet kan nå kjøre samtidig (`.scripts\two-copies.ps1`, se notatet i skriptet).
  - **Virket:** troppvalget delt, Skyrangeren på vei inn med soldatene i setene, ordre uten «did not do that»,
    skudd side om side (én gang i loggen), etterrapporten hos klienten med riktig tropp (men først når verten var på
    Avengeren), og det lange oppdraget i tre deler (Lost and Abandoned) fulgte klienten gjennom alle kartbyttene.
  - **Funnet og rettet i bygg 172702Z (ikke testet):**
    - *End Turn-knappen hos klienten gjorde ingenting.* Spillets knapper nederst til venstre (forrige/neste
      soldat, End Turn) spiller bare en feillyd mens en opplæring går (`UITacticalHUD_MouseControls.OnAccept`), og
      klientens spill viser vertens oppdrag med en opplæringsbehandler. Klienten sendte aldri «avslutt tur» i hele
      økta. Nå bytter moden ut kontrollen (`XComCoop_UITacticalHUD_MouseControls`, `ModClassOverrides`), og de tre
      knappene gjør det tastene gjør (`OnClientHudButton`).
    - *Klienten kunne ikke flytte neste soldat før den første sto stille, og ikke trykke Tab mens en løp.*
      Klienten tok bare ordre når ingenting av dens egne handlinger vistes. Nå gjelder spillets egen regel: ordre
      under flytting, ikke under det som stopper handlinger (skudd, filmer, en pod som våkner:
      `VisualizerBlockingAbilityActivation`). Soldaten som går, beholder kameraet til den er fremme eller spilleren
      trykker Tab (`DeferredSelectID`, `TickOrderMode`). Bryter: `bClientOrdersDuringMoves`.
    - *Slutten av oppdraget kom ikke fram* (boksen sa «WATCHING», ikke «MISSION COMPLETE»). Verten lukket
      forbindelsen idet oppsummeringen kom, 8,5 s etter siste oppdatering, og bildene etter, med det som avslutter
      kampen, ble aldri sendt. Nå holdes forbindelsen åpen mens oppsummeringen står (`OnMissionSummaryShown`), og
      lukkes når den går (`EndMissionServer` fra `OnRemoved`). Bryter: `bHostKeepsMissionOpenOnSummary`.
    - *Forbindelsen falt og verten tok klientens soldater* (det lange oppdraget). Filmen CIN_XP_27_Big_Bang (Bink,
      14 s) stopper spillet helt mens den spiller, hos verten og hos klienten til hver sin tid. Verten sendte en
      oppdatering på om lag 300 KB inn i klientens spill mens det sto stille, og nettverkslaget lukket
      forbindelsen; verten tok den for tapt og tok over soldatene. Nå holder verten igjen oppdateringene når den
      ikke har hørt fra klienten på `MirrorHoldSilenceSeconds` (5 s), og sender dem når klienten svarer igjen
      (`OtherSideSilent`).
    - *Nedslippet fra Skyrangeren ble aldri vist.* Filmens kart ble strømmet inn, men tilstanden for nedslippet
      kjørte aldri (årsaken er ikke funnet). Nå kjører nedslippet inne i tilstanden `Watching` (`TickDropIn`), som
      beviselig går, med logglinjer for hvert steg. Det samme gjelder filmen med Volk og Reaperne i Lost and
      Abandoned: det er det oppdragets nedslipp (CIN_XP_LA_Reaper_Reveal).
    - *Ingen stemme i Skyrangeren hos klienten.* Klienten spiller nå en av oppdragets replikker for Skyrangeren,
      valgt slik spillet velger (`PlaySkyrangerVoice`, bryter `bSkyrangerVoice`). Verten og klienten trekker hver
      sin.
  - **Forklart, ikke feil i moden:** «OPPONENT LEFT» var rettet i bygget de brukte (kom ikke igjen). Lost and
    Abandoned tar to tropper; den andre (klientens) er ikke på kartet i første del, så klienten hadde ingen
    soldater som kunne handle der, og i andre del bare sine to mens verten hadde Mox. Nå lånes soldater (ønske 3).
  - **Ønskene fra brukeren 06.12.2026, bygget samme dag** (bygg 174540Z for ønske 1, alle i bygg 182152Z; ingen er
    testet, alt er lest ut av spillets kode). Brukeren godtok at det klientens skanning bringer, kan komme opp hos
    verten midt i Armory (ønske 7).
    1. **Slutten av oppdraget likt hos begge.** Når bildet som avslutter kampen er vist, viser klienten spillets
       egen oppsummering (`XComCoop_UIMissionSummary`, uten plakatknappen; Continue lukker den bare), og reiser så
       til Skyrangeren (`RideHome`) med skjermen for hjemturen (`XComCoop_UIDropShipBriefingEnd`: resultatet, mest
       skade, lengst gått, replikken) og troppen i setene med ansiktene spillet velger for resultatet. Verten lytter
       igjen så snart Avengeren går (`ListenWhenAvengerRuns`), så etterrapporten kommer samtidig. Tapt kampanje:
       filmen og «tapt»-skjermen hos klienten (`NoteLossDue`, `TryShowLoss`). Brytere: `bClientGetsMissionSummary`,
       `bClientRidesHome`, `bHostListensOnArrival`, `bClientGetsLoss`.
    2. **Troppvalget.** Vertens LAUNCH betyr «jeg er klar» så lenge klienten ikke er det (`OnHostLaunchClicked`, også
       X-knappen på kontroller), og oppdraget starter når begge er klare (`LaunchWhenBothReady`). Linjene øverst
       viser hvem som er klar. Knappen «JOIN %PLAYER'S SQUAD SELECT» øverst på klientens Avenger-skjerm åpner kopien
       (`UpdateJoinSquadButton`), og trykker klienten på oppdraget på kartet mens verten velger, åpnes kopien i
       stedet for «MissionInProgress». Oppdrag med to tropper deles nå til å se på: verten velger begge, klienten
       styrer den andre. Brytere: `bBothReadyToLaunch`, `bJoinSquadButton`.
    3. **Lån av soldater** (`UpdateLentUnits`). Har en spiller ingen egne soldater med i kampen (spillets
       `GetPlayableUnits`: på kartet, i live, ikke bevisstløs, blødende eller i stase), låner den andre bort
       halvparten av sine, og beholder den største halvdelen og soldaten den har valgt. De går tilbake så snart en
       av låntakerens egne er med igjen. Begge får en melding. Det gjelder også når alle ens soldater har falt eller
       er evakuert. Lost and Abandoned: i første del låner verten bort halvparten til klienten; i andre del har
       klienten sin tropp og verten Mox. Bryter: `bLendSoldiers`.
    4. **Chosen-skjermen og stemmene.** Årsaken til den manglende skjermen står i klientens logg fra økt tre: «No
       matinees found for prefix CIN_ChosenAssassinM1_Reveal». Filmene til en enhetstype strømmes bare inn i spillet
       som lager enheten (`XComGameState_Unit.PostCreateInit`), altså hos verten, og det er filmen som åpner skjermen
       med styrker og svakheter. Klienten strømmer nå inn filmkartene for nye enhetstyper selv, og bildene venter til
       de er inne (`FramesWaitForFilms`, høyst `UnitFilmWaitSeconds`). Stemmene: verten sier fra om hver stemmelinje
       som starter hos den (`ForwardMissionVoices`, bare stemmer og comm-link), og klienten sier den når den har vist
       like langt og ingenting vises, med mindre dens eget spill har sagt den samme (`PlayHostVoices`). Hvorfor
       akkurat Central-linjen etter hackingen manglet, er ikke funnet. Brytere: `bClientStreamsUnitFilms`,
       `bClientGetsMissionVoices`.
    5. **Gangen til Skyrangeren, flyturen og bildet.** Når verten starter, spiller klientens kopi av troppvalget
       spillets egen gange om bord (`CloseForLaunch`, `PreM_GoToDeparture`), går så til jordkloden
       (`FollowSkyrangerFlight`), og kameraet følger vertens Skyranger (`SyncFlightUI`, `FollowFlyingShip`).
       Bildet i Skyrangeren: verten velger kartbiten mens den laster, og da er forbindelsen stengt. Klienten viser
       derfor først spillets bilde for området (plot og biom, ellers spillets reservebilde), og vertens eget når
       vertens oppdrag kan nås (`CMD_MISSION_IMAGE`, sendt før historikken). Det står bare kort før klienten laster.
       Brytere: `bClientWalksToSkyranger`, `bFollowSkyrangerFlight`, `bClientMissionImage`.
    6. **Skanningen hos klienten.** Mens verten skanner, står klientens jordklode på skannefart
       (`FreezeClientTime`), så spillet viser radaren i skanneknappen og STOP-knappen, og lyden spilles når skanningen
       starter. Tiden går fortsatt bare hos verten (`PreventGeoscapeTick`). Klientens STOP, eller Esc på kartet,
       stopper vertens skanning, som når verten gjør det selv. Bryter: `bClientShowsHostScan`.
    7. **Klienten skanner mens verten er inne i Avengeren.** Jordklodens klokke går uansett skjerm, så vertens spill
       skanner i bakgrunnen (`StartBackgroundScan`). Spillet stopper en skanning med kartets knapp, som ikke finnes
       inne i Avengeren, så moden stopper den selv (`HoldBackgroundScan`): når en melding, et oppdrag, et UFO-angrep
       eller månedsrapporten kommer opp, når stedet er ferdig, når klienten stopper den, og når verten går til
       jordkloden (da fortsetter skanningen der som vertens egen). Bryter: `bHostScansInBackground`.

       **Flyvninger** (brukeren ba om en løsning samme kveld, bygg 183654Z, ikke testet). Tre ting holdt en flytur
       på vertens jordklode, alle lest ut av spillets kode:
       - *Kameraet.* Avgangen og Avengerens landing snur kameraet mot jordkloden (`OnTakeOff`, `OnFlightCompleted`:
         `UIFocusOnEntity`). Kameraet bytter bare ut et objekt for utsikten (`XComBaseCamera.SetCameraState`), så
         moden noterer det gamle før spillets eget kall og setter det tilbake rett etter, i samme bilde
         (`KeepHostCamera`, `PutBackHostCamera`). Bare jordkloden angres: en skjerm som landingen åpner med egen
         utsikt (Black Market), får beholde den.
       - *Avgangen og landingen.* De er animasjonene til Avengerens figur på kartet, og figuren fører flyturen
         videre når de er ferdige (`UIStrategyMapItem_Airship`). Inne i Avengeren finnes ingen figur, så moden gjør
         de to stegene selv etter `BackgroundTakeoffSeconds` og `BackgroundLandingSeconds`.
       - *Tiden.* Flyturen beveger seg bare mens tiden går (`XGGeoscape.UpdateUI`). Den går med jordklodens vanlige
         fart til flyturens egen fart tar over, og står stille igjen etter landingen. Står en melding, et oppdrag
         eller månedsrapporten oppe hos verten, venter flyturen, som på jordkloden.

       Flyturen selv er spillets egen (målets `ConfirmSelection`, eller regionens kontakt eller radiotårn), og det
       landingen bringer, kommer opp hos verten. Går verten til jordkloden underveis, tar kartets figur over. En
       flytur eller skanning som ventet på jordkloden, går så snart det kan gjøres i bakgrunnen
       (`WatchGeoscapeWait`, `GoesInBackground`). Ikke i bakgrunnen: når Skyrangeren er ute, under en UFO-jakt og
       under en film; da venter flyturen på jordkloden som før. Bryter: `bHostFliesInBackground`.
- **Ikke bygget:**
  - Skjermen med byttet (Loot Recovered) og forfremmelse rett fra etterrapporten hos klienten.
  - Bånd-ikonet på Avengeren står et annet sted hos klienten enn hos verten. Ikonet følger soldatens figur på
    Avengeren (`UIAvengerHUD_SoldierStatusIndicatorContainer`), og hvert spill plasserer figurene selv. Hvorfor
    figuren hos klienten står i et mørkt rom, er ikke undersøkt.

**Steg 6: troppen velges sammen** (bygget 04.12.2026, protokoll 14, ikke testet):
- Ønsket etter testen 03.12.2026: klienten skal være med på troppvalget, og troppen deles i to sider, så hver spiller
  velger soldater og utstyr på sin side. Forbildet er spillets eget troppvalg for Chosen-angrepet på Avengeren, der
  spilleren velger to tropper etter hverandre.
- **Verten:** troppvalget er spillets eget. Er oppdraget for begge (knappen fra steg 4 står på TOGETHER), sier verten
  fra til klienten (`ShareSquadSelect`, `XComCoopSquadSelect`) med oppdraget, sin historikkindeks og klientens plasser.
  Bytter verten til ALONE, lukkes klientens kopi, og omvendt.
- **Delingen:** plassene i den rekkefølgen skjermen viser dem (`UISquadSelect.SlotListOrder`), delt på midten. Venstre
  halvdel er vertens, høyre klientens. Ved oddetall har verten, som starter oppdraget, én plass mer
  (`ComputeClientSquadSlots`). Med 4 plasser er det 2 + 2, med 5 er det 3 + 2, med 6 er det 3 + 3.
- **Klienten:** når vertens oppdatering med oppdraget og troppen er kommet og spillet står på Avenger-oversikten eller
  jordkloden, åpner det en kopi av troppvalget (`TryOpenSquadSelectCopy`, `XComCoop_UISquadSelect`). Står spilleren et
  annet sted (Armory, et rom), kommer en melding, og kopien åpner når spilleren er tilbake.
  - Kopien er spillets egen skjerm med soldatene som går fram, men den leser bare: den fyller ikke troppen, tømmer
    ingen ryggsekker og lagrer ingenting. Det har vertens spill gjort.
  - Vertens plasser er låst (ingen EDIT, DISMISS eller utstyr). Klientens egne virker som vanlig: DISMISS, velge en
    soldat fra listen, EDIT til Armory, våpen og utstyr.
  - En plass som fylles eller tømmes, er en tilstand hos klienten med eget navn («XComCoop: squad slot»). Den går til
    verten som en forespørsel (`SquadSlot`) og blir stående hos klienten til vertens versjon kommer, som alt annet
    klienten gjør på Avengeren (fase 3). Utstyr går som Armory-forespørslene fra fase 3, steg 4.
  - LAUNCH er byttet ut med READY (`XComCoopSquadReady`): verten ser at klienten er klar, men kan skyte opp når som
    helst. Knappene som endrer hele mannskapet (gjør utstyr tilgjengelig, Recovery Boost), finnes bare hos verten.
  - Lukker spilleren kopien, åpner den igjen med SQUAD SELECT på CO-OP-skjermen eller `CoopSquad` i konsollen.
- **Verten gjør klientens valg** gjennom sin åpne skjerm, slik skjermen selv gjør det (`XComCoop_Requests.SetSquadSlot`:
  skjermens egen kopi av hovedkvarteret, så `StoreGameStateChanges`). Verten sjekker at troppvalget er delt, at plassen
  er klientens, at den fortsatt har det klienten så (først til mølla), og at soldaten kan dra (ikke såret, ikke allerede
  i troppen, innenfor oppdragets ranggrenser). Etterpå tegner vertens skjerm troppen på nytt
  (`RefreshSquadSelectAfterRequest`), også når klienten har byttet utstyr på en soldat i troppen.
- **Vertens skjerm** har en stripe øverst (`XComCoop_UISquadSelectPanel`): hvem som står på klientens plasser, og om
  klienten er klar. Klientens plasser er låst for verten mens klienten er med (`SquadSelectTick`,
  `bHostLocksClientSquadSlots`); en tom plass kan begge fylle. Klientens kopi har samme stripe med sine egne ord.
- **I oppdraget** styrer klienten soldatene som sto på dens plasser da troppen ble skutt opp (`SnapshotClientSquad`,
  `PresetClientUnitIDs`, `AssignClientUnits`). Står ingen der, ser klienten bare på. Den gamle delingen (andre halvdel
  av troppen) gjelder fortsatt når troppvalget ikke var delt.
- **To tropper:** se «Troppvalget gjort smidigere» under (06.12.2026). Før det valgte verten begge troppene, og
  klienten styrte den andre (`OnMissionStart`, `XComHQ.AllSquads[1]`, som nå bare er reserve).
- **Oppdrag klienten velger:** se «Troppvalget gjort smidigere» under. Før det valgte klienten troppen alene, og den
  ble delt på den gamle måten.
- **Samme soldat valgt av begge i samme øyeblikk:** vertens plass beholder soldaten, og klientens tømmes
  (`DropDoubleSquadPick`).
- Usikkert til det er sett i spillet: at kopien åpner og lukker pent (soldatene går fram og ut med spillets egne
  hendelser; skjermen vises uansett etter `SquadSelectWalkupSeconds` og lukkes uansett etter
  `SquadSelectCloseSeconds`), hvor stripen og READY havner på skjermen, og at låsen hos verten ikke forstyrrer.
- Innstillinger: `bSharedSquadSelect`, `bHostLocksClientSquadSlots`, `SquadSelectCloseSeconds`,
  `SquadSelectWalkupSeconds`, `SquadSelectPanelRefreshSeconds`. Konsoll: `CoopSquad`. `bSharedSquadSelect=false`
  gir troppvalget slik det var 03.12.2026.

**Troppvalget gjort smidigere** (brukerens ønske 06.12.2026: «velge karakter er viktig», bygg 200039Z, ikke testet,
alt lest ut av spillets kode):
- **To tropper** (spillets `SquadCount=2`: Lost and Abandoned med to plasser per tropp, Chosen-angrepet på Avengeren
  med fem). Spillets skjerm viser én tropp om gangen (`UISquadSelect.OnNextSquad`); delingen regnes nå ut for hver
  tropp (`ClientPlacesForSquad`). Lost and Abandoned: hver tropp deles på midten, og den ekstra plassen ved oddetall
  er vertens i tropp 1 og klientens i tropp 2. Oppdragene i `WholeSquadPerPlayerMissions` (Chosen-angrepet): verten
  velger hele tropp 1, klienten hele tropp 2 (brukeren: «fem til hver uansett»). Vertens NEXT SQUAD venter på
  klientens READY som LAUNCH gjør (`OnHostLaunchClicked`, `GoToNextSharedSquad`); spillets tilbakeknapp går til
  forrige tropp, og klientens plasser følger med (`OnSharedSquadChanged`). Klienten styrer det den valgte i alle
  troppene (`SnapshotClientSquad`). Verten sjekker at en soldat ikke står i en tidligere tropp (`SetSquadSlot`).
- **READY som følger med:** bytter en spiller soldat eller utstyr på sin side etter READY, er den ikke klar lenger
  (`SquadSideSignature`: soldatene og tingene deres etter historikkindeksen til nyeste versjon, i `CheckReadySides`).
  Når begge er klare, teller linjene øverst ned `LaunchCountdownSeconds` (3) med en lyd per sekund
  (`StartLaunchCountdown`, `LaunchCountdownTick`, `CountdownText`); READY igjen eller en endring stopper den.
- **Navn over plassene:** over hver plass i rekka står eierens navn, vertens og klientens i hver sin farge, likt hos
  begge, også over tomme plasser (`SquadPlaceTag`, `XComCoop_UISquadSelectPanel.UpdatePlaceTags`). Utruster den
  andre soldaten der, står det («EQUIPPING»), fra låsen i Armory (`OtherLockID`).
- **Oppdrag klienten velger:** klientens spill ber verten åpne troppvalget (`AskSharedSquadSelect`,
  `CMD_SQUAD_OPEN_ASK`), og dets eget troppvalg viker (lytteren lukker det, `DropOwnMissionChoice` ruller tilbake).
  Verten går til Geoscape om den ikke står der og starter oppdraget som oppdragets vindu gjør
  (`LaunchClientsMissionOnMap`: `ConfirmSelection`, eller `SelectSquad` uten flytur), og troppvalget deles som vanlig,
  med den ekstra plassen til klienten (`bSharedChosenByClient`). Er verten opptatt, får den en knapp øverst, og
  troppvalget åpner av seg selv når verten er tilbake på oversikten eller Geoscape (`UpdateClientMissionButton`). Et
  oppdrag i en annen region avvises med grunnen (`NotInRegion`): Avengeren må dit først, som i spillet.
  `bClientMissionsShared=false` gir den gamle veien (klienten velger alene).
- Ikke bygget: rolige figurer hos klienten (bare plassen som endres, byttes; venter på om blinkingen merkes i
  testen), og faste soldater per spiller.

**Feilmelding fra en tester 06.12.2026 (tankekontroll):** «while one of my character is under mental control all my
turn is passed I can't play the second one». Ingen logg; ikke kjent om testeren var vert eller klient.
- **Funnet i koden (klienten, rettet i bygg 202133Z):** når ordrene begynner, velger klienten soldaten den hadde
  valgt sist, og venter på den mens den fortsatt vises. En soldat under fiendens kontroll vises mens den handler for
  fienden, og ble ventet på. Gikk det videre, ble neste soldat hoppet over hvis den også ble vist, og da ble ingen
  soldat valgt (`OnOrderModeBegan`, `TickOrderMode`). Nå går ordrene rett til neste soldat som kan handle, og venter
  på den hvis den fortsatt vises. At dette var årsaken, er lest ut av koden, ikke sett.
- **Mulig uten feil i moden:** spillets egen regel. Når en soldat blir tankekontrollert, kan de andre få panikk, og en
  soldat i panikk kan ikke styres den turen. Med få soldater hver kan hele turen til en spiller gå slik.
- **Logg:** verten skriver nå ved starten av hver XCOM-tur hvilke soldater hver spiller har, og hvorfor en ikke kan
  handle («under the enemy's control», «panicked», «down», «no actions») (`LogXComTurnStart`).

**Fjerde test 06.12.2026, kveld** (brukeren vert, kompisen klient over Hamachi, 21:26–21:59, Lost and Abandoned A og
C; bare vertens logg). Rettet i bygg 212834Z, ikke testet:
- **Skanning i bakgrunnen gikk i minus.** Vertens logg: datoen sto på 1. mars i oppdateringene mens kompisen skannet,
  og hoppet til 23. mars da verten åpnet Geoscape; månedsslutten kom med en gang. Årsak (lest i koden og sett i
  loggen): spillet gjør ferdig en skanning, og det meste annet på kartet, bare mens kartet er skjermen øverst
  (Highlanders `CHHelpers.GeoscapeReadyForUpdate`, issue #1417: skannestedene, oppdragskalenderen, månedsslutten,
  covert actions, UFO-er, Chosen og romvesenbasene). Inne i Avengeren gikk klokka, men ingenting skjedde. Nå går tiden
  bare til skanningen er ferdig (stedets timer igjen), eller til den første datoen på kartet spillet ville handlet på
  (`MapEvents`). Da står tiden, og spillet gjør det når verten åpner Geoscape (en skanning uten timer igjen blir
  ferdig der, `IsScanComplete`). Begge får banner og en linje øverst (`SetMapWait`, `CMD_MAP_WAIT`, `WatchMapWait`).
  Er noe allerede på tur, venter skanningen på Geoscape som før. Det samme sjekkes etter en flytur i bakgrunnen.
- **Covert actions:** vertens skjerm viste ikke soldatene kompisen valgte (den ble aldri tegnet på nytt; nå i
  `RefreshOpenScreen`), og ble stående da kompisen startet oppdraget (nå lukkes den som spillets egen start gjør det,
  `CloseHostCovertActions`). Har verten spillets spørsmål om å starte et covert action oppe, avvises kompisens start
  (`HostBusy`), ellers ville spillet startet det to ganger. Ikke rettet: lukker verten skjermen mens kompisen velger,
  tømmer spillet plassene (`UICovertActions.OnRemoved`, `ClearSlots`).
- **Introfilmen i Lost and Abandoned kom sent hos kompisen.** Verten åpner for kompisen når oppdraget begynner
  (`OnTacticalBeginPlay`), og i samme bilde starter spillet introen (`PostCreateTacticalGame`:
  `SeqEvent_OnTacticalMissionStartBlocking`). Kompisen trengte 9 s på å laste oppdraget. Ikke rettet: verten måtte
  holde sitt spill til kompisen er inne, og spillet nekter å pause mens skjermen er svart (`XComPlayerController.
  SetPause`), som den er når en intro begynner.
- **Filmer som spilles mens forbindelsen er nede:** filmen mellom delene (`CIN_XP_RendezvousAssassin`) spilte hos
  verten 0,4 s etter at serveren åpnet, før kompisen var inne; det som ligger i historikken når klienten laster et
  oppdrag, vises ikke der. Nå noterer verten filmer (binker) fra oppdragets skript mens klienten mangler
  (`WatchMissedFilms`: `X2Action_PlayNarrative` ligger i verdenen mens filmen går, og en bink holder spillet stille
  til den er ferdig), og sender dem når klienten er inne (`SendMissedFilms`). Avslutningsfilmen (`CIN_XP_28_LostEvac`,
  oppdragskildens `CustomLoadingMovieName_Outro`) spiller vertens spill på vei hjem; nå spiller klienten den som
  lastefilm på vei til Skyrangeren (`PlayMissionMovie` i `RideHome`), og oppdragets lastefilm på vei inn.
- **«Noen filmer kommer etter at jeg har sett dem»:** klienten viser vertens bilder i rekkefølge; ligger den etter,
  kommer filmen når den har tatt igjen. Ikke rettet.
- **Skuddene mine venter på hans:** loggen viser vertens skudd side om side med kompisens noen ganger
  («is shown beside»). Det som ellers holdt dem igjen, står ikke i loggen; nå skriver verten hvorfor
  («waits: ...», `DescribeShown`). I bygg 214948Z (brukeren: «er det noe du kan forbedre der?»): regelen teller
  bare spillets eget tre over det som vises (`VisualizationTree`), ikke alle visningshandlinger i verdenen, og
  hopper over det som ikke står i veien (`ShowsNothingInTheWay`): treets merker, oppdatering av skjerm og tåke,
  flytende tekst uten kamera og replikker. Replikkene fra oppdragets skript holder bildet sitt så lenge de sies
  (`X2Action_PlayNarrative.WaitForCompletion`), og Lost and Abandoned har mange. Spilles bare slikt, starter skuddet
  med en gang. At det var disse som holdt skuddene igjen, er lest ut av koden, ikke sett.
- **Byttet etter oppdraget hos kompisen:** spillets skjerm (Loot Recovered) åpner kassene og legger byttet i lageret.
  Nå får klienten en utgave som bare viser listen, fra historikken før vertens rapport (`XComCoop_UILootRecovered`,
  `ShowClientLoot`), etter sin etterrapport.
- **Kompisens spill krasjet.** Det sluttet å svare 21:58:40, rett etter at vertens spill viste en soldat tatt til
  fange og et nytt bånd etter oppdraget; forbindelsen falt 30 s senere. Båndets melding kommer med en gang
  (`bDisplayImmediate`), også over klientens etterrapport og scenen dens. Om det var årsaken, er ikke kjent (kompisens
  logg mangler). Nå venter vertens meldinger hos klienten til klientens egne skjermer etter oppdraget er lukket
  (`ClientPostMissionScreensUp`).
- Innstillinger: `bClientGetsLootScreen`, `bClientGetsMissedFilms`, `bClientPlaysMissionMovies`.

**Samme kveld, etter krasjen** (21:59–22:04, kompisen koblet til igjen, fortsatt det gamle bygget; vertens logg).
Rettet i bygg 213946Z, ikke testet:
- **«Ikke nok soldater» på retaliation og guerrilla op, med fire i troppen.** Loggen: hvert klikk på en plass ga
  «ModifyStateObject called with a specified ObjectID of '0'» fra `UISquadSelect.CreatePendingStates`. Årsak (lest i
  koden, passer med loggen): spillets `IsUnitOnSquad` (båndikonet på en plass, `UISquadSelect_ListItem.UpdateData`)
  henter hovedkvarteret fra endringen skjermen holder klar, også når det ikke finnes noen, og etterlater skjermen
  uten hovedkvarter. Spillets egen opptegning setter det tilbake ved en tilfeldighet rett etter (`UpdateNavHelp`:
  `ShowRecoveryBoostButton`). Modens opptegning av klientens plasser (`SquadSelectTick`, fire ganger i sekundet) gjorde
  ikke det. Da talte spillet null soldater i troppen. Det begynte etter kampanjens første bånd (etter Lost and
  Abandoned). Nå settes det tilbake (`KeepSquadSelectHQ`), også før klientens plassendring og en dobbel plukking.
- **Forfremmelse fra troppvalget ga lasteskjermer hos kompisen.** Elena er en helt. Første gang en helts
  forfremmelsesskjerm åpnes, merker spillet det i kampanjen («Trigger Opened Hero Promotion Screen»). Det merket hadde
  bare klientens spill, så skjermen lagde endringen på nytt hver gang den ble tegnet etter en oppdatering fra
  verten. Klienten regnet ut fingeravtrykket etter opptegningen, to bilder for mye, og verten sendte hele kampanjen
  på nytt (to ganger). Nå regnes avtrykket før opptegningen, og merket går til verten som forespørsel
  (`SeenHeroPromotion`, uten banner).
- **Retaliation-kunngjøringen kom aldri til kompisen.** Den (og filmene `CIN_XP_ChosenCallToAction` og
  `CIN_Retaliation`) kom hos verten mens kompisens spill var krasjet, og moden sendte bare varsler mens klienten var
  inne. Nå tar verten vare på varsler og skjermene som følger dem mens klienten er borte i strategien, og sender dem
  når klienten er tilbake på Avengeren (`KeepPopupForReturn`, `SendPopupsKeptForReturn`; høyst
  `ClientAwayPopupSeconds` gamle). Filmene (binker) kommer fortsatt ikke: spillet spiller dem i samme kall som de
  startes, så verten ser dem ikke (`WatchStoryFilms` fanger bare filmer som venter i køen).
- «Time sensitive mission»-varselet (`eAlert_TimeSensitiveMission`) er spillets spørsmål når verten trykker skann
  mens et tidskritisk oppdrag finnes; det skal bare verten ha.
- Innstillinger: `bClientGetsPopupsAfterReturn`, `ClientAwayPopupSeconds`.

**08.12.2026: to spillere fra Workshop kom ikke i gang** (deres rapport, så vertens logg; bygg 213946Z og så 191926Z
på Workshop).
Verten sto på «Sending your campaign to ...», og etter rundt ett minutt ble forbindelsen brutt. LEAVE hos verten sendte
klienten gjennom en lasteskjerm til hovedmenyen. Samme bygg virket mellom brukeren og den faste testkompisen samme
kveld. Kampanjen deres var 4–5 timer inn i spillet, og de hadde spilt med moden før, sist før bygget fra 05.12.2026
om kvelden.
- **Lest ut av koden, ikke sett i en logg:** klienten fikk varselet om kampanjen (`CMD_CAMPAIGN`), men selve
  historikken (`SendHistory`) kom ikke innen `CampaignTransferTimeoutSeconds` (60 s), og da regnet klienten
  forbindelsen som lukket (`WatchHostLink`). Den grensen kom med bygg 222023Z og ble først publisert med 203901Z
  (05.12.2026 om kvelden). Før det ventet klienten så lenge det tok. Brukerens kampanje (rundt 320 KB) kommer fram på
  0,4–1,6 s.
- **Rettet i bygg 191926Z, ikke testet:** klienten teller fra den siste delen som kom (`NoteIncomingHistory` leser
  spillets innkommende deler, `InGameData`), så en stor kampanje på en treg linje får komme ferdig. Delene teller også
  som beskjed fra verten (`NoteHeard`), så stillhetsgrensen (`HostSilenceTimeoutSeconds`) ikke avbryter.
- **Synlig på CO-OP-skjermen hos begge:** verten ser størrelsen, sekundene og hvor mye klienten har
  (`CMD_CAMPAIGN_PROGRESS`). Klienten ser hvor mye som er kommet, eller at den venter på første del.
- **Loggen:** størrelsen når kampanjen sendes, og hvor langt den er kommet hvert `CampaignProgressLogSeconds` (10 s).
  Verten skriver også hva spillets nettverk ennå har igjen å sende (`OutGameData`: ikke sendt, sendt og ikke bekreftet).
- Ukjent: hvor stor kampanjen deres er, og om linjen bare er treg (Hamachi via relé) eller om overføringen stopper
  helt. Loggene fra neste forsøk sier det.
- **Vertens logg samme kveld (bygg 191926Z):** overføringen stopper, den er ikke treg. Kampanjen var 756 145 byte i
  1244 deler på 608 byte. Klienten hadde 1149 deler (698 592 byte, nøyaktig 1149 × 608) etter 9 s. Etter 11 s var
  spillets sendekø hos verten tom (0 ikke sendt, 0 sendt og ikke bekreftet), og det sto slik til klienten ga opp
  etter 62 s. Spillet regnet altså de 95 siste delene som levert og sendte dem aldri igjen. CO-OP-skjermen hos verten
  viste «682 KB of 738 KB (92%)».
- **Spillets egen tekst i XCom2.exe** (ikke sett i en logg, fordi `XCom_Net` er slått av som standard): mottakeren
  kaster deler som kommer i feil rekkefølge («Found Out of Order Data ... removing this data!») eller som den har fra
  før («Found Duplicate OrderIndex»). Avsenderen får svar for hver del («ReceiveDataComplete»). At en del som er
  kastet, likevel blir regnet som levert, passer med det loggen viser, men er ikke sett.
- **Rettet i bygg 204918Z, ikke testet:**
  - Verten tar vare på en kopi av delene når kampanjen sendes (`KeepCampaignParts`).
  - Kommer det ikke noe nytt på `CampaignRepairAfterSeconds` (4 s), forteller klienten hvor mye den har og hvilken del
    som kom sist (`AskForMissingParts`, `CMD_CAMPAIGN_MISSING`). Det gjentas hvert 4. sekund så lenge ingenting kommer.
  - Verten legger resten tilbake i spillets egen sendekø (`OutGameData`), høyst `CampaignRepairParts` (200) om gangen
    (`SendMissingParts`). Spillet sender dem som første gang, og de følger klientens siste del. Når en runde er kommet
    fram, går neste med en gang.
  - CO-OP-skjermen sier hos begge at deler ble borte og sendes på nytt.
- **Spillets nettverkslogger** (`NetLogNames`: DevNet, DevOnline, XCom_Net, XCom_Online) er på fra verten lytter eller
  klienten kobler til, til økten er slutt (`SetNetLog`, med spillets konsollkommando `UNSUPPRESS`). Brukeren ba om
  det. Klientens logg viser da hvorfor spillet kaster deler, om det gjør det igjen.
- **Klientens logg 09.12.2026 (Roronoa, bygg 204918Z hos begge): reparasjonen virket.** Kampanjen var 1250 deler.
  Klienten hadde 1149 etter 2 s. Delene 1149–1155 kom aldri, og de fleste etter dem kom og ble kastet fordi de kom
  i feil rekkefølge, nå sett i loggen («Found Out of Order Data @ 1149, removing this data!», 1156–1249 med hull).
  Etter 4 s uten noe nytt ba klienten om resten, og 0,9 s senere var hele kampanjen kommet og fingeravtrykket
  stemte.
- **De kom i gang, men klientens spill krasjet midt i det første oppdraget.** Loggen de la ut, slutter etter 160 s:
  den var kopiert fra en forhåndsvisning som kuttet etter 50 KB («280 Ko restants»). Krasjen står ikke i den
  delen. Hele filen trengs.

**Testen 10.12.2026** (brukeren vert, testkompisen klient over Hamachi, Lost and Abandoned A og B; vertens logg,
bygg 204918Z hos begge). Rettet i bygg 213117Z, ikke testet:
- **Skuddene ventet fortsatt på hverandre** når begge skjøt omtrent samtidig, også mot hvert sitt mål. Vertens
  logg har ingen «waits» og ingen «shown beside» i hele oppdraget. 06.12.2026 sto «shown beside» der syv ganger,
  både for vertens og kompisens skudd. Felles tur virket («both players are done», to ganger). To årsaker, lest
  ut av koden:
  - *Verten:* regelen for skudd side om side (`ShowSideBySide`) så bare på det som allerede var satt inn for
    visning. Spillet setter nye bilder inn på visningslederens eget tikk, og ikke i det hele tatt mens vertens
    flytting eller skudd regnes ut i en annen tråd (`CanEvaluateNewGameStates`). En ordre fra kompisen som kommer
    da, venter (`DoOrder`: `HostBusy`) og går inn rett etter, før vertens skudd er satt inn. Med et tomt tre ga
    regelen opp uten å skrive noe, og spillet viste skuddene etter hverandre. Nå telles også bildene som ligger i
    historikken uten å være satt inn ennå, etter hva de er (`FrameShowsNothing`, `WhyNotBeside`). Bilder fra
    oppdragets skript regnes som små der: de fleste viser ingenting.
  - *Klienten:* hvert bilde fra oppdragets skript stoppet ordrene til det var vist. Lost and Abandoned skriver
    sju til ni slike ved hvert drap (vertens logg: sju i samme øyeblikk som et drap, sammen med «N : Lost Alive»).
    En hendelse i skriptet (en enhet drept, en tur begynt) har ingenting å vise; bare en operasjon med egen
    visning har det (`X2KismetSeqOpVisualizer`: kamera, film, melding, replikk). Nå går skriptets bilder inn med
    ordrene på, og bare det de faktisk viser, stopper ordrene (`ScriptShowsSomething`; replikker og spillets små
    handlinger stopper ikke, `ShowsNothingInTheWay`). I tillegg kunne ordrene ikke begynne igjen mens neste
    oppdatering fra verten var på vei (`ClientMayGiveOrders`: `bReceivingMirror`). I Lost and Abandoned A var
    vertens oppdateringer 39–414 KB (median 172 KB, 50 stykker; på Avengeren median 44 KB), og de kom etter
    hverandre mens skuddet ble vist. Nå holder en
    oppdatering på vei igjen ordrene bare når `bClientOrdersWhileHostActs` er av, som mens ordrene allerede pågår
    (`ClientMustStopOrders`).
  - *Ny logg:* verten skriver hva som holder evnene igjen mens kompisens soldater handler («abilities are held
    by», `WatchHostControls`), og hvorfor et skudd venter, også på et bilde som ikke er satt inn ennå («waits for
    frame N, not shown yet»). Klienten skriver hvilket bilde som stoppet ordrene («orders stop for frame N»,
    «orders stop: the mission's script shows something»). Klientens logg ligger på PC-en til den som er klient;
    bytt roller i neste test, så den havner her.
- **Kompisen fikk ikke starten av oppdraget med seg, ikke ferdig.** Sett i vertens logg: verten trykket LAUNCH
  379 s inn i økten, og kompisens spill gikk inn i Skyrangeren med en gang (`RideSkyranger`). Verten gikk om bord
  og lastet kartet til 405 s. Fallet med tau fra Skyrangeren spilles hos verten mens kartet gjøres ferdig
  (405–415 s: `BuildVisualizationForStartState` og ventingen etter, i `CreateTacticalGame`), før starttilstanden
  er lagt i historikken. Først da kan oppdraget sendes. Verten lyttet 415,4 s, introen i Lost and Abandoned
  begynte 0,2 s etter, og kompisen hadde lastet oppdraget 425,8 s. Kompisens eget fall (`XComCoop_DropInContext`)
  kommer derfor minst ti sekunder etter vertens, og hva han så, står bare i hans logg. Brukeren ba samme kveld om
  å få det rettet; se «Fallet fra Skyrangeren samtidig» rett under.
- **Kompisen sto fast midt i det andre oppdraget** (Chosen-oppdraget, fra 3517 s i vertens logg, kl. 16:54; funnet
  etterpå, brukeren hadde ikke nevnt det):
  - Oppdatering 366 (700 KB i 1152 deler) ble aldri bekreftet. Klienten sto på indeksen fra oppdateringen før
    (10326) til verten forlot oppdraget 16:58, mens forbindelsen var oppe.
  - `CoopFrameSync` kunne ikke hjelpe, for klientens historikk lå bak.
  - Da verten sendte hele oppdraget på nytt, meldte klienten flere deler enn oppdraget hadde (2983, så 5012 av
    2686). Rester av de ødelagte oppdateringene lå igjen i spillets mottak, og oppdraget ble aldri ferdig.
  - Lest ut av koden: reparasjonen fra 08.12.2026 (`AskForMissingParts`) og tidsgrensen gjelder bare når hele
    kampanjen eller oppdraget lastes (`LoadingCampaign`). En oppdatering i et oppdrag (`SendPartialHistory`) som
    mister en del, blir aldri ferdig, og spillet kaster alt som kommer etter.
  - Oppdateringene vokste gjennom oppdraget: median 92 KB de første to minuttene, 360 KB etter åtte til tolv
    minutter, opptil 725 KB (1222 deler).
  - Trolig er det dette som var Roronoas «krasj» midt i det første oppdraget 09.12.2026, men det er ikke bekreftet,
    for den delen av loggen mangler. Kampanjen deres er større, og oppdateringene var 100–137 KB allerede på
    Avengeren (våre: median 44 KB).
  - Verten sendte neste oppdatering «anyway» etter 58 s. Den kunne ikke hjelpe: spillet lager hver oppdatering som
    forskjellen fra den forrige (`BaseHistoryData`, som begge sider flytter med hver oppdatering), så uten 366 hadde
    367 ingenting å bygge på.
  - **Rettet samme kveld (brukeren: «vil ikke ha noe krasjer»), bygg 223857Z, ikke testet:**
    - Verten tar vare på en kopi av delene i hver oppdatering (`KeepCampaignParts`, `KeptUpdate`).
      `XComCoopMirror` har oppdateringens nummer først.
    - Klienten følger med på oppdateringen på hvert livstegn (`WatchStuckUpdate`). Sier fra når mer er kommet
      (`XComCoopUpdateProgress`), og ber om resten når ingenting mer er kommet på `CampaignRepairAfterSeconds`, og
      med en gang etter hver runde med deler sendt på nytt (`AskForUpdateParts`, `XComCoopUpdateMissing`).
    - Verten legger det som mangler, tilbake i spillets sendekø, som for kampanjen (`HandleUpdateMissing`,
      `SendMissingParts`).
    - Har oppdateringen ikke kommet videre på `MirrorAckTimeoutSeconds` (15), sender verten hele kampanjen eller
      hele oppdraget på nytt (`WatchMirrorAck`, `Resync`), aldri neste oppdatering oppå. Sjekkes også på vertens
      livstegn, så det ikke venter på neste endring hos verten.
    - Før hele kampanjen eller oppdraget kommer, kaster klienten det spillets mottak fortsatt holder av en
      overføring som aldri ble ferdig (`ClearIncomingLeftovers`), og deler av oppdateringer som kommer sent mens
      det står på (`PurgeForeignParts`: alt som ikke er `eGDT_History`).
    - Usikkert til det er sett i spillet:
      - at spillet tåler at moden tømmer mottaket (`InGameData`);
      - at delene som sendes på nytt, blir tatt imot som del av oppdateringen. For kampanjen er dette sett virke, i
        Roronoas logg.
    - Logglinjer: hos klienten «nothing more of update N … asking for the rest», «came whole after asking», «threw
      away N parts»; hos verten «parts of update N and nothing more comes», «sending parts … again», «has not moved
      on for 15 s».

**Rapporten 11.12.2026: krasj etter noen runder, tre oppdrag på rad** (Tao vert, Roronoa klient, Hamachi).
- Tao: «we had tried 3 missions with my friend, he always crash after a few turns».
- Roronoas logg (pastebin An5HND8e, 11.12 12:44) er igjen kuttet ved 50 KB, etter 4 minutter på Avengeren. Den
  ender med «(605 Ko restants)» og er kopiert fra en forhåndsvisning. Selve krasjet er ikke i den.
- De kjørte bygget fra 08.12 (204918Z), det siste som er lastet opp (Steams workshop_log: 08.12 22:03).
  Klientloggen bekrefter det: `XComCoopMirror` kommer med `RawParams(0)`. Fra 223857Z har den nummeret.
- **Grensen på 1149 deler er ikke tilfeldig.** Delene sluttet å komme ved 1149 hver gang:
  - Roronoa fikk 1149 deler av kampanjen 08.12 (vertens logg), 09.12 og 11.12 (begge klientlogger: «Found Out of
    Order Data @ 1149»).
  - Brukerens vertslogg 10.12: 368 oppdateringer. Alle 365 som ble bekreftet, hadde 1123 deler eller færre. De to
    eneste over 1149 (366: 1152 deler, 367: 1222) kom aldri fram. Den tredje ubekreftede (287, 403 deler) gikk ut
    rett før oppdraget lastet.
- Den gamle utgaven sendte neste oppdatering oppå en som manglet («sending the next one anyway»). Hos testkompisen
  sto klienten da fast. Hos Roronoa krasjet den trolig, men det er ikke sett.
- Oppdateringene vokser med oppdraget, og deres er større: kampanjen har 19000 bilder, og grunnlaget for
  forskjellene er 720 KB mot våre 348 KB. Derfor når de 1149 deler etter noen runder.
- **Rettet 11.12.2026 (ikke testet):** verten har aldri mer enn `MaxPartsInFlight` (900) deler av én overføring i
  spillets sendekø om gangen (`HoldBackParts`). Resten går etter hvert som klienten melder fremgang
  (`QueueMoreParts`, fra `XComCoopUpdateProgress`, `XComCoopCampaignProgress` og forespørslene om resten).
  - Klienten melder på hvert livstegn (2 s). Linjen tar 200000 byte/s («Game client on port 7777, rate 200000»),
    så 900 deler tar omtrent 2,7 s, og neste porsjon er på vei før den forrige er ute.
  - Reparasjonen fra 10.12 er med som reserve.
  - Logglinjer hos verten: «N of the M parts go now; the other K when …», «has N of the M parts; parts A to B go
    in the game's send queue».
- Spor til senere: ratet på 200000 byte/s kan være en stor del av forsinkelsen i oppdrag. En oppdatering på 360 KB
  tar 1,8 s bare på linjen.

**Fallet fra Skyrangeren samtidig** (bygget 10.12.2026, bygg 215807Z, protokoll 16, ikke testet; alt er lest ut
av spillets kode):
- **Vertens eget fall utelates.** Mens oppdragets første bilde bygges, svarer moden på Highlanders spørsmål om
  oppdragets intro (`UseAlternateMissionIntroDefinition`, issue #395) med en uten filmpakken for fallet
  (`SkipsOwnDropIn`). Spillet tar da bare bort den svarte skjermen. Vinduet åpner når starttilstanden har fått
  enhetene sine (`PostAliensSpawned`, issue #457) og lukker når oppdraget er i gang (`OnTacticalBeginPlay`). Filmens
  kart er strømmet inn før det, som alltid (`AddDropshipStreamingCinematicMaps`).
- **Oppdraget venter.** Når oppdraget er i gang, lytter verten som før, og så (`BeginDropHold`):
  - Introens hendelser i oppdragets skript (`SeqEvent_OnTacticalMissionStartBlocking`) slås av før reglene starter
    dem. De finnes slik spillet finner dem (`GetGameSequence`, `FindSeqObjectsByClass`). Moden husker bare
    stiene deres, ingen referanse til kartets objekter.
  - Et bilde fra moden holder det som vises (`XComCoop_DropHold`, `XComCoop_Action_HoldForPlayer`, uten spillets
    tidsgrense på ti sekunder). Reglene venter på det som vises før første tur (`PostCreateTacticalGame`).
  - Verten får svart skjerm og spillets egen ventedialog (`UIProgressDialogue`) med knappen START WITHOUT.
- **Kompisen** får beskjed når han ber om oppdraget (`XComCoopDropHold`). Han laster det som før, strømmer inn
  filmen og sier fra (`XComCoopDropReady`, også når han ikke viser noe fall).
- **Begge faller.** Verten legger inn fallet som et eget bilde som bare vises hos verten (de samme tre handlingene
  som spillet bruker), sier fra (`XComCoopDropGo`), og starter introens hendelser selv. Kompisen spiller sitt
  eget fall på signalet. Det er den samme filmen, med teksten om oppdraget. Introen kommer etter fallet hos
  begge, hos kompisen som nye bilder fra verten.
- **Grenser:** verten venter høyst `DropInHoldSeconds` (60), slipper med en gang hvis kompisen kobler fra, og kan
  gå videre selv (knappen, eller `CoopDropNow` i konsollen). Kompisen venter høyst `DropInGoWaitSeconds` (10) på
  signalet etter at filmen er inne. `bSyncDropIn=false` gir det gamle forløpet. Vertens innstilling gjelder.
- **Ikke med:** filmer som oppdragets skript strømmer inn til introen (Lost and Abandoned:
  `CIN_XP_LostAndAbandonedA_IntroStage`), strømmes ikke inn hos kompisen. Han ser da ikke den filmen.
- **Usikkert til det er sett i spillet:**
  - at en avslått hendelse ikke startes av reglene (`SequenceEvent.CheckActivate` er innebygd);
  - at ventedialogen åpner og lukker pent i et oppdrag;
  - at fallet hos verten ser ut som spillets eget.
- **Logglinjer hos verten:** «the drop from the Skyranger waits for», «the game's own drop from the Skyranger is
  left out», «the mission waits for», «is ready for the drop», «the mission goes on (…)», «the mission's intro
  starts now».
- **Logglinjer hos kompisen:** «waits for this game before the drop», «told … this game is ready for the drop»,
  «says the drop from the Skyranger begins».

**Eget kamera per spiller** (bygget 04.12.2026, bygg 203023Z; skudd, valg av soldat og hacking i bygg 205824Z; ikke
testet):
- Ønsket etter testen 03.12.2026: «soldatene skal bare påvirke de som bruker dem». Verten fikk kameraet dratt til alt
  klientens soldater gjorde, og klienten til vertens.
- **Spillets egen bryter:** en handling vises med et tre av `X2Action`. De som tar kameraet (kameraet som følger en
  flytting, actionkameraet på et skudd, blikket mot en soldat før en evne), lar det være når handlingen er merket
  `bNewUnitSelected`. Spillet setter merket på alt som vises når spilleren velger en annen soldat eller bekrefter
  neste evne (`HandleNewUnitSelection`): «spilleren har gått videre». Merket kan bare skrives av `X2Action` og
  underklassene, så moden har en liten hjelpeklasse som setter det på én handling om gangen (`XComCoop_QuietAction`).
- **Hva som merkes** (`IsOtherPlayersAction`): rammer der en soldat den andre spilleren styrer, bruker en evne, i en
  hendelseskjede som startet med en slik evne. Det er ordren selv og det soldaten gjør som følge av den. Ikke merket:
  - overwatch-skudd, som spillet viser med en egen sekvens av kameraer og sakte film (`X2ReactionFireSequencer`)
    som merket ikke når;
  - filmer (`X2Action_PlayMatinee`): en film uten kamera blir stående, se pod-frysen over;
  - det en soldat gjør på grunn av fienden eller turen;
  - fiendens handlinger og en pod som våkner. De vises hos begge.
- **Verten:** rett etter at verten har utført klientens ordre (`ProcessOrderQueue`, `ShowOrderQuietly`), kjøres
  visningslederens eget tikk én gang ekstra (`VisMgr.Tick(0)`, slik spillets avspilling gjør), så rammene får
  handlingene sine. De merkes før noen av dem har kjørt (`QuietOtherPlayersActions`). I tillegg:
  - Roten i visningstreet merkes. Spillet lar bare spilleren flytte kameraet mens noe vises, når den er merket
    (`X2Camera_FollowMouseCursor.ShouldScrollCamera`).
  - Når alt er vist, velger spillet vertens soldat på nytt (`XComTacticalController.OnVisualizationIdle`): markøren og
    kameraet går tilbake til den, og et åpent sikte lukkes. Spillet hopper over det når spilleren selv byttet soldat
    under visningen (`bManuallySwitchedUnitsWhileVisualizerBusy`). Moden setter det flagget, og spillet tar det ned
    igjen selv.
  - Evnelinjen, mållisten og den blå flyttegrensen tegnes på nytt fra kampanjen slik den er nå
    (`RefreshHudForOtherPlayer`), siden valget på nytt ikke lenger gjør det. Ikke under et åpent sikte.
- **Klienten:** rett etter at vertens rammer er lagt inn (`XComCoop_WatchReplayMgr.StepHostFrames`), merkes
  handlingene på samme måte. I tillegg:
  - Avspillingen velger soldaten som flytter seg (`X2Action_MoveBegin.Init`). Det tok klientens valg, markør og
    kamera til vertens soldat, og for klientens egen soldat tok det bort kameraet som følger flyttingen. Mens en slik
    flytting venter på å begynne, er opplæringsflagget på, og da velger spillet ingen (`GuardActions`, som for filmene).
  - Rammene legges alltid inn med opplæringsflagget av, så ingenting bygges på opplæringens måte (en evakuering
    viser der opplæringens sluttfilm og ingenting annet).
  - **Ordre mens verten handler** (`bClientOrdersWhileHostActs`): ordremodusen blir stående når rammene som kommer,
    bare er vertens soldater i arbeid og bokføringen som følger med (`FramesKeepOrders`, `NeedsPlayersEyes`). Alt annet
    ses først, som før: fienden, en pod, oppdragets skript, turen, klientens egne soldater. Etter en egen ordre får
    klienten gi neste så snart ingenting av dens eget vises lenger (`IsShownForOrders`), selv om vertens soldater
    fortsatt går.
- **Skudd sperrer ikke for den andre** (bygg 205824Z). Mens et skudd vises, tar ikke spillet imot nye evner, bytte av
  soldat eller flytting: visningslederen spør hver handling som går (`VisualizerBlockingAbilityActivation`), og
  `X2Action_Fire` svarer ja. Svaret hører til handlingens klasse, så moden har sin egen (`XComCoop_Action_Fire`), som
  svarer nei når økten har merket skuddet som den andre spillerens. Evnemalene sier hvilken klasse skuddet vises med
  (`ActionFireClass`); `XComCoop_Templates.Patch` setter modens inn der spillets egen sto, når spillet starter.
  - Ikke nærkamp: når et nærkampangrep blir kontret, finner spillet angriperens handling på eksakt klasse
    (`X2Action_ApplyWeaponDamageToUnit`, `FindParentOfType`). Og ikke evner med sin egen skuddhandling (flammekaster,
    Saturation Fire, Faceoff, grapple). De sperrer som før.
  - Det spilleren gjør mens den andres skudd vises, sjekkes mot kampanjen slik den er (`Validate`): et skudd mot en
    fiende den andre nettopp drepte, blir ikke noe av.
- **Spillet velger ikke klientens soldater hos verten** (bygg 205824Z). Spillet valgte neste soldat som kan handle
  to steder: når alt er vist og soldaten under kontroll er ferdig (`XComTacticalController.OnVisualizationIdle`), og
  når reglene ser etter en soldat med handlinger igjen (`X2TacticalGameRuleset.ActionsAvailable`). Hvert valg flyttet
  vertens markør og kamera til soldaten før `GuardHostSelection` rakk å ta det bort. Når vertens soldater var ferdige,
  skjedde det etter alt klienten gjorde. Begge stedene spør spillerobjektet (`XGPlayer`), og ingenting annet kan
  settes mellom, så moden har sitt eget (`XComCoop_XGPlayer`), satt inn med `ModClassOverrides` i
  `Config/XComEngine.ini`. Det utelater soldatene verten holdes unna (`HostKeepsOffUnit`) fra spillets egen blaing
  (`GetUnits`), og gir verten neste av sine egne når reglene foreslår en av klientens. Bare én mod kan stå i stedet
  for en klasse; en annen mod som bytter ut `XGPlayer`, kolliderer med denne. `GuardHostSelection` står igjen for det
  verten velger med et klikk.
- **Ikke løst:**
  - Overwatch-skudd mot den andre spillerens soldat vises hos begge.
  - En evakuering med den andre spillerens soldat vises med tauet, uten kamera.
  - Nærkamp og evner med egen skuddhandling sperrer fortsatt for den andre mens de vises.
- **Prøvd alene 04.12.2026 (bygg 205824Z, et oppdrag startet uten kompisen):** spillet lastet oppdraget, og brukeren
  kunne bytte mellom soldatene som vanlig. Loggen sier «684 abilities show their shot with the co-op shot action».
  Loggen sier ikke hvilken klasse spillerobjektet har; fra bygg 211804Z skriver `XComCoop_XGPlayer.Init` «the game's
  player object is the co-op one» når byttet har tatt.
- Usikkert til det er sett i spillet: at merkingen kommer før handlingene kjører hos verten (loggen sier
  «N actions are shown without this player's camera»), at vertens sikte blir stående, at klientens ordremodus tåler
  at rammer legges inn under den (HUD-en, flyttegrensen), og at spillet virkelig bruker `XComCoop_XGPlayer`
  (se logglinjen over).
- Innstillinger: `bQuietOtherPlayersActions` (false = som 03.12.2026), `bClientOrdersWhileHostActs` (false = klienten
  venter på alt verten gjør), `bOtherPlayersShotsDontBlock` (leses ved oppstart) og `bHostKeepsOffClientSoldiers`.

**Hacking og plyndring** (bygget 04.12.2026, bygg 205824Z, protokoll 15; avbryt i bygg 211804Z; ikke testet):
- Før: hack-skjermen og plyndringsvinduet for klientens soldat åpnet hos verten, som valgte og kvitterte.
- **Hvordan spillet hacker:** to evner. Den første (Hack, GREMLIN-en, Haywire, SKULLJACK) koster ingenting ennå; det
  den viser, er en handling som åpner hack-skjermen og venter på spilleren (`X2Action_Hack`, uten tidsgrense). Der
  velger spilleren belønning og starter, og skjermen sender inn den andre evnen, som fullfører. Reglene leser
  belønningen og sjansene rett fra den åpne skjermen (`FinalizeHackAbility_BuildGameState`), og skjermen viser
  terningkastet i det den har sendt inn.
- **Skjermen åpner bare hos eieren.** Hos den andre spilleren tas handlingen med skjermen ut av det som vises, og en
  markør står i stedet (`HideOtherPlayersHack`, fra `QuietOtherPlayersActions`). Spillets egen flerspiller gjør det
  samme («only run the X2Action_Hack on the player that is performing the hack»).
- **Verten, egen soldat:** spillets egen flyt, urørt.
- **Klienten, egen soldat:** skjermen er spillets egen. Den tar imot spilleren fordi opplæringsflagget er på mens
  den er oppe (`GuardActions`, `IsOwnHack`); i en vanlig avspilling starter den hackingen selv. Det skjermen sender
  inn, kommer til avspillingen som alt annet fra HUD-en. `SubmitHackChoice` sender belønningen og terningkastet til
  verten (`XComCoopHack`), og skjermen viser det samme kastet.
- **Verten fullfører** med klientens belønning og kast (`HandleHackChoice`, `DoHackChoice`). Reglene leter etter en
  hack-skjerm i skjermstakken; verten har ingen, så en stedfortreder legges der mens innsendingen pågår: en
  hack-skjerm som aldri åpnes, med tallene den ekte ville hatt. Har verten sin egen hack-skjerm åpen akkurat da,
  venter klientens hacking til den er lukket. Er reglene opptatt, venter den som en ordre (`OrderQueueSeconds`).
  Nektes den, får klienten beskjed som for en ordre.
- **Terningen er klientens** i dette ene tilfellet: skjermen viser kastet før noe svar kunne ha kommet. Skal verten
  kaste, må klienten ha en egen hack-skjerm som venter på svaret.
- **Klienten kan avbryte** (ønsket av brukeren 04.12.2026, bygg 211804Z). Spillets hack-skjerm har ingen avbryt mens
  en avspilling går (`UIHackingScreen.CanCancel`), og klientens spill viser vertens oppdrag som en avspilling. Svaret
  hører til skjermens klasse, så moden har sin egen (`XComCoop_UIHackingScreen`, satt inn med `ModClassOverrides`),
  som tillater avbryt for klientens egen soldat (`OwnsHackScreen`). Derfra går det spillets egen vei: knappen, Esc
  og høyre museknapp kaller `OnCancel`, som sender inn evnen som avbryter hackingen. `SubmitHackChoice` sender den til
  verten, som utfører den (`HackAbilityRole`). Som i spillet ellers: ikke etter at hackingen er startet, og ikke
  for SKULLJACK.
- **Det den fullførte hackingen viser,** legger spillet rett etter hack-evnen, og tar for gitt at den fortsatt vises.
  Hos den andre spilleren er den vist for lenge siden. `XComCoop_Templates` bytter derfor flettefunksjonen i
  evnemalene med en som gjør det samme og ellers bruker den vanlige plassen. Evnene finnes på navnet hack-evnene
  oppgir (`FinalizeAbilityName`): i bygg 205824Z ble de sammenlignet på selve funksjonen, og loggen fra brukerens
  prøve viste at bare én av dem da ble byttet («1 hack abilities»).
- **Plyndring:** byttet tas når tilstanden lages; vinduet er bare en kvittering som soldatens handling venter på
  (`X2Action_Loot`, uten tidsgrense). Hos spilleren som ikke eier soldaten, lukkes det av seg selv
  (`XComCoop_UILootListener`), slik spillet selv gjør i en avspilling.
- Usikkert til det er sett i spillet: at klientens hack-skjerm tar imot mus og taster under avspillingen, at
  stedfortrederen blir funnet av reglene, at markøren kan settes inn i visningstreet (`ReplaceNode`), og at spillet
  bruker modens hack-skjerm (da har klientens skjerm en avbryt-knapp).
- Innstillinger: `bOwnerDecidesHacks` (false = skjermen åpner hos verten for alle, som 03.12.2026),
  `bOtherPlayersLootWindowCloses`, `OtherPlayersLootCloseSeconds`.

**Kartbytter** (bygget 02.12.2026):
- Øktens tidtakere går på en actor i kartet og dør med det (`XComCoop_Timers`). Fase 5 bytter kart på egen hånd, og på
  et kart ingen har satt en tidtaker på, kjører ingenting av moden før det kommer noe over nettet.
- En tikk som overlever kartene (`XComCoop_Interaction`, en `Interaction` i spillets viewport, lagt inn én gang) ser
  etter nytt kart (`GlobalTick`) og setter i gang igjen det tilstanden trenger (`OnMapChanged`): livstegnene, forsøkene
  på å koble til igjen, og lastingen av en kampanje som kom rett før kartet byttet (`bEnterCampaignPending`).
- Usikkert til det er sett i loggen («the tick that outlives maps is in place», «on a new map»): at spillet tikker
  egne interactions slik motoren vanligvis gjør.

Innstillinger for steg 2–5 i `XComCoop.ini`: `bWatcherGetsSoldiers`, `OrderTimeoutSeconds`, `OrderQueueSeconds`,
`bHostKeepsOffClientSoldiers`, `bSharedEndTurn`, `TacticalTickSeconds`, `bMissionsTogetherByDefault`,
`TogetherStartWaitSeconds`, `TogetherGoTimeoutSeconds`, `bExtraSoldierToMissionStarter`, `bLeaveMissionBeforeCampaign`,
`bTransferUnitsOnDisconnect`, `TacticalPanelRefreshSeconds`, `MapCheckSeconds`. Protokoll 13.
Konsoll: `CoopSoldier`, `CoopEndTurn`, `CoopForceEndTurn` (vert), `CoopTogether`, `CoopWatchMission`.

### Fase 6: Bli med underveis og balanse
Skyranger-forsterkning, GTS Rapid Deployment, Hot Drop, ADVENT-skalering, kostnader.

### Fase 7: Robusthet og ekstra
Ny tilkobling etter brudd, synk av lagringer, spesialoppdrag (Avenger-angrep, siste oppdrag), pinger.
