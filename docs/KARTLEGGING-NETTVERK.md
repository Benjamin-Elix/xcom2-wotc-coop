# Kartlegging: nettverk og flerspiller i WotC

Kartlagt 2026-11-19 fra `XCOM 2 War of the Chosen SDK\Development\SrcOrig`.
Stier under er relative til `SrcOrig\` med mindre noe annet står. Linjenumre gjelder SDK-versjonen som er installert nå.

## Kort svar på de tre usikkerhetene i fase 0

| # | Usikkerhet | Svar fra koden | Må testes |
|---|---|---|---|
| 1 | Egne data over Steam fra UnrealScript | **Ja, på to måter.** Rå Steam P2P (`SendP2PData`/`ReadP2PData`) og `XComGameStateNetworkManager.SendRemoteCommand(string, array<byte>)`. Lobby med invitasjoner og binærdata finnes også. | At det virker utenfor MP-menyen, og hvor store meldinger tåler |
| 2 | Sende og laste hele `XComGameStateHistory` | **Ja.** `SendHistory`/`OnReceiveHistory`, `SendPartialHistory` (deltaer), `SendMergeGameState`, og `ReadHistoryFromFile`/`WriteHistoryToFile`. Alt er native. | At en strategi-historikk overlever turen, og hvor lang tid det tar |
| 3 | Strategi og taktisk parallelt + fletting | **Må bygges selv.** Spillet har én historikk, og taktisk bygges oppå strategien. `ObjectID` kan ikke settes fra UnrealScript, så to maskiner vil lage kolliderende ID-er. | Hele fletteopplegget |

Reserveplanen (hjelpeapp via `TcpLink`) trengs trolig ikke. `IpDrv\Classes\TcpLink.uc` finnes hvis den skulle trengs likevel.

---

## Lag 1: Steam (`OnlineSubsystemSteamworks`)

`OnlineSubsystemSteamworks\Classes\OnlineGameInterfaceXCom.uc`. Hentes via `OnlineGameInterfaceXCom(OnlineSub.GameInterface)`.

| Funksjon | Linje | Bruk for oss |
|---|---|---|
| `CreateLobby(MaxPlayers, Type, InitialSettings)` | 298 | Fase 1: verten lager lobby |
| `JoinLobby` / `LeaveLobby` | 426 / 493 | Fase 1 |
| `InviteToLobby(LobbyId, PlayerId)` + `OnLobbyInvite` | 947 / 956 | Fase 1: invitasjon |
| `GameBootIsFromInvite`, `GetLobbyFromCommandline` | 1005 / 991 | Spillet startet fra Steam-invitasjon |
| `SetLobbySetting` / `SetLobbyUserSetting` | 888 / 504 | **Modliste og versjon** i lobbydata, sjekkes før tilkobling |
| `SendLobbyMessage` / `SendLobbyBinaryData` + `OnLobbyReceive*` | 513 / 521 | Små meldinger via lobbyen |
| `SetLobbyServer(LobbyId, ServerUID, IP)` + `OnLobbyJoinGame` | 909 / 812 | Forteller klienten hvem som er vert |
| `SendP2PData` / `ReadP2PData` / `AcceptP2PSessionWithUser` | 283–288 | Rå Steam P2P, uten noe XCOM-lag |
| `AllowP2PPacketRelay(bAllow, bForceClient)` | 287 | **Må slås på** før tilkobling (spillet slår reléet av, se nederst) |
| `SetLobbyOwner` | 938 | Ny vert, f.eks. ved bytte av hvem som hoster |

Flyten Firaxis selv brukte er beskrevet i en kommentar i `XComGame\Classes\XComCheatManager.uc:3766-3789`:
vert `CreateLobby` → klient `JoinLobby` → vert `PublishSteamServer` + `SetLobbyServer` → begge klare for P2P.

## Lag 2: transport for game state (`XComGameStateNetworkManager`)

`XComGame\Classes\XComGameStateNetworkManager.uc`. Hentes med makroen `` `XCOMNETMANAGER ``. Native, med UnrealScript-API.

- **Tilkobling:** `CreateServer(URL)`, `CreateClient(URL)`, `ForceConnectionAttempt()`, `Disconnect()` (244–254).
  Med `URL.Op.AddItem("steamsockets")` går det over Steam (se `UIMPShell_Lobby.uc:505-524`).
  Nettverksdriveren er `OnlineSubsystemSteamworks.IpNetDriverSteamworks` (spillets `XComGame\Config\DefaultEngine.ini:102`),
  og navnene er `MPListenServer`/`MPClient` (453–454).
- **Egne kommandoer:** `SendRemoteCommand(string Command, array<byte> Params)` + delegaten `OnReceiveRemoteCommand` (311–314).
  Hjelpere for å pakke parametre: `AddCommandParam_String/Int/Bool` og `GetCommandParam_*` (235–241).
  **Dette er hovedkanalen vår for strategisynk.**
- **Game state:** `SendHistory`, `SendPartialHistory`, `SendGameState`, `SendMergeGameState`, `SendGameStateContext`,
  hver med sin `OnReceive*`-delegat (320–359).
- **Robusthet som følger med:** data deles i biter («bunches») og sendes på nytt ved tap (`NetworkResendTimeout`, 126).
  Heartbeat, validering og oppdaging av desynk (`eConnectionValidationState`, `SendValidateConnection`,
  `GenerateValidationReport`), og `OnNotifyConnectionClosed` ved brudd.
