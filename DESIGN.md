# Design: XCOM 2 WotC Co-op

Co-op-mod for **XCOM 2: War of the Chosen** (UnrealScript, WotC SDK + X2WOTCCommunityHighlander).
Dette dokumentet er kilden til sannhet for designet. Alle tall som nevnes her skal ligge i
[`XComCoop/Config/XComCoop.ini`](XComCoop/Config/XComCoop.ini), ikke hardkodes.

---

## 1. Nettverk

- **Over Steam (P2P)**, hvem som helst av spillerne kan hoste. Ingen Steam-lobby (se fase 1).
- **Verten regner ut** odds og RNG. Klienten viser bare resultatet.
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

- Starter spillerne oppdraget sammen fra lobbyen, **deles troppen likt**: 4 soldater gir 2 + 2.
  Ved oddetall får **den som startet** oppdraget den ekstra soldaten.
- **Hver spiller eier sine soldater.**
- **Felles XCOM-tur.** Turen slutter når alle soldater er ferdige, eller når begge har trykket *Avslutt tur*.
- **Handlinger behandles i den rekkefølgen de kommer inn** hos verten.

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
  Klienten kan ikke åpne troppvalget, for et oppdrag hos klienten ville laste et nytt kart og ikke kunne angres.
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
     Klientens egen flytur angres uten melding; vertens vises med flyene. Oppdrag er fortsatt vertens (fase 4).
   - Kontakt med en region og radiomast («Initiate Making Contact», «Initiate Building Outpost»): verten kaller
     regionens egen knapp-funksjon, som også flyr dit.
   - Scan og flyging krever at verten har jordkloden åpen uten noe oppå, for tiden går bare der. Ellers nektes det med
     grunnen. Verten stopper sin egen scan før den flyr for klienten.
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

### Fase 4: Oppdrag alene
Frys tid, lås soldater, additiv fletting av resultatet.

### Fase 5: Taktisk co-op
Deling av troppen, eierskap til soldater, felles tur, handlingskø hos verten.

### Fase 6: Bli med underveis og balanse
Skyranger-forsterkning, GTS Rapid Deployment, Hot Drop, ADVENT-skalering, kostnader.

### Fase 7: Robusthet og ekstra
Ny tilkobling etter brudd, synk av lagringer, spesialoppdrag (Avenger-angrep, siste oppdrag), pinger.