- **Fallgruve:** finnes det ingen `OnNotifyConnectionClosed`-delegat når forbindelsen ryker, sender spillet deg til
  hovedmenyen (441–445). Vi **må** registrere en egen delegat.
- **Fallgruve:** `SubmitContextToRuleset` (295–305) sender mottatte contexts rett til `` `TACTICALRULES ``. I strategilaget er den
  `none`. Strategisynk kan derfor ikke bruke den innebygde context-sendingen. Vi bruker egne kommandoer.

## Lag 3: regelsett og contexts

- `X2GameRuleset.uc:226-245`: når en context sendes inn og det finnes tilkoblinger, legges den i sendekøen automatisk hvis
  `Context.bSendGameState` er satt (`XComGameStateContext.uc:22`, setter `SetSendGameState` på 498).
  Contexts fra nettverket får `bNetworkAdded` og **spilles av med samme tilfeldighetsfrø** som hos avsenderen
  (`SetEngineRandSeedFromContext`).
- Både `X2StrategyGameRuleset` og `X2TacticalGameRuleset` arver fra `X2GameRuleset`.
- `X2TacticalGameRuleset.UnitActionPlayerIsRemote()` (4132) finnes allerede for å skille lokal og ekstern spiller.

### Slik gjør vanlig MP det (forbilde for fase 5)

`X2TacticalMPGameRuleset.uc`: **spilleren som har turen regner ut alt** og sender `SendPartialHistory` (348–354) til
den andre. Turbytte og slutt på kampen går som remote commands (`SwitchTurn` 1223, `EndTacticalGame` 1566).
Lobbyen (`UIMPShell_Lobby.uc`) sender hele historikken med `SendHistory` (757–761), og klientens lag med
`SendGameState` (2029).

**For co-op** må vi snu dette til «**verten regner alltid**»: klienten sender sin handling som context, verten kjører den
og sender `SendPartialHistory` tilbake. Klienten kjører aldri regler selv.

## Lag 4: historikk og ObjectID

`XComGame\Classes\XComGameStateHistory.uc`:
- `WriteHistoryToFile` / `ReadHistoryFromFile` (475 / 468), `ArchiveHistory` (285).
- `GetStartState` / `FindStartStateIndex` (343 / 348): skillet mellom strategi og taktisk i historikken.
- `GetNextObjectID()` (431): **native og løpende**. ID-er deles ut fra den lokale historikken.

`XComGameState_BaseObject.uc:13`: `var() privatewrite int ObjectID;`. UnrealScript kan ikke sette ID-er selv.

## Lag 5: strategi ↔ taktisk

- **Til taktisk:** `XGStrategy.PrepareTacticalBattle` (200) og `LaunchTacticalBattle`. En kommentar der sier at strategilaget
  **ikke er helt basert på game state** («the strategy game is not yet operating using the game state system»).
  Det må undersøkes i fase 2.
- **Tilbake:** `XComGameStateContext_StrategyGameRule.CreateStrategyGameStartFromTactical` (237): tar strategi-tilstanden
  fra **før** oppdraget og fører alle objekter videre med endringene fra taktisk. Kommentaren på 271–273 sier rett ut at
  nye objekter fra taktisk ikke håndteres generelt.
- `CompleteStrategyFromTacticalTransfer` (324): `ProcessMissionResults`, `SquadTacticalToStrategyTransfer`, og til slutt
  `X2DownloadableContentInfo.OnPostMission()` for alle mods (340). **Det er et naturlig sted å hekte på flettingen.**

## Andre nyttige funn

- **Modliste:** `class'Helpers'.static.GetInstalledModNames()` (`Helpers.uc:103`).
- **Lagring:** `XComOnlineEventMgr.SaveGame(...)` / `LoadGame(...)` (3208 / 3214). `SaveGame` har `bPostMissionSave` og
  `PartialHistoryLength`.
- **Invitasjoner i vanlig MP:** `XComOnlineEventMgr.OnGameInviteAccepted` (3502), `CheckInviteGameVersionMismatch` (3593).
- **Highlander erstatter disse klassene** (de ligger i Highlanders `Src\XComGame`): `X2GameRuleset`, `X2TacticalGameRuleset`,
  `XComOnlineEventMgr`, `XGStrategy`, `XComGameStateContext_StrategyGameRule`, `XComGameStateContext_TacticalGameRule`.
  Vi kan ikke overstyre dem med `ModClassOverrides`. Vi må bruke Highlander-hendelser, eller be om nye hooks.
  `XComGameStateNetworkManager` og `OnlineGameInterfaceXCom` er **ikke** endret av Highlander.

---

## Den største risikoen: ObjectID-kollisjon (usikkerhet 3)

Spiller A spiller et oppdrag alene. Spiller B forsker og bygger imens. Begge starter med samme historikk, så begge
`GetNextObjectID()` gir **samme neste ID**. Et nytt rom hos B og et nytt loot-objekt hos A kan få ID 4711 begge to.
Siden ID-en ikke kan settes fra UnrealScript, kan vi ikke bare kopiere objekter fra den ene maskinen til den andre.

**Anbefaling:** **verten er den eneste som skriver i strategi-historikken.** Den som spilte oppdraget sender bare et
**resultatsammendrag** tilbake: hvilke soldater, HP/XP/drap/sår/død, loot som template-navn, om oppdraget lyktes, og
belønninger. Verten bruker det med vanlige spill-API-er, slik at nye objekter får ID-er fra vertens historikk.
Det passer med designet («resultatet flettes additivt») og unngår kollisjoner helt. Prisen er at alt i sammendraget
må håndteres eksplisitt, med egen kode for f.eks. reddede VIP-er, fangede soldater og Chosen-endringer.

## Forslag til fase 0-tester

Alle cheat managers (`XComShellCheatManager`, `XComHeadquartersCheatManager`, `XComTacticalCheatManager`) arver fra
`XComCheatManager`, så **MP-konsollkommandoene virker overalt**. Spillet startes med `-allowconsole`.

> **Viktig (funnet 2026-11-19):** Firaxis' MP-konsollkommandoer kjører, men **skriver ingenting i loggen**. Release-utgaven er bygget med
> `FINAL_RELEASE`, og da gjør `` `log `` ingenting (`Core\Globals.uci:56-60`). Første runde av test 1 ga derfor ikke noe svar.
> Bruk i stedet modens egne kommandoer i `X2DownloadableContentInfo_XComCoopTests.uc`: `CoopMyId`, `CoopP2PSend <hex>`,
> `CoopP2PAccept <hex>`, `CoopP2PRead` og `CoopP2PState <hex>`. De skriver til konsollen og til `Launch.log` med taggen `XComCoop`.
> Moden vår bygges uten `FINAL_RELEASE`, så `` `log `` virker der.

**Test 1, Steam-data (opprinnelig plan med Firaxis' kommandoer, gir ingen logg):** to PC-er, to Steam-kontoer som er venner.
1. Begge: `MPAddLobbyDelegates`
2. A: `MPCreateLobby`. Lobby-ID-en skal komme i `Launch.log` via `OnJoinLobbyComplete` (`LobbyUIDString`).
   Det er ikke bekreftet at den callbacken også kommer for den som lager lobbyen.
3. B: `MPJoinLobby <lobby-id i hex>`
4. A: `MPSendP2PData <Bs SteamID i hex>`. B: `MPReadP2PData`.
   SteamID i hex er SteamID64 (fra Steam-profilen) skrevet i hex, f.eks. `76561197970675231` → `1100001009ED61F`.
5. Sjekk `Launch.log` hos begge for linjer merket `XCom_Online`. Logglinjer med `XCom_Online`/`XCom_Net` kan være skjult
   av `Suppress=` i spillets config. I så fall må det fjernes.

**Test 2, send historikk:** testklassen finnes nå, se
`X2DownloadableContentInfo_XComCoopNetTest.uc` (kommandoer) og `XComCoop_NetTest.uc` (logikk).
1. A (i en kampanje, på Avenger): `CoopNetHost`. Det kaller `CreateServer` med port `TestNetPort` og `steamsockets`.
2. B (i hovedmenyen): `CoopNetJoin <As hex-ID fra CoopMyId>`. Det kaller `CreateClient`, og deretter
   `ForceConnectionAttempt` hvert `TestConnectRetrySeconds` til `OnPlayerJoined` kommer, slik
   `XComShellPresentationLayer.StartNetworkGame` / `OnSteamClientTimer` gjør (1103–1192).
3. A: `CoopNetSendHistory`. A sender først et fingeravtrykk av historikken som fjernkommando, så `SendHistory`.
   B svarer med fingeravtrykket av det som kom fram. A skriver ut tur-retur-tid og om avtrykkene er like.
   Avtrykket består av antall rammer, antall objekter, summen og maksimum av ObjectID-ene, soldater, supplies og dato.

Adressen klienten bruker over `steamsockets` er `steam.<SteamID64 i desimal>`. Formatstrengen `steam.%I64u`
står i `XCom2.exe`, og `StartNetworkGame` deler `<host>:<port>` på kolon. `CoopNetJoin` regner hex-ID-en
om til desimal selv, fordi `int` i UnrealScript bare er 32 bit.

Mottakeren får historikken rett inn i sin egen `XCOMHISTORY`. Lobbyen bruker den direkte etterpå
(`UIMPShell_Lobby.uc:820-824`, 1944–1949). B bør derfor stå i hovedmenyen og starte spillet på nytt etter testen.

Alene: `CoopHistoryInfo` skriver ut fingeravtrykket. `CoopHistoryToFile` skriver historikken med `WriteHistoryToFile`
til `Documents\My Games\XCOM2 War of the Chosen\XComGame\SaveData_Dev\XComCoop_History.x2hist`, ikke til spillmappen,
selv om kommentaren i `XComGameStateHistory.uc` sier `appGameDir()`.

Målt 20.11.2026, tidlig kampanje (1. mars 2035, 13 soldater): 1515 rammer, 898 objekter, **226 KB**. Det er omtrent
like stort som lagringsfilen for samme kampanje (224 KB). De største lagringsfilene på maskinen er rundt 7,3 MB, så
en sen kampanje er trolig 7–8 MB å sende.

**Invitasjoner til Steam-lobbyer (funnet 20.11.2026):** spillets egen flerspiller bruker *game sessions*
(`OnGameInviteAccepted` i `XComOnlineEventMgr.uc:3502`), ikke lobby-API-et. Lobby-API-et brukes bare av juksekommandoene.
Logglinjene i `XCom2.exe` viser hvordan en godtatt lobbyinvitasjon håndteres (`OnSteamAcceptLobbyInvite`):
«Triggering the lobby delegates» og «Creating the game information and firing autoinvite delegates».
Det er uklart om begge kjøres, eller bare én av dem. Kjøres den siste, kan spillet prøve å bruke vanlig flerspiller
(feilmelding eller hopp til MP-menyen) når invitasjonen godtas i Steam-overlayet. Derfor viser moden en egen
dialog når invitasjonen *mottas* (`OnLobbyInvite` med `bAccepted=false`), og kaller `JoinLobby` selv.
Testen med to PC-er må vise hva som skjer i begge tilfeller.

**Test 3, alene på én PC:** `XComCoop_MissionResult` (sammendrag og fletting) og `XComCoop_MergeTest` (kommandoer).
1. Last inn lagring A på Avenger og kjør `CoopMissionBegin`. Det tar et øyeblikksbilde av soldater, lager og alle objekt-ID-er.
2. Spill et oppdrag og kjør `CoopMissionSummary` når du er tilbake på Avenger, før noen forfremmes.
   Kommandoen skriver ut endringene per soldat og per type i lageret, og hvilke nye state-objekter oppdraget lagde.
3. Last inn lagring A på nytt og gjør noe på Avenger, for eksempel bygg eller kjøp noe.
4. Kjør `CoopMissionApply`. Sammendraget legges på som én ny game state, oppå det som skjedde imens.

Sammendraget bruker tall, ikke referanser. `KilledUnits` peker på fiender med ID-er fra oppdragssiden, så den flyttes ikke.
Rangen i WotC styres av drap (`KillCount`, `KillAssistsCount`, `BonusKills`, `NonTacticalKills`), og XP teller bare
med `bUseFullXpSystem`. Forfremmelse skjer i Armory når `CanRankUpSoldier()` sier ja, så det holder å flytte tellerne.
Rang, sår, død, fangenskap og nytt personell rapporteres foreløpig bare.

**Test 3, opprinnelig plan, parallelt + fletting:** krever kode. Bygg en minimal versjon av resultatsammendraget
(én soldat får XP, ett loot-objekt) og flett det inn hos verten mens verten har bygget noe imens.

**Test 4, alene på én PC: gå inn i strategidelen fra en historikk uten lagring.** Det er dette klienten må gjøre i
fase 2 etter å ha fått kampanjen til verten. Spillet gjør det bare for taktisk (challenge, ladder og flerspiller bruker
`ReadHistoryFromFile` og åpner kartet), aldri for strategi.

`XComHeadquartersGame.StartMatch` velger vei ut fra `ONLINEEVENTMGR.bPerformingStandardLoad`:
- Satt: `FinishLoadGame()` (native, laster de lagrede actorene), så `XGStrategy.OnLoadedGame()` og tilstanden
  `LoadingGame`. Dette er veien for en vanlig innlasting.
- Ikke satt, og historikken har mer enn én ramme: `XGStrategy.Init()` og så `TransferFromTactical`, altså flyten for
  hjemkomst etter et oppdrag. Én ramme betyr ny kampanje.

Flagget er en vanlig `var bool` og kan settes fra moden. Det ukjente er hva `FinishLoadGame` gjør når det ikke finnes
lagringsdata bak historikken. Highlander endrer ikke denne delen.

Kommandoer (`XComCoop_StrategyStartTest`):
1. Last inn en lagring på Avenger og kjør `CoopHistoryToFile` (fra test 2). Noter fingeravtrykket.
2. Avslutt spillet og start det på nytt, så ingenting fra lagringen ligger igjen i minnet.
3. I hovedmenyen: `CoopHistoryFromFile`. Fingeravtrykket skal være likt det fra steg 1.
4. `CoopStartStrategy` setter flagget, åpner `Avenger_Root` med `?LoadingSave` og later som det er en vanlig innlasting.
   `CoopStartStrategy plain` åpner uten flagget, for å se hjemkomst-veien.
5. På Avenger: `CoopStrategyCheck` skriver ut tilstanden til `XGStrategy`, om `OnLoadedSavedGameToStrategy` ble kjørt,
   og sammenligner soldater, supplies og høyeste ObjectID med filen. Se deg rundt, lagre og last inn den nye lagringen.

**Resultat 21.11.2026: virker.** `CoopStartStrategy` (med flagget) tok veien for innlastet lagring:
`OnLoadedSavedGameToStrategy` ble kjørt, og `XGStrategy` endte i `Headquarters`. `FinishLoadGame` uten lagringsdata
ga ingen feil, og `bPerformingStandardLoad` ble nullstilt av spillet. Soldater, supplies, objekter, ID-sum og høyeste
ID var like. Antall rammer gikk fra 1528 til 1535, som er det spillet selv legger til ved innlasting. Fra Avengeren
til ferdig innlastet tok det under 2 sekunder. Spilleren gjorde endringer, lagret, gikk til hovedmenyen og lastet den
nye lagringen uten feil. Advarslene i loggen (filmscener i `AVG_QuartersCommander`, `State_UINarrative`) finnes også
ved vanlige innlastinger. `plain` er ikke prøvd; det trengs ikke.

Klientens del av fase 2 blir dermed: ta imot historikken, sett `ONLINEEVENTMGR.bPerformingStandardLoad = true`, åpne
`Avenger_Root?game=XComGame.XComHeadQuartersGame?LoadingSave`.

## Fase 2: speiling av kampanjen (kartlagt 21.11.2026)

**Sende bare endringer.** `XComGameStateNetworkManager` holder for hver tilkobling en speilkopi av historikken
(`ConnectionInfo.HistoryMirror`, `EventManagerMirror`) og hvor langt den har sendt (`CurrentSendHistoryIndex`).
`SendPartialHistory(History, EventManager)` sender rammene den andre siden mangler, og mottakeren får
`OnReceivePartialHistory`. Det native laget kan også be om ny full historikk (`ReceiveRequestNewHistory`) eller en
delta (`ReceiveRequestDelta`), og har en vei for å oppdage avvik (`Desynchronize`).
Spillets flerspiller (`X2TacticalMPGameRuleset.uc:310-359`) sender `SendPartialHistory` ved turbytte. Mottakeren kaller
`RebuildLocalStateObjectCache` og svarer med kommandoen `HistoryReceived`, og avsenderen venter på det svaret før
den sender igjen (`bSendingPartialHistory`).

**Kontekst-sending passer ikke strategi.** `X2GameRuleset.SubmitGameStateContext` (226-249) legger contexts med
`bSendGameState` i sendekøen, og mottakeren kjører dem i `` `TACTICALRULES `` (`SubmitContextToRuleset`), som ikke
finnes i strategi. Speilingen bruker derfor `SendPartialHistory`.

**Oppdage endringer hos verten.** `XComGameStateHistory.RegisterOnNewGameStateDelegate` (129) kalles hver gang en ny
tilstand legges i historikken. Delegatene ryddes ved kartbytte (kommentar på linje 43 og 261), så de må registreres
på nytt etter hver innlasting.

**Oppdatere Avengeren hos klienten.** Strategi har ingen avspilling som taktisk. Skjermene leser data når de åpnes,
og noen få oppdateres når de blir bedt om det (`UIAvengerHUD.UpdateResources`, `UIFacilityGrid.UpdateData`).
Klienten må selv be skjermene oppdatere seg når det kommer endringer.

**Klientens egne endringer.** Klienten kjører sitt eget strategilag og kan lage tilstander selv: tid som går på
jordkloden, flagg for «sett», popup-er. Da sklir historikkene fra hverandre. Verktøy som finnes:
`ObliterateGameStatesFromHistory(Count)` (310) fjerner de siste rammene, og `AddHistoryLock`/`RemoveHistoryLock`
(483-484) skal hindre nye tilstander mens historikken er låst. Hvordan det native laget reagerer når klienten har
egne rammer, må testes med to PC-er.

**Ukjent før testen med to PC-er:** hva `OnReceivePartialHistory` gjør med rammer klienten har laget selv, og hvor
ofte verten lager nye tilstander under vanlig spill. Det siste kan måles alene.

**Måling 21.11.2026 (`CoopWatchStart`/`CoopWatchReport`, `XComCoop_ChangeWatch`):** 12,5 minutter vanlig spill på
Avenger og jordkloden ga 194 nye tilstander, 15,5 i minuttet. Til sammen 386 endrede objekter, i snitt 2 per
tilstand, høyst 17. Nesten alt er `ChangeContainer`-contexts. Tre grupper, med 64 ulike typer:
- **Spillerens valg** (om lag 15): `Adding Research Project`, `Adding Facility Project`, `Squad Selection`,
  `Set Pending Point Of Travel`, `Launch Mission Selected`.
- **Tid som går** (om lag halvparten): `Unit Recovered Will`, `Unit Healed`, `Update Scanning Site`, flyging
  (`Airship Flight Beginning/Completed`, `Update Skyranger location`), `Pause/Resume All Projects`, `Geoscape Pause`,
  `ResearchCompleted`, `Update Mission Calendar`. Bare verten kan eie tiden.
- **Bare ved å se på** (om lag en tredel): `Entered/Exited Facility` (0 objekter, bare hendelser),
  `First visit to Labs`, `Unmark needs attention`, popup-er merket som sett, `Trigger Objective Narrative Moment`
  (22 ganger), og troppvalget (`Blast Backpack and MissionItems`, 78 objekter; `Make Wounded Soldier Items Available`).
  Klienten lager disse selv når spilleren klikker rundt.

Følger for fase 2: verten kan sende etter hver endring, for mengden er liten. Klienten kan ikke styre tiden eller
ta valg. Klientens egne småendringer fra den tredje gruppen må kastes når nye rammer kommer fra verten, for eksempel
med `ObliterateGameStatesFromHistory`. Om spillet tåler det, kan testes alene.

**Test 5, 21.11.2026: klienten kan kaste sine egne endringer (`XComCoop_RollbackTest`).** `CoopRollbackMark` på
Avenger, så 12 minutter vanlig spill: forskning startet (Modular Weapons), medikit og Guerrilla Tactics School i
gang, flyging og scanning på jordkloden, en forskning ferdig. `CoopRollback` fjernet 137 tilstander med
`ObliterateGameStatesFromHistory` og satte `` `STRATEGYRULES.GameTime `` fra historikken igjen. Fingeravtrykket var likt
merket, og skjermene viste riktige tall (supplies, forskning, Engineering). Spillet gikk videre uten feil, og en
ny lagring lastet inn med samme fingeravtrykk. Datoen på skjermen er lokal tid der Avengeren står
(`GetLocalizedTime`), så 1. mars kl. 00 UTC vises som 28. februar i Amerika.

## Krasj når et nytt medlem blir med i Steam-lobbyen (22.11.2026)

Første test med to PC-er: verten sto på Avenger med en åpen lobby. Da klienten trykket JOIN og kalte `JoinLobby`,
krasjet spillet hos verten før moden fikk noen hendelse. Minidumpen (lest med et eget skript, ingen debugger på
maskinen) viser `access violation` ved lesing av adresse `0xA0` i `XCom2.exe+0xA5EC04`. Kallstabelen går gjennom
`steam_api64.dll` og spillets Steam-kode (`XCom2.exe+0xA70xxx`), altså spillets håndtering av Steams lobbyhendelse
for et nytt medlem. Delegaten `OnLobbyMemberStatusUpdate` kalles fra UnrealScript etter den native koden, og den nådde
aldri moden. Spillets flerspiller bruker ikke Steam-lobbyer (bare juksekommandoene gjør det), så den native koden er
trolig aldri brukt med to medlemmer.

Løsning: klienten blir ikke med i lobbyen. `OnLobbyInvite` gir både lobbyen og hvem som sendte invitasjonen, og
klienten kobler rett til avsenderen. Verten bruker lobbyen bare til `InviteToLobby`. Godtas invitasjonen i
Steam-overlayet, kan Steam selv melde klienten inn i lobbyen; bruk derfor dialogen i spillet.

## Klienten koblet aldri til: tidtakerne gikk aldri av (22.11.2026)

Etter krasjfiksen kom klienten forbi invitasjonen, men ble aldri koblet til. Nøyaktig 60 sekunder etter `CreateClient`
kom `OnPlayerLeft` med tom ID, og spillet viste «opponent left». Det er `InitialConnectTimeout=60` under
`[IpDrv.TcpNetDriver]` i spillets `DefaultEngine.ini`. Verten så ingen tilkobling, heller ikke med `unsuppress DevNet`.

Årsak: klienten ba aldri verten om tilkobling. `CreateClient` sender ingenting alene. Spillet sender forespørselen
med `ForceConnectionAttempt` (`XComShellPresentationLayer.OnSteamClientTimer`). Vi kalte den fra en tidtaker på
`WorldInfo`, og `WorldInfo` har `bTickIsDisabled=true` i XCOM 2 (siste linje i `defaultproperties` i
`Engine\Classes\WorldInfo.uc`). En actor som ikke tikker, kjører ikke tidtakerne sine. Ingen av tidtakerne våre hadde
noen gang gått av, heller ikke de i speilingen i fase 2. `CoopNetJoin` viste det samme: verken «connection attempt» eller
«no answer from the host» kom i konsollen.

Løsning: `XComCoop_Timers`, en usynlig `Info`-actor som lages i det gjeldende kartet første gang en tidtaker trengs.
Tidtakerne peker fra den til det varige objektet og forsvinner med kartet, slik tidtakere på andre actors gjør.

Andre funn samme kveld:
- **Steam P2P virker fra klienten til verten.** Med `unsuppress DevOnline` logget verten
  `UOnlineGameInterfaceXCom::ReadP2PData - <klientens ID> MessageSize: 1` for en pakke klienten sendte med `CoopP2PSend`.
  Retningen fra verten til klienten er ikke sjekket.
- **`ReadP2PData` gir ikke dataene videre til UnrealScript.** `CoopP2PRead` skrev «nothing received» samtidig som spillet
  logget pakken over. Det er Firaxis' egen feilsøkingsfunksjon; bare loggen kan stoles på.
- **Tjeneren lytter som Steam-spillserveren fra lobbyen.** Når lobbyen er laget (`OnSteamLobbyCreated`), starter
  spillet en Steam-spillserver («Initializing Steam game server») og så «Initializing game server P2P sockets». Fra da
  av lytter tjeneren som spillserveren, også om den ble startet før lobbyen. Spillserveren får sin egen Steam-ID
  under ett sekund senere («Steam game server UID»), og bare første gang i hver spilløkt står den i loggen.
  Test samme kveld: med tjeneren startet før lobbyen nådde klientens 10 forsøk mot vertens egen ID aldri fram
  (ingen linje hos verten). `CoopNetJoin <spillserverens ID>` koblet til med en gang: verten logget
  `OnP2PSessionRequest_Server` og `NotifyAcceptedConnection`. Steam-trafikken går altså begge veier, og Firaxis' egen
  lobbyflyt gjør det samme (klienten kobler til spillserverens ID: `MPSetLobbyServer`, `OnLobbyJoinGame`).
- Da tjeneren ble startet etter lobbyen, mens spillserveren ennå ikke hadde ID, lukket den ved avslutning P2P-økter med
  `72057594037927936` (`0x0100000000000000`, en ID uten konto). En tjener uten lobby (`CoopNetHost`) lukket ingen.
  Verten starter derfor fortsatt tjeneren før lobbyen; det er den rekkefølgen som er testet.

**Forsøk med lobbydata (forkastet samme kveld).** Verten skulle skrive spillserverens ID i lobbydataene, og klienten
skulle finne lobbyen med `FindLobbies`. Begge deler feilet mellom to PC-er:
- `OnlineGameInterfaceXCom.CurrentGameServerId` og `OnlineAuthInterfaceSteamworks.GetServerUniqueId` ga aldri
  spillserverens ID, selv om loggen viste den («Steam game server UID»). Skriptet får ikke tak i den.
- `FindLobbies` med filter på vertens ID fant 0 lobbyer, også med lobbytypen `XLV_Invisible` (loggen: «Creating lobby of
  type 3»).

**Tre tester uten nytt bygg avgjorde saken:**
1. `CoopMyId` hos verten med lobbyen oppe viste ingen spillserver-ID.
2. Verten forlot lobbyen og startet `CoopNetHost`. Klienten (`CoopNetJoin <vertens ID>`) fikk ikke svar på 10 forsøk.
   Spillserveren blir værende til spillet lukkes.
3. Klienten startet `CoopNetHost`, og verten (med spillserver) kjørte `CoopNetJoin <klientens ID>`. Det fikk heller ikke
   svar. Med spillserver når spillet ingen, verken inn eller ut.

**Beslutning:** ingen Steam-lobbyer. Verten starter bare tjeneren og nås på sin egen Steam-ID. Invitasjonen er en
Steam-chatmelding (`OnlinePlayerInterface.SendMessageToFriend`) som begynner med `[XComCoop invite]`. Spillet til vennen
fanger den opp med `OnFriendMessageReceived` og viser JOIN-spørsmålet. Kommer meldingen ikke fram, kan vennen åpne CO-OP i
hovedmenyen og klikke på verten i vennelisten. Ikke testet mellom to PC-er ennå: tilkobling til en vert som aldri har hatt
spillserver, og om chatmeldingen når spillet til vennen.

**Ved brudd kastes klienten til flerspillermenyen.** Da en klienttilkobling feilet i test 3, logget spillet «Can't destroy
a null online session», og `XComPlayerController.OnDestroyedOnlineGame` → `XComOnlineEventMgr.ReturnToMPMainMenu` sendte
spilleren til hovedmenyen. Det skjer selv om moden har en `OnNotifyConnectionClosed`-delegat. Det må håndteres før
klienten kan miste forbindelsen på Avengeren uten å bli kastet ut (fase 7).

**Krasj når en tilkobling lukkes hos verten.** Da verten avsluttet spillet med en klient tilkoblet, krasjet det etter
254 runder med «connection closed». `HandleConnectionClosed` kalte `StartServer`, og den kobler fra først. Spillet melder
da den samme lukkede tilkoblingen på nytt, og det gikk i ring til stakken var full. Det samme ville skjedd hver gang
klienten gikk. Nå bytter verten tilstand først, og starter tjeneren på nytt fra en tidtaker
(`ServerRestartDelaySeconds`). Klientens gren hadde ikke feilen, for `Leave` bytter tilstand før den kobler fra.
**Regel:** kall aldri `Disconnect`, eller noe som kobler fra, inne i `OnNotifyConnectionClosed` uten å bytte tilstand
først.

## Spillet slår av Steams relé: tilkoblingen nådde aldri verten (22.11.2026)

Test samme kveld med bygget uten lobby: ingen av maskinene hadde spillserver. Verten hadde CO-OP åpen (tjeneren lyttet
på port 7777), og klienten klikket på verten i hovedmenyen. Etter 10 forsøk kom «Could not connect to the host». Verten
hadde `unsuppress DevNet` og `unsuppress DevOnline`, og loggen viste ingenting fra klienten, heller ikke
`OnP2PSessionRequest_Client`. Forespørselen nådde aldri Steam hos verten.

Funn i `XCom2.exe` (strenger og maskinkode lest med `dumpbin /disasm` fra Visual Studio):
- **`UOnlineGameInterfaceXCom::OnP2PSessionRequest_Client` godtar alle forespørsler.** Etter logglinjen kaller den
  `SteamNetworking()->AcceptP2PSessionWithUser(RemoteId)` uten noen sjekk. Godkjenning er altså ikke problemet, og
  `CoopP2PAccept` trengs ikke.
- **Steam-oppstarten slår av reléet.** Funksjonen som logger «Logged in as», «Steam Cloud quota» og lignende ved
  oppstart, ender med `SteamNetworking()->AllowP2PPacketRelay(false)` (VA `0x140A571AC` i bygget som er installert nå).
  Steams standard er at relé er på. Uten relé når to spillere hverandre bare hvis ruterne slipper en direkte
  forbindelse gjennom (NAT traversal), og det feilet mellom de to hjemmenettene våre.
- `OnlineGameInterfaceXCom.AllowP2PPacketRelay(bAllow, bForceClient)` gjelder spillserveren hvis det finnes en og
  `bForceClient` er `false`, ellers spillerens egen Steam-forbindelse. Spillserveren slår aldri av reléet. Det forklarer
  hvorfor `CoopNetJoin <spillserverens ID>` koblet til med en gang, mens alle forsøk mot en spillers egen ID feilet.
- I test 3 (verten koblet til klientens egen ID) logget verten etter et par minutter
  `OnP2PSessionConnectFail_Client ... Error: 4`. Det er `k_EP2PSessionErrorTimeout`: motparten svarte ikke.
- Den rå pakken i fase 0-test 1 kom trolig fram fordi begge hadde sendt til hverandre. Da kan ruterne slippe en direkte
  forbindelse gjennom.

**Løsning:** `XComCoop_Util.SetSteamRelay` kaller `AllowP2PPacketRelay(true, true)` før `CreateServer` og
`CreateClient` (også i `CoopNetHost`/`CoopNetJoin`), og `Leave` slår det av igjen, så spillets egen flerspiller er
som før. Styres av `bAllowSteamRelay` i `XComCoop.ini`. Steam bruker innstillingen for forbindelser som lages etter
kallet. Ikke testet mellom to PC-er ennå.

**Chat-invitasjonen virker ikke.** `OnlinePlayerInterface.SendMessageToFriend` åpner bare Steam-chatten med vennen i
overlayet (loggen: «Steam GameOverlayActivated: TRUE») og sender ingenting. Vennen fikk aldri meldingen. Steam-status
(rich presence, `SetOnlineStatus`) er ikke noe alternativ nå, for spillet setter sin egen status ved hvert kartbytte
(`XComOnlineEventMgr.SetOnlineStatus`). Spillets egne invitasjoner (`SendGameInviteToFriend`, `JoinFriendGame`) bærer
spillserverens adresse, men en godtatt invitasjon går gjennom `XComOnlineEventMgr.OnGameInviteAccepted`, som
kobler fra og sender spilleren til flerspillermenyen.

## To kopier av spillet på samme PC (27.11.2026)

- XCom2.exe har Unreal Engine 3s vanlige oppsett for en ekstra kopi: en mutex `UnrealEngine3_%d%s` og bryteren
  `-NEVERFIRST`. Den andre kopien skriver loggen til `Launch_2.log`. Ingenting i koden stopper den.
- XCom2.exe sjekker ikke `-FROMLAUNCHER`, og `steam_appid.txt` ligger i `Binaries\Win64`. Den andre kopien kan
  derfor startes rett fra exe-filen.
- Begge kopiene bruker samme Steam-konto, og Steam kobler ikke en konto til seg selv. Steam sockets og reléet kan
  derfor ikke testes slik.
- Spillets nettverk kan også gå over vanlig IP. Firaxis' `MPCreateServer` og `MPCreateClient` (`XComCheatManager`)
  legger bare til `steamsockets` når man ber om Steam.
- Moden har derfor `CoopHostLocal` og `CoopJoinLocal`. De kobler over IP til `LocalTestAddress` (127.0.0.1), eller
  til adressen `CoopJoinLocal` får. Alt etter tilkoblingen går gjennom den samme koden som over Steam. Med to kopier
  på samme PC er de ikke prøvd ennå. Mellom to PC-er over et VPN virket de (se under). Siden 27.11.2026 finnes det
  samme som knapper på co-op-skjermen: USE IP for verten og JOIN BY IP i hovedmenyen.
- En vert kan ikke ta imot både Steam og IP. Når tjeneren startes med `steamsockets`, logger spillet
  «Initialized RedirectNetDriver, for redirecting IP connections to Steam sockets»: IP-tilkoblinger blir sendt videre
  til Steam.

## Test over Hamachi mellom to PC-er (27.11.2026)

Tilkoblingen over Steam ble ikke prøvd på nytt med relébygget. Vi visste ikke hvilket bygg vennen hadde. I stedet
koblet vi over Hamachi, et VPN som gir hver PC en adresse som begynner med 25. Verten skrev `CoopHostLocal`, og
klienten skrev `CoopJoinLocal <vertens Hamachi-adresse>`.

- Tilkoblingen virket begge veier. Først måtte brannmuren hos verten slippe inn `XCom2.exe` på offentlige nettverk:
  Windows regner Hamachi som et offentlig nettverk, og spørsmålet fra brannmuren har bare «private» krysset av.
- Versjonssjekken ga ingen advarsler.
- Kampanjen (312 KB, 1536 tilstander) kom fram med likt fingeravtrykk, bekreftet etter 0,6 sekunder.
- Forbindelsen overlevde at klienten lastet Avengeren.
- Speilingen virket. Oppdateringene fra verten ble brukt, og klientens egne endringer ble angret.
- Hendelseslisten, snarveislinjen og gjøremålslisten hos klienten tegnes ikke på nytt etter en oppdatering. Endringen
  vises først når klienten åpner skjermen, for eksempel laboratoriet.

## Klienten krasjet da den lastet Avengeren (27.11.2026)

Minnedumpen viste en tilgangsfeil i `XComOnlineEventMgr.FinishLoadGame` (native). `XComHeadquartersGame.StartMatch`
kaller den når `bPerformingStandardLoad` er satt, og det gjør klienten for å laste Avengeren som en lagring.

- `FinishLoadGame` slår opp i spillets buffer av innleste lagringer med `LoadGameContentCacheIndex`, uten å sjekke
  indeksen. Vanligvis setter `LoadGame` den, og der blir den sjekket. Når `FinishLoadGame` er ferdig, setter den
  indeksen til -1.
- Klienten kaller ikke `LoadGame`. I et nystartet spill er indeksen 0, og det gikk bra (fase 0, test 4). Har spilleren
  lastet en lagring tidligere i samme økt, er indeksen -1. Da leser `FinishLoadGame` utenfor bufferen og krasjer.
- Løsning: moden setter `LoadGameContentCacheIndex` til 0 før klienten laster Avengeren
  (`XComCoop_Util.PrepareStandardLoad`).

Hva indeksen peker på (XCom2.exe, lest ut 27.11.2026). Steam-delen av spillet har per spiller en `ContentListCache`
(`OnlineSubsystemCommonImpl.uc`) med to lister:

- `SaveGameContent`: alle lagringer spillet har funnet (`OnlineContent`, 0xA8 byte hver). `LoadGame(SlotIndex)`
  sjekker indeksen mot lengden på denne listen og lagrer den i `LoadGameContentCacheIndex`. `LoadSaveFromFile` gjør
  det samme etter å ha funnet filen i listen.
- `SaveGames`: de samme lagringene som `OnlineSaveGame` (0xC0 byte hver, med lagringsdata og topptekst).
  `FinishLoadGame` slår opp her med samme indeks, så de to listene står i samme rekkefølge. Den tømmer lagringsdataene
  i oppføringen og skriver «Finished loading %s!».

Ingen andre steder skriver indeksen. Indeks 0 er altså den første lagringen i listen, og `FinishLoadGame` frigjør bare
dataene som var lest inn for den. `XComOnlineEventMgr.GetSaveGames` gir den samme listen til skript. Er den tom, finnes
det ingen gyldig indeks. Uten lagringer på PC-en laster klienten derfor ikke, og spilleren får beskjed om å lagre én
gang først.
