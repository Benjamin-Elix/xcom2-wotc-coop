//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_Session.uc
//  PURPOSE: The co-op session. Owns the network connection, invites, the compatibility
//           check (phase 1) and handing the host's campaign to the client (phase 2), and
//           tells the UI when anything changes.
//
//  Host:   Host() -> start the server (Steam sockets) -> Invite(friend): a Steam chat message
//  Client: invite message arrives -> popup -> Join(host), or the player picks the host from
//          the friends list in the main menu -> connect straight to the host's Steam ID
//  Both:   connected -> exchange XComCoop_CompatInfo -> Ready, or Failed with clear reasons
//
//  No Steam lobbies (see Host): creating one starts a Steam game server that takes over the
//  game's Steam sockets until the game is closed, and its ID cannot be read from script.
//
//  Over IP instead of Steam (HostOverIP / JoinOverIP, buttons on the co-op screen): the host
//  listens on a plain UDP port and the client types the host's address. Works through a VPN
//  such as Hamachi (tested between two PCs on 27.11.2026), on a LAN, and between two copies
//  of the game on one PC (same Steam account, which Steam cannot connect to itself).
//  Everything after the connection is the same as over Steam.
//
//  Phase 2, first step (the client gets a copy of the host's campaign):
//  Host on the Avenger, Ready: StartCampaign() -> announce fingerprint -> SendHistory
//  Client: history arrives (it replaces XCOMHISTORY) -> confirm with its fingerprint ->
//          load the Avenger as if loading a save (phase 0 test 4) -> tell the host it arrived
//
//  Phase 2, mirroring (the client watches the host's campaign as it changes):
//  Host:   every new game state marks the history dirty; after MirrorSendDelaySeconds it
//          sends CMD_MIRROR and then SendPartialHistory (only the frames the client lacks).
//          One send at a time; the client's ACK carries its fingerprint. A mismatch makes
//          the host send the whole campaign again (at most MirrorMaxResyncs times).
//  Client: watches only. Its own game states (rooms entered, popups seen, time on the
//          Geoscape) are thrown away with ObliterateGameStatesFromHistory (phase 2 test 5):
//          when CMD_MIRROR arrives, so the host's frames land on a clean history, and by a
//          guard timer every MirrorGuardSeconds in case the order is not kept.
//
//  Phase 3 (the client takes part): what the client's player does goes to the host as a
//  request (XComCoop_Requests), and the host does it in its own campaign; mirroring brings
//  the result back. The client keeps its own version until then, so nothing blinks.
//
//  Phase 5 (missions together): a mission always runs in the host's game. The client's game
//  loads it and shows the host's new game states as they arrive (step 1, XComCoop_WatchReplayMgr),
//  gives orders for its own half of the squad, which the host carries out (step 2, SubmitOrder
//  and DoOrder), and the turn ends when both players are done (step 3, OnPreBuildContext and
//  EndSharedTurn). The one who starts a mission chooses on squad select whether it is for both
//  (step 4, LaunchTogetherMission for a mission the client chose), and the client gets the
//  campaign back from the transition map afterwards (step 5, LeaveMissionForCampaign).
//
//  All game traffic goes through XComGameStateNetworkManager. The class default object
//  (Get()) holds the state, so it survives map changes and is never garbage collected. Its
//  timers run on XComCoop_Timers, because timers set on WorldInfo never fire in XCOM 2.
//---------------------------------------------------------------------------------------
class XComCoop_Session extends Object dependson(XComCoop_CompatInfo, XComCoop_Requests);

enum ECoopSessionState
{
	eCoopState_Idle,
	eCoopState_WaitingForPlayer,    // host: server listening, invites can go out
	eCoopState_Connecting,          // client: connecting to the host
	eCoopState_Checking,            // both: connected, comparing versions and mods
	eCoopState_Ready,               // both: connected and compatible
	eCoopState_SendingCampaign,     // host: campaign sent, waiting for the client to confirm
	eCoopState_LoadingCampaign,     // client: receiving the campaign, then loading the Avenger
	eCoopState_InCampaign,          // both: the client mirrors the host's campaign
	eCoopState_Failed,              // see Problems
	eCoopState_HostAway,            // both: the host is on a mission and the connection is closed until it is back
	eCoopState_ClientAway,          // both: the client leads a mission and the connection is closed until it is back (phase 4)
};

// Remote commands. Not the same names as the phase 0 tests.
const CMD_COMPAT = "XComCoopLobbyCompat";
const CMD_CAMPAIGN = "XComCoopCampaign";            // host -> client: fingerprint of what follows
const CMD_CAMPAIGN_ACK = "XComCoopCampaignAck";     // client -> host: fingerprint of what arrived
const CMD_CAMPAIGN_PROGRESS = "XComCoopCampaignProgress"; // client -> host: how much of the announced campaign or mission is here (bytes, parts, of parts)
const CMD_CAMPAIGN_MISSING = "XComCoopCampaignMissing"; // client -> host: nothing more of it comes (fingerprint, bytes and parts here, then the last part's data type, history index, order index, bunch offset, parts in all)
const CMD_ARRIVED = "XComCoopArrived";              // client -> host: on the Avenger, in sync, mirroring can start
const CMD_MIRROR = "XComCoopMirror";                // host -> client: changes follow, drop your own now (the update's number, then the single frames' first index and count, if sent so)
const CMD_UPDATE_PROGRESS = "XComCoopUpdateProgress"; // client -> host: this much of update N has come (N, bytes, parts)
const CMD_UPDATE_MISSING = "XComCoopUpdateMissing";   // client -> host: nothing more of update N comes (N, bytes and parts here, then the last part's data type, history index, order index, bunch offset, parts in all)
const CMD_MIRROR_ACK = "XComCoopMirrorAck";         // client -> host: history index and fingerprint after the changes
const CMD_CLOCK = "XComCoopClock";                  // host -> client: the Geoscape clock (year, month, day, second, time scale)
const CMD_MOVE = "XComCoopMove";                    // host -> client: position of a flying airship (id, host time in ms, x, y, z, pitch, yaw, roll)
const CMD_POPUP = "XComCoopPopup";                  // host -> client: a popup the host was shown (its history index, then the DynamicPropertySet)
const CMD_HOST_MISSION = "XComCoopHostMission";     // host -> client: the host went on a mission
const CMD_REQUEST = "XComCoopRequest";              // client -> host: something the player did, for the host to do (XComCoop_Requests.Write)
const CMD_REQUEST_RESULT = "XComCoopRequestResult"; // host -> client: request id, done, the reason if not, the host's history index after it
const CMD_ORDERS = "XComCoopOrders";                // host -> client: the Resistance Orders are open for changes (end of the month), or closed again
const CMD_LOCK = "XComCoopLock";                    // both ways: the soldier this player has open in the Armory, 0 = none (the soft lock)
// Phase 4: missions alone.
const CMD_MISSION_ASK = "XComCoopMissionAsk";       // client -> host: may I lead this mission (mission, the history index it builds on)
const CMD_MISSION_ANSWER = "XComCoopMissionAnswer"; // host -> client: yes, or no and why
const CMD_MISSION_CANCEL = "XComCoopMissionCancel"; // client -> host: backed out of squad select
const CMD_MISSION_STARTED = "XComCoopMissionStarted"; // client -> host: the mission loads now (the squad); the connection closes
const CMD_MISSION_DONE = "XComCoopMissionDone";     // client -> host: back on the Avenger, with the campaign and the mission's results
const CMD_SEND_CAMPAIGN = "XComCoopSendCampaign";   // host -> client: send the whole campaign now
const CMD_QUEUE_DONE = "XComCoopQueueDone";         // client -> host: the requests kept while the host was away have all gone
const CMD_PING = "XComCoopPing";                    // both ways: still here (every HeartbeatIntervalSeconds while connected)
const CMD_BYE = "XComCoopBye";                      // both ways: this player ends the session on purpose (LEAVE)
const CMD_WATCH = "XComCoopWatch";                  // client -> host: show me your mission (phase 5)
const CMD_MISSION_OVER = "XComCoopMissionOver";     // host -> client: the mission is over; the connection closes before the Avenger (phase 5)
const CMD_PART = "XComCoopPart";                    // both ways: one part of a command too big for one of the game's (SendCommand): transfer, part, parts, the command, then its bytes
// Phase 5, step 2: the client gives orders in the host's mission.
const CMD_OWNERS = "XComCoopOwners";                // host -> client: the soldiers the client controls in this mission (count, object IDs)
const CMD_ORDER = "XComCoopOrder";                  // client -> host: an action for one of its soldiers (WriteOrder)
const CMD_ORDER_RESULT = "XComCoopOrderResult";     // host -> client: the order's number, why not ("" = done), the host's history index after it
// Phase 5, step 3: the shared turn.
const CMD_END_TURN = "XComCoopEndTurn";             // client -> host: its player pressed END TURN (XCOM's turn count)
const CMD_TURN_STATE = "XComCoopTurnState";         // host -> client: who has pressed End Turn this turn (turn count, host, client)
// Phase 5, step 4: a mission the client chose, started together in the host's game.
const CMD_TOGETHER_ASK = "XComCoopTogetherAsk";     // client -> host: start my mission in your game, for both of us (mission, the squad)
const CMD_TOGETHER_ANSWER = "XComCoopTogetherAnswer"; // host -> client: yes, or no and why
const CMD_TOGETHER_GO = "XComCoopTogetherGo";       // client -> host: my own launch is off; start it now
// Phase 5, step 6: the squad is chosen together, on the host's squad select and the client's copy of it.
const CMD_SQUAD_SELECT = "XComCoopSquadSelect";     // host -> client: my squad select is open for both (or closed again): open, launched, mission, my history index, your places
const CMD_SQUAD_READY = "XComCoopSquadReady";       // client -> host: its player pressed READY on the copy (or took it back)
const CMD_SQUAD_HOST_READY = "XComCoopSquadHostReady"; // host -> client: the host's player pressed LAUNCH while the client was not ready (or took it back)
const CMD_SQUAD_OPEN_ASK = "XComCoopSquadOpenAsk";       // client -> host: its player chose this mission; open squad select for it, for both
const CMD_SQUAD_OPEN_ANSWER = "XComCoopSquadOpenAnswer"; // host -> client: it opens (at once, or 'HostBusy': when the host is free), or no and why
// Phase 5: a hack is decided by the player who owns the hacker.
const CMD_HACK = "XComCoopHack";                    // client -> host: its player started the hack on the hacking screen: soldier, finalizing ability, target, the reward chosen, the roll, the history index it builds on
// The campaign's story films on the Avenger, for the client too.
const CMD_FILM = "XComCoopFilm";                    // host -> client: this story film has started here (the narrative moment's path)
// Phase 5: what is said in a mission, for the client too.
const CMD_VOICE = "XComCoopVoice";                  // host -> client: a voice line started here in the mission: the narrative moment's path, the line, my history index
const CMD_MISSION_IMAGE = "XComCoopMissionImage";   // host -> client: the picture of the mission my game showed in the Skyranger
const CMD_MAP_WAIT = "XComCoopMapWait";             // host -> client: time ran here in the background and stopped for something that waits for my Geoscape (what, the site), or nothing waits any more ("")
const CMD_DROP_HOLD = "XComCoopDropHold";           // host -> client: my mission waits for you before the drop from the Skyranger
const CMD_DROP_READY = "XComCoopDropReady";         // client -> host: the film for the drop is in here (or this game shows none)
const CMD_DROP_GO = "XComCoopDropGo";               // host -> client: the drop begins now

// An invite is a Steam chat message that starts with this. The rest is text for a person,
// for when the message also shows up in the friend's Steam chat.
const INVITE_PREFIX = "[XComCoop invite]";

// How many popups wait at most on either side (a safety cap, not a gameplay value).
const MAX_POPUPS = 20;
// The most targets, locations or path tiles one order may list (a sanity cap for what comes over
// the network, not a gameplay value).
const MAX_ORDER_ITEMS = 1000;
// A popup with this PrimaryRoutingKey is a screen the host's game pushed by itself (a faction
// or a Chosen met, a class movie; see OnScreenShown). The client shows its own copy of it.
const SCREEN_ROUTING_KEY = 'XComCoopScreen';
// The client marks the host's popups with this property before showing them, so its own can be
// told apart (XComCoop_UIAlertListener).
const HOST_POPUP_KEY = 'XComCoopFromHost';
// How many positions the client keeps per airship (a safety cap; it uses the newest few).
const MAX_MOVER_SAMPLES = 20;

// The "watching" banner on the client's Avenger HUD (screen layout in pixels).
const WATCH_BANNER_NAME = 'XComCoopWatchBanner';
const WATCH_BANNER_WIDTH = 600;
const WATCH_BANNER_Y = 10;
// Looks (MirrorGuard, twice a second) at a banner that has not come to life before it is made again.
const WATCH_BANNER_MAX_WAITS = 8;
// The name the game gives the change that takes the dead and the wounded out of the squad after a mission
// (XComGameStateContext_StrategyGameRule.RemoveInvalidSoldiersFromSquad); see FindAfterActionFrame.
const AFTER_ACTION_CHANGE = "After Action";
// The film the game plays when the campaign is lost (X2StrategyElement_DefaultObjectives, 'XComLoss').
const LOSS_FILM = "X2NarrativeMoments.Strategy.GP_Loss";
// The history index given with a single game state that is not one of the receiver's own history
// yet, as the game's multiplayer lobby gives it (UIMPShell_Lobby); see MirrorSend.
const FRAME_SYNC_INDEX = -1;
// The soft lock's line, under the watch banner (UpdateLockBanner).
const LOCK_BANNER_NAME = 'XComCoopLockBanner';
const LOCK_BANNER_Y = 34;
// Phase 4: the host's line while the client leads a mission, and the line about a soldier on a mission.
const MISSION_BANNER_NAME = 'XComCoopMissionBanner';
const SOLDIER_LINE_NAME = 'XComCoopMissionSoldierLine';
// A flight or scan of the client's that waits for the host's Geoscape, on both (UpdateGeoscapeWaitLine).
const GEOSCAPE_WAIT_LINE_NAME = 'XComCoopGeoscapeWaitLine';
const GEOSCAPE_WAIT_LINE_Y = 58;

// The button on squad select that says whether the mission is played together (screen layout in pixels).
const TOGETHER_BUTTON_NAME = 'XComCoopTogetherButton';
// The button on the client's Avenger HUD that opens its side of the host's squad select (UpdateJoinSquadButton).
const JOIN_SQUAD_BUTTON_NAME = 'XComCoopJoinSquadButton';
const JOIN_SQUAD_BUTTON_WIDTH = 420;
const JOIN_SQUAD_BUTTON_Y = 82;
const HOST_SQUAD_BUTTON_NAME = 'XComCoopClientMissionButton';
const TOGETHER_BUTTON_X = -150;
const TOGETHER_BUTTON_Y = 70;

// Wire format for CMD_MOVE: positions are sent as ints scaled by this (not a gameplay value).
const MOVE_SCALE = 100000.0;

// Client: one position of a flying airship as the host sent it, stamped with the host's clock.
struct CoopMoverSample
{
	var float HostTime;     // seconds on the host's clock (WorldInfo.RealTimeSeconds there)
	var Vector Location;
	var Rotator Rotation;
};

// Client: the recent positions of one airship, oldest first. The client shows the ship a
// little behind the newest position, between two positions it already has, so uneven
// arrival over the network does not make it jerk (see UpdateMovers).
struct CoopMoverTrack
{
	var int ObjectID;
	var array<CoopMoverSample> Samples;
	var float LastReceivedAt;   // client, Util.Now() when the newest position arrived
};

// A popup in the CMD_POPUP wire format (see WritePopup).
struct CoopPopupData
{
	var int HostIndex;      // the host's history index when it was shown: the client waits for that update
	var array<byte> Data;
};

// Host: an order of the client's, as it came (CMD_ORDER), kept while the rules cannot take it.
struct CoopOrder
{
	var int Serial;             // the client's number for it
	var int SourceID;           // the soldier
	var int AbilityID;          // the ability's object ID, the same in both games
	var name TemplateName;      // its template, as a check
	var int TargetID;           // the primary target, 0 = none
	var array<int> MultiIDs;    // further targets the client's targeting found
	var array<vector> Locations;
	var array<TTile> PathTiles;
	var array<TTile> WaypointTiles;
	var int ClientIndex;        // the host's history index the client built it on
	var float ReceivedAt;       // host, Util.Now()
};

// Client: a voice line the host's game said in the mission (CMD_VOICE), waiting until this game has
// shown as far as the host was then (PlayHostVoices).
struct CoopVoice
{
	var string Path;            // the narrative moment
	var string Line;            // its line (the sound cue's name) as the host's game chose it; "" = let this game choose
	var int Index;              // the host's history index when it started there
	var float ReceivedAt;       // Util.Now()
};

// Host: what the client's player chose on its hacking screen (CMD_HACK), kept while the rules cannot take it.
struct CoopHackChoice
{
	var int UnitID;             // the hacker
	var int AbilityID;          // the ability that finalizes the hack (its object ID, the same in both games)
	var int TargetID;           // what is hacked
	var int Option;             // the reward the player went for (1 or 2; 0 is what a failed hack gives)
	var int Roll;               // the roll the client's screen showed (0-99)
	var int ClientIndex;        // the host's history index the client built it on
	var float ReceivedAt;       // host, Util.Now()
};

// Enters strategy the way a normal save load does (see XComCoop_StrategyStartTest).
const STRATEGY_LOAD_COMMAND = "open Avenger_Root?game=XComGame.XComHeadQuartersGame?LoadingSave";
// Phase 5: after "open <the mission's plot map>" when the client opens the host's mission as the
// game's own load of a tactical save (bWatchAsStandardLoad, OpenTacticalWatch).
const WATCH_LOAD_OPTION = "?LoadingSave";
// Phase 5: the game type for the transition map and the mission's map. "open" keeps the options of
// the map before, and from the Avenger that is ?game=XComGame.XComHeadQuartersGame: on 02.12.2026 the
// transition map came up as the strategy game, which found no PlayerStart there, and the game stopped
// ("Could not find a starting spot"). XComTacticalGame.Login takes any spot, or none.
const WATCH_GAME_OPTION = "?game=XComGame.XComTacticalGame";

var ECoopSessionState SessionState;
var bool bIsHost;
var UniqueNetId HostId;
var string OtherPlayerName;
var array<string> Problems;     // why we failed, shown to the player
var array<string> Warnings;     // shown but not blocking
var array<string> Notices;      // short info lines, e.g. "invite sent"

var bool bInviteDelegateAdded;
var bool bNetDelegatesAdded;
var bool bCompatSent;
var bool bHosting;                  // host: the server is up and invites can go out
var int ConnectAttemptsLeft;
var bool bOverIP;                   // plain IP instead of Steam (see HostOverIP)
var string HostAddress;             // client over IP: where the host listens

// Phase 2: handing over the campaign
var string SentFingerprint;         // host
var float CampaignSendTime;         // host, Util.Now() when sent
var string ExpectedFingerprint;     // client, from CMD_CAMPAIGN
var string ReceivedFingerprint;     // client, of the history that arrived
var int ReceivedHistoryIndex;       // client, last index of the history that arrived

// Phase 2: mirroring after the client has arrived
var int CampaignSentIndex;          // host: history index when the whole campaign was sent
var bool bClientLoading;            // host: the client is loading the campaign, send nothing
var bool bMirrorDirty;              // host: the history changed since the last send
var bool bAwaitingMirrorAck;        // host: a send is on its way
var float MirrorSendTime;           // host, Util.Now() of the last send
var string MirrorSentFingerprint;   // host, fingerprint at the last send
var int MirrorSent;                 // host: number of sends
var int MirrorResyncs;              // host: whole campaign sent again after a mismatch
var int SyncedIndex;                // client: last history index that came from the host
var bool bMirrorReady;              // client: arrived and in sync, mirroring runs
var int MirrorReceived;             // client: number of updates applied
var int MirrorRolledBack;           // client: own game states thrown away

// The Geoscape clock runs in memory and is only written to the history when time stops
// (XGGeoscape.Pause). The host sends it on its own so the client's clock follows.
var int ClockYear, ClockMonth, ClockDay, ClockSecond;   // host: last sent; client: last received
var int ClockScale;                 // host: last sent; client: last received. Game seconds per real second, 0 = stopped
var float ClockReceivedAt;          // client, Util.Now() when the last clock arrived
var X2StrategyGameRulesetDataStructures.TDateTime ShownClock;   // client: the time on screen
var bool bHaveHostClock;            // client

// Airships (Avenger, Skyranger, UFOs) move by changing their state objects in place every
// frame (XComStrategyMap.UpdateMovers), without new game states, so the mirroring cannot
// see a flight. The host sends positions while something flies; the client glides there.
var array<int> MoversInFlight;      // host: object IDs that were flying at the last send
var array<CoopMoverTrack> MoverTracks;  // client
var float MoverPlaybackTime;        // client: the host time the airships are shown at
var float MoverNewestHostTime;      // client: newest host time in any position received
var bool bMoverPlayback;            // client: MoverPlaybackTime runs

// Popups are queued in XComHQ and removed again in the same frame they are shown, so the
// mirroring never carries them. The host sends each shown popup after the update it
// belongs to; the client shows it as soon as the game allows (same rules as on the host).
var array<CoopPopupData> PopupsToSend;  // host
var array<CoopPopupData> PopupsToShow;  // client
var bool bShowingHostPopup;             // client: ShowPendingPopups is showing one of the host's popups right now

// Phase 3: the client's actions go to the host as requests (XComCoop_Requests).
var int RequestsSent;               // client: requests sent to the host (also the id of the last one)
var int RequestsDone;               // host: requests from the client it did
// The client keeps its own states up to this index, sent to the host as requests, until the
// host's version of them arrives (see RollbackLocalChanges). 0 = none.
var int PendingUntil;
var float PendingSince;             // client, Util.Now() when the latest kept request was sent
var float LastRequestSentAt;        // client, Util.Now() when the latest request went to the host (SyncRoomMaps)
var int ExaminedUntil;              // client: own states up to this index were logged and checked for requests

var bool bHostInMission;            // both: the host is on a mission; the client waits for the results
var bool bResendOnRejoin;           // host: the client had the campaign; send it again by itself when it is back
var bool bScreenRefreshPending;     // client: the open screen should be redrawn
var float LastScreenRefresh;        // client, Util.Now() of the last redraw
var string LastMissionTray;         // client: missions and scan sites last shown on the Geoscape
var float LastUndoNotice;           // client, Util.Now() when "only the host can change" was shown
var name LastReasonNotice;          // client: the reason in the last "undone" or "refused" banner (ShouldShowReason)
var float LastReasonNoticeAt;       // client, Util.Now() when it was shown
var bool bResendWhenReady;          // host: send the whole campaign once strategy has loaded
var bool bIgnoringNetworkErrors;    // client: the local player ignores the game's network errors (GuardNetworkErrors)
var bool bLoggedGeoscapeFreeze;     // client: the log says once per load that the Geoscape is held still
// Client: per room, the map SyncRoomMaps last swapped it to, until the room shows it. A room is
// never swapped to the same map twice in a row, should the loaded map's name ever differ.
var array<name> RoomMapsSwappedTo;
var bool bHostOrdersOpen;           // client: the host has the Resistance Orders open for changes (CMD_ORDERS)
var bool bExecutingRequest;         // host: a request of the client's is being done right now (HandleRequest)
var array<string> ClientRequestPopups;  // host: popups a request of the client's queued (PopupSignature); the client saw its own
var float FlightRequestedAt;        // client, Util.Now(): a flight, contact or relay was sent to the host
var int LockSentID;                 // both: the soldier this player has open, as last told to the other (CMD_LOCK; 0 = none)
var string LockSignature;           // both: that soldier, its last change and the screen at the last check (UpdateSoftLock)
var float LockActiveSince;          // both, Util.Now(): when LockSignature last changed
var int OtherLockID;                // both: the soldier the other player has open (0 = none)
var int LockNoticeShownFor;         // both: the soldier the "open there too" notice was last shown for
var string LastLoadoutSignature;    // both: the open soldier as the Armory last drew it (UnitLookSignature)

// Phase 4: missions alone (DESIGN.md, chapter 4 and phase 4).
var array<int> MissionSquad;        // both: the soldiers on the mission in progress
var bool bClientMission;            // host: the client leads a mission (asked, away or bringing it back)
var int ClientMissionBaseIndex;     // host: the history index the client's campaign split off at
var int ClientMissionID;            // host: the client's mission
var int MirrorAckIndex;             // host: the client's history index at its last confirmed update
var bool bAdoptingClientCampaign;   // host: taking over the client's campaign with the mission's results
var array<CoopRequest> HostReplay;  // host: its own actions since ClientMissionBaseIndex, done again on the client's campaign
var int HostReplayLost;             // host: its own actions since then that cannot be done again
var bool bWaitingForQueuedRequests; // host: a client back after the host's mission sends what it did meanwhile
var int HostGeoscapeCheckedUntil;   // host: own game states looked at for flights while the client leads a mission (GuardHostGeoscape)

// Staying connected (DESIGN.md, phase 4, "Forbindelsen").
var float LastHeardAt;              // both, Util.Now(): the last message from the other player (NoteHeard)
var bool bSilenceLogged;            // both: the log already says the other player has gone silent
var float HistoryWaitSeconds;       // client: seconds since the host announced a campaign or mission that has not come, or since more of it came (WatchHostLink)
var float HistoryWaitTotalSeconds;  // client: seconds since the host announced it, whether parts came or not (for the log)
var int HistoryInBytes;             // client: bytes of it the game's network layer held at the last heartbeat (NoteIncomingHistory)
var int HistoryInParts;             // client: in that many parts
var int HistoryInOfParts;           // client: the parts the whole has, as the parts say (PendingGameData.TotalBunches); 0 = not known
var int CampaignSendBytes;          // host: the last whole campaign or mission sent, in bytes in the game's send queue (SendCampaign)
var int CampaignSendParts;          // host: in that many parts
var int ClientHasBytes;             // host: how much of it the client said it had (CMD_CAMPAIGN_PROGRESS); -1 = no word yet
var int ClientHasParts;             // host: in that many parts
var int ClientOfParts;              // host: of that many, as the client's parts say; 0 = not known
var float CampaignProgressLoggedAt; // both, Util.Now(): when the log last said how far the campaign or mission had come (ProgressLogDue)
var array<XComGameStateNetworkManager.PendingGameData> CampaignParts; // host: a copy of the parts the whole campaign or mission on its way went out in (KeepCampaignParts)
var int CampaignRepairRounds;       // host: how often parts of it went out again (SendMissingParts)
var int CampaignRepairUpTo;         // host: the last round went up to this part of CampaignParts, not included
var int PartsQueuedUpTo;            // host: the parts of CampaignParts before this one are or were in the game's send queue; the rest wait for the client (HoldBackParts)
var int RepairAsks;                 // client: how often it asked the host for the rest of it (AskForMissingParts)
var float RepairAskedWait;          // client: HistoryWaitSeconds when it last asked; 0 = not since more came
// The host's updates when parts of them go missing (see "updates that get stuck").
var int KeptUpdate;                 // host: the update whose parts CampaignParts holds (MirrorSent); 0 = the campaign or mission sent whole
var float MirrorAckWaitFrom;        // host, Util.Now(): the update on its way last moved on (sent, or the client got more of it)
var int UpdateClientHas;            // host: parts of the update on its way that the client last said it has
var int IncomingUpdate;             // client: the number of the host's update on its way (CMD_MIRROR); 0 = none
var int UpdateInParts;              // client: parts the game's network layer held of it at the last look; -1 = not looked yet
var int UpdateInBytes;              // client: bytes of them
var float UpdateStillSeconds;       // client: seconds, counted in heartbeats, since more of it came
var bool bUpdateMovedSinceAsk;      // client: more of it came after the last ask (a round of parts sent again)
var int UpdateRepairAsks;           // client: how often it asked for the rest of this update (AskForUpdateParts)
var bool bNetLogOpen;               // both: the game's own network logs are on (SetNetLog)
var bool bTakingDownDead;           // client: closing a connection this game took for lost; the game's report of that is not news (TakeConnectionForLost)
var bool bFocusKnown;               // both: bWindowFocused has been read once (LogFocusChange)
var bool bWindowFocused;            // both: the game window had the focus at the last heartbeat
var bool bQuietConnecting;          // client: trying to join again by itself (AutoRejoin), no answer yet
var int QuietAttemptsLeft;          // client: connection attempts left in that try
var bool bClosedConnectionCleared;  // client: the closed connection to the host was taken down (ClearClosedConnection)
var bool bConnectionLost;           // client: waiting on the Avenger after a lost connection, not a mission of the host's
var bool bOtherSaidBye;             // both: the other player left on purpose (CMD_BYE)
var bool bClosedUnderReview;        // host: a connection closed while another is open; whose it was shows when the other player speaks (StartClosedReview)
var float ClosedNoticedAt;          // host, Util.Now(): when that connection closed
var bool bClosedSilenceSeen;        // host: the wait was over at the last heartbeat too, still without a word (WatchHostConnections)
var bool bHostAloneSeen;            // host: no connection was open at the last heartbeat, in a state that has one
var bool bClosedSeen;               // host: LastClosedIdx and LastClosedAt are set
var int LastClosedIdx;              // host: the connection the game last reported closed (HandleConnectionClosed)
var float LastClosedAt;             // host, Util.Now(): when
var int StrayConnectionsClosed;     // host: closed connections that were not the other player's, for the log
var ECoopSessionState StateBeforeChecking; // host: where it waited when a connection came in (HandleAcceptedConnection)

// Commands of any size (SendCommand, HandlePart).
var string SendingCommand;          // both: the command the game is sending right now, "" = none (SendCommand)
var int SendingCommandBytes;        // both: the size of its parameters
var int PartTransfersSent;          // both: big commands sent in parts so far; numbers them
var int PartTransfer;               // both: the number of the big command that is coming in
var string PartCommand;             // both: its name
var int PartNext;                   // both: the part expected next; -1 = none
var array<byte> PartBuffer;         // both: its parameters so far
var bool bShowingHostFlight;        // client: its Geoscape is in flight mode for the host's flight (SyncFlightUI)
var bool bSkyrangerFlightAwaited;   // client: on the Geoscape after the host's launch; the camera goes to the Skyranger when it takes off (SyncFlightUI)
var bool bShowingHostScan;          // client: its Geoscape shows the host's scan (the scanning speed, FreezeClientTime)
var bool bBackgroundScan;           // host: a scan of the client's runs here while this player is inside the Avenger (StartBackgroundScan)
var int BackgroundScanSiteID;       // host: where
var X2StrategyGameRulesetDataStructures.TDateTime BackgroundScanStopAt; // host: time runs in the background up to here at most (MapEvents)
var name BackgroundScanStopKind;    // host: what is due then on the Geoscape ('' = nothing ahead)
var int BackgroundScanCheckedIndex; // host: the history index MapEvents last looked at during the scan
var name MapWaitKind;               // host: what waits for this player's Geoscape after time ran here in the background ('' = nothing)
var int MapWaitObjectID;            // host: the scanned site, for 'ScanDone'
var name ClientMapWaitKind;         // client: the same, as the host said it (CMD_MAP_WAIT)
var int ClientMapWaitObjectID;      // client: the scanned site, for 'ScanDone'
var array<string> MissedFilms;      // host in a mission started together: story films that played here while the client was not in it (WatchMissedFilms)
var string LastMissedFilmPath;      // host: the last of them noted
var string MovieMapName;            // client: the mission map whose film for the way in this game played (PlayMissionMovie)
var array<X2StrategyGameRulesetDataStructures.DynamicPropertySet> PopupsWhileAway; // host: popups shown while the client was away (KeepPopupForReturn)
var array<float> PopupsWhileAwayTimes; // host, Util.Now(): when each of them came
var bool bBackgroundFlight;         // host: a flight of the client's runs here while this player is inside the Avenger (FlyInBackground)
var name BackgroundFlightPhase;     // host: the Avenger's part of it at the last look: 'LiftOff', 'Fly', 'Land'
var float BackgroundFlightPhaseSeconds; // host: how long it has been in that part, with time running
var string BackgroundFlightWhere;   // host: where it goes, for the player
// Host: the camera's view inside the Avenger, only for the one call that starts or ends a flight in the
// background (KeepHostCamera, PutBackHostCamera). Never kept past that call: an object that lives for the
// whole game must not hold on to the map's camera (CLAUDE.md).
var bool bCameraKept;
var XComCameraState KeptCameraState;
var bool bKeptCameraInterp;
var XComBaseCamera.CameraStateOrientation KeptCameraOld;
var float KeptCameraAnimTime;
var float KeptCameraTotalAnimTime;
var bool bScanSoundPlayed;          // client: its player pressed scan, and the button played the scan's sound already
var string HostMissionImagePath;    // client: the picture the host's game showed in the Skyranger for this mission (CMD_MISSION_IMAGE); "" = not come
var array<int> HeldProjectIDs;      // client: projects paused for the host's flight, shown with the time they had left (HoldPausedProjects)
var array<int> HeldProjectVersions; // client: the history index of the version held
var array<int> HeldProjectHours;    // client: the hours each had left
var bool bMissionAsked;            // client: asked the host to lead a mission, no answer yet
var float MissionAskedAt;           // client, Util.Now()
var bool bLocalMission;             // client: leads a mission; its campaign is its own until the host takes it over
var bool bReturningFromMission;     // client: back from its mission, handing the campaign to the host
var array<CoopRequest> QueuedRequests;  // client: actions kept while the host is away, sent when it joins again
var array<string> PendingRefusals;  // client: why the host refused some of them, shown once the campaign is back
var array<int> FlushedIds;          // client: the ids the kept requests were sent with
var array<string> FlushedLabels;    // client: what each of them was, for the refusal notices

// Flights and scans that wait for the host's Geoscape (DESIGN.md, phase 3, the Geoscape).
var bool bGeoscapeRequestWaiting;       // host: a flight or scan of the client's waits for the Geoscape here (WaitForGeoscape)
var CoopRequest WaitingGeoscapeRequest; // host: that request
var string WaitingGeoscapeText;         // host: what it is ("Flying to: ..."), for the line
var float GeoscapeFreeSince;            // host, Util.Now(): the Geoscape here has been open and free since then (0 = not)
var int LastGeoscapeRequestId;          // client: the last flight or scan sent (SendRequest)
var string LastGeoscapeRequestText;     // client: what it was
var int ClientWaitingRequestId;         // client: the flight or scan that waits for the host's Geoscape (0 = none)
var string ClientWaitingText;           // client: what it is, for the line

// Phase 5, step 1: the client watches the host's mission (DESIGN.md, phase 5).
var bool bTacticalHosting;          // host: listens during its own mission (StartMissionServer)
var bool bMissionOverSent;          // host: told the client the mission is over (CMD_MISSION_OVER)
var bool bMissionEnded;             // host: its mission is over (TacticalGameEnd); nothing more to watch

// Phase 5, step 2: orders (see "the client gives orders").
var array<int> ClientUnitIDs;       // host: the soldiers the client controls in this mission
var array<int> OwnedUnitIDs;        // client: the same list, as the host sent it (CMD_OWNERS)
var int OrdersSent;                 // client: orders sent in this mission; numbers them
var bool bOrderPending;             // client: an order is with the host, no answer yet
var float OrderSentAt;              // client, Util.Now(): when
var int OrderSourceID;              // client: the soldier of that order
var int OrderResultIndex;           // client: the host's history index after the last order it did; orders wait until that update is here
var int TurnScanSize;               // client: the history size IsXComTurn last looked at
var bool bTurnScanXCom;             // client: what it found
var int TurnScanCount;              // client: XCOM's turn count in that turn (0 when it is not XCOM's turn)
var int MoveResetUnitID;            // client: a soldier the game marked as moving for a move that was not done; cleared on the next tick
var int NoActionsLoggedAt;          // client: the index at which the log last said that none of its soldiers can act
var bool bHostMissionLink;          // client: on the Avenger, connected to the host while it is on its mission (LinkToHostMission)
var bool bWatchRequested;           // client: asked to watch the host's mission (RequestWatch), no mission here yet
var bool bWatchMapPending;          // client: the mission's map is opening or open, waiting for the host's mission (OpenWatchMap)
var bool bTacticalWatch;            // client: the history coming or loading is the host's mission (HandleCampaignCommand)
var bool bWatchingTactical;         // client: in the host's mission, from OnWatchStarted until back on the Avenger
var bool bReceivingMirror;          // client while watching: an update from the host is on its way (CMD_MIRROR)
var bool bMissionOverHeard;         // client while watching: the host said its mission is over
var int EndScanIndex;               // client while watching: the host's frame MissionEndFrameIn has looked up to
var bool bEndFrameIn;               // client while watching: the game state that ends the battle is among the host's frames here
var bool bWatchOverShown;           // client while watching: the player has been told that the mission is over (OnWatchOver)
var int WatchOwnStates;             // client while watching: game states its own game made (logged, dropped before updates)

// Phase 5, step 2: the host's queue of orders, and keeping the host off the client's soldiers.
var array<CoopOrder> OrderQueue;    // host: orders the rules could not take yet, oldest first (ProcessOrderQueue)
var int PanelPickID;                // client: the soldier picked (a key, the panel) while no order could be given; selected when one can
var int DeferredSelectID;           // client: orders began while this soldier of the player's was still on its way; it is selected when it arrives (TickOrderMode)
var bool bKeysLogged;               // client: the log has said that the game's keys come to this mod in this mission
var int WatchBannerWaits;           // client: looks at a watch banner that has not come to life (UpdateWatchBanner)
var int MirrorWordMs;               // client while watching: the time of day in ms when the word of an update came (-1 = none)
var string LastFilmPath;            // host: the story film last told to the client (WatchStoryFilms)
var array<string> HostVoiceKeys;    // host in a mission: the voice lines in its narrative manager at the last look (ForwardMissionVoices)
var array<CoopVoice> HostVoices;    // client in a mission: voice lines from the host waiting to be said here (PlayHostVoices)
var array<string> OwnVoiceKeys;     // client in a mission: the voice lines in its own narrative manager at the last look
var array<string> OwnVoicePaths;    // client in a mission: the narrative moments its own game said lately
var array<float> OwnVoiceTimes;     // client: when each of those was first seen (Util.Now())

// Phase 5: the Skyranger and the after action report on the client (see "the Skyranger and the report").
var bool bHostNoSkyranger;          // client: the host's settings say no ride in the Skyranger for the mission in progress (HandleHostMission)
var bool bHostNoAfterAction;        // client: nor an after action report after it
var bool bHostNoDropIn;             // client: nor the drop from the Skyranger at its start
var bool bDropInShown;              // client: the drop from the Skyranger has been started in this mission (NoteDropInStarted)
// Phase 5: the drop from the Skyranger for both (see "the drop from the Skyranger for both").
var bool bDropSkipWindow;           // host: the mission's start state is built and its drop waits for the client; the game's own drop is left out meanwhile (SkipsOwnDropIn)
var bool bOwnDropSkipped;           // host: the game's own drop was left out of this mission's first frame; this mod's comes when the hold ends (ReleaseDropHold)
var bool bDropHeld;                 // host: the mission waits for the client before the drop (BeginDropHold .. ReleaseDropHold)
var float DropHeldSince;            // host, Util.Now(): since when
var bool bDropReadyHeard;           // host: the client's film for the drop is in (CMD_DROP_READY)
var bool bDropHoldClientSeen;       // host: the client was connected during the hold
var bool bDropHoldStopAsked;        // host: its player goes on without the client (the dialog's button, CoopDropNow)
var bool bDropHoldDialogUp;         // host: the waiting dialog is open
var array<string> HeldIntroEvents;  // host: the paths of the mission's intro events switched off for the hold (paths only: no reference to the map's objects)
var bool bHostHoldsDrop;            // client: the host's mission waits for this game before the drop (CMD_DROP_HOLD)
var bool bDropGoHeard;              // client: the host said the drop begins (CMD_DROP_GO)
var bool bDropReadySent;            // client: told the host this game is ready for the drop (SendDropReady)
var bool bSkyrangerRide;            // client: on the transition map, or on its way there, before the host's mission is listening (RideSkyranger)
var bool bSkyrangerScenePending;    // client: the scene in the Skyranger has not been set up yet (TrySkyrangerScene)
var bool bSkyrangerReturn;          // client: that ride is the one back from the mission (RideHome)
var bool bClientSummaryShown;       // client: the host's mission summary is (or was) on screen here (ShowClientSummary)
var bool bLossDue;                  // client: the campaign that came is lost; the game's loss is shown once the Avenger runs (TryShowLoss)
var bool bAfterActionPending;       // client: back on the Avenger from a mission in the host's game; its report has not been shown yet (TryShowAfterAction)
var float AfterActionSince;         // client, Util.Now(): since when
var array<int> AfterActionSquad;    // client: the soldiers of that mission, as the host said at its start

// Phase 5: where an update's time goes, and the mission's frames one by one (see MirrorSend).
var int ClientHasIndex;             // host: the newest history index the client has been sent (SendCampaign, MirrorSend)
var bool bFrameSync;                // host: what the console said about sending the mission's frames one by one (CoopFrameSync)
var bool bFrameSyncSet;             // host: the console said it in this game session; otherwise the ini counts
var bool bFrameSyncFailed;          // host: it did not work in this mission; the game's own way until the next one
var bool bLastSendWasFrames;        // host: the update on its way went out as single frames
var bool bFramesSinceFullHistory;   // host: single frames went out since the last whole history; the game's own way needs a whole one first
var bool bMirrorSendWaiting;        // host: an update waits for the rules to finish a game state they build in another thread (HistoryBeingBuilt)
var bool bCampaignSendWaiting;      // host: the whole mission waits for the same
var float HistoryBusySince;         // host, Util.Now(): since when (0 = not waiting)
var bool bMirrorHeldForSilence;     // host: updates wait because the client has been silent (OtherSideSilent)
var int FrameSyncFirst;             // client: the history index of the first frame of the update on its way
var int FrameSyncCount;             // client: how many frames that update has (0 = it comes the game's own way)
var int FrameSyncGot;               // client: how many of them have come
var bool bFrameSyncBroken;          // client: that update could not be put in; said in the confirmation
var int MirrorInBytes;              // client while watching: bytes of the update on its way that the network layer held at the last look
var int MirrorInMaxBytes;           // client while watching: the most it held
var int MirrorInLastMs;             // client while watching: the time of day in ms when that last changed (-1 = never seen)
var int WatchTickMs;                // client while watching: the time of day in ms at the last GlobalTick (0 = none)
var array<int> BorrowedUnitIDs;     // host: units on ClientUnitIDs only while XCOM controls them through a soldier of the client's (UpdateBorrowedUnits)
var array<int> LentToClientIDs;     // host: soldiers of the host's on ClientUnitIDs only while none of the client's own is in the fight (UpdateLentUnits)
var array<int> LentToHostIDs;       // host: soldiers of the client's off ClientUnitIDs only while none of the host's own is in the fight (UpdateLentUnits)
var bool bHostHadOwnOnMap;          // host: one of the host's own soldiers has been in the fight in this mission (UpdateLentUnits)
var array<int> LentToMeIDs;         // client: soldiers of the host's this player commands while none of its own is in the fight (CMD_OWNERS)
var array<int> LentFromMeIDs;       // client: soldiers of this player's the host commands while none of the host's own is in the fight (CMD_OWNERS)
var int QuietPendingFrom;           // host: what the client's orders after this history index show is not marked yet (ShowOrderQuietly); 0 = nothing waits
var string HostControlsHeldBy;      // host, for the log: what held this player's abilities while the client's soldiers acted, last time (WatchHostControls)
var CoopHackChoice HackChoice;      // host: the client's choice on its hacking screen, waiting for the rules (ProcessHackChoice)
var bool bHackChoiceWaiting;        // host: HackChoice holds one

// Phase 5, step 6: the squad is chosen together (see "the shared squad select").
var bool bSquadSelectShared;        // host: its squad select is open and shared with the client; client: the host's is
var int SharedSquadMissionID;       // both: the mission that squad select is for
var array<int> ClientSquadSlots;    // both: the places in the squad (indices into XComHQ.Squad) the client fills
var int SquadSelectHostIndex;       // client: the host's history index when it shared; the copy opens once that update is here
var array<int> SharedSquadShown;    // host: the places of the shared squad select, in the order on screen (SetUpSharedSquads)
var int SharedSquadCount;           // both: how many squads the shared squad select takes (the mission's SquadCount, at least 1)
var int SharedSquadIndex;           // both: the squad being chosen now, from 0; the ones before it are in XComHQ.AllSquads
var bool bSharedWholeSquads;        // both: each player chooses a whole squad (WholeSquadPerPlayerMissions)
var string HostReadySignature;      // host: its side of the squad when its player pressed READY (SquadSideSignature)
var string ClientReadySignature;    // host: the client's side when the client pressed READY
var float LaunchCountdownEnd;       // both: when the countdown to the launch or the next squad ends (Util.Now()); 0 = none
var int LaunchCountdownShown;       // both: the seconds last shown of it (a sound for each)
var bool bSharedSquadAsked;         // client: asked the host to open squad select for a mission this player chose (AskSharedSquadSelect)
var int ClientChosenMissionID;      // host: a mission the client chose; its squad select opens here, for both (OpenClientsMission); 0 = none
var bool bClientChosenMissionWaits; // host: it waits until this player is free, with a button at the top (UpdateClientMissionButton)
var float ClientMissionEnteringAt;  // host: when this game went to the Geoscape for it (Util.Now())
var float ClientMissionMapSince;    // host: since when the Geoscape has stood ready for it (0 = not yet)
var bool bSharedChosenByClient;     // host: the shared squad select is for a mission the client chose; the client gets the odd place
var bool bSquadSelectDismissed;     // client: its player closed the copy; it opens again only when asked (CoopSquad)
var bool bSquadSelectNoticeShown;   // client: the banner about the host's squad select was shown for this one
var bool bClientSquadReady;         // host: the client pressed READY on its copy; client: its own
var bool bHostSquadReady;           // host: its player pressed LAUNCH while the client was not READY (OnHostLaunchClicked); client: as the host said
var array<int> PresetClientUnitIDs; // host: the soldiers in the client's places when the mission was launched (OnMissionStart)
var bool bClientUnitsPreset;        // host: PresetClientUnitIDs is set for the mission in progress (it may be empty)
var bool bClientUnitsAssigned;      // host: the squad of the mission in progress has been split (AssignClientUnits); the client's share may be none
var bool bSquadSlotsLocked;         // host: the client's places on squad select are drawn locked (SquadSelectTick)

// Phase 5, step 3: the shared turn (see "the shared turn").
var bool bHostEndTurnVote;          // host: its player pressed End Turn this turn; client: the same, as the host last said
var bool bClientEndTurnVote;        // host: the client pressed END TURN this turn; client: its own
var int VoteTurn;                   // both: XCOM's turn count those are for
var bool bEndingTurnNow;            // host: the mod ends the turn right now (EndSharedTurn); OnPreBuildContext lets it through
var float TacticalTickTime;         // both: seconds since the last TacticalTick (TacticalFrame)

// Phase 5, step 4: missions started together (see "starting a mission together").
var bool bTogetherChoice;           // both: the button on squad select: this mission is for both players
var bool bTogetherChoiceSet;        // both: squad select set it for the mission being started; otherwise the default counts
var bool bTogetherMission;          // both: the mission in progress was started together
var bool bClientStartedMission;     // both: the client chose it and its squad (the client gets the odd soldier)
var bool bJoinHostMission;          // client: load the host's mission by itself once connected to it (LinkToHostMission)
var float MissionStartedAt;         // host, Util.Now(): when its mission got under way (StartMissionServer)
var bool bClientArrivedInMission;   // host: the client has loaded this mission at least once
var bool bTogetherAsked;            // client: asked the host to start the mission it leads in the host's game (AskTogether)
var bool bTogetherPending;          // host: said yes to that and waits for the client's go (HandleTogetherAsk)
var int TogetherMissionID;          // host: that mission
var array<int> TogetherSquad;       // host: the squad the client chose for it
var bool bLaunchingForClient;       // host: the mission starting right now is the client's (LaunchTogetherMission, read in OnMissionStart)

// Phase 5, step 5, and every map change: see GlobalTick.
var bool bInteractionAdded;         // both: the tick that outlives maps is in place (EnsureInteraction); never reset
var float GlobalLastNow;            // both: Util.Now() at the last GlobalTick; it starts again on every map
var string GlobalMapName;           // both: the map at the last look
var float GlobalCheckTime;          // both: seconds since that look
var bool bEnterCampaignPending;     // client: a history has arrived and EnterCampaign has not run for it yet
// The game's transition map as a waiting room (OpenWatchMap, LeaveMissionForCampaign). It has no HUD and
// no pause menu, so GlobalTick watches the wait. Not reset with the session: a session that ended while
// this game stood there is exactly what must be noticed.
var bool bOwnTransition;            // client: this game opened the transition map itself and has not left it yet
var bool bOwnTransitionSeen;        // client: and has arrived on it
var float OwnTransitionSeconds;     // client: seconds since it opened it (before arriving), then seconds on it

// An invite waiting for the player's answer: who sent it. The client connects to this player.
var UniqueNetId PendingInviteFriendId;

// Goes up by one on every change. The lobby screen polls it with its own timer. The session
// lives for the whole game, so it must never hold a reference to a screen or other actor:
// the old map could then not be garbage collected and loading a save crashes.
var int ChangeCount;

var localized string strServerFailed;
var localized string strConnectFailed;
var localized string strConnectFailedIP;
var localized string strTryIP;
var localized string strNeedSave;
var localized string strUndoTitle;
var localized string strUndoText;
var localized string strLostTitle;
var localized string strLostText;
var localized string strLostAccept;
var localized string strHostBack;
var localized string strHostAwayClosed;
var localized string strClientActionTitle;
var localized string strActionLostTitle;
var localized string strActionLostText;
var localized string strRequestRefused;
var localized string strConnectionLost;
var localized string strPlayerLeft;
var localized string strInviteSent;
var localized string strInviteFailed;
var localized string strInviteChat;
var localized string strSomeone;
var localized string strInviteTitle;
var localized string strInviteText;
var localized string strInviteAccept;
var localized string strInviteDecline;
var localized string strInviteNotInMenu;
var localized string strNotOnAvenger;
var localized string strIronmanNotSupported;
var localized string strCampaignReceived;
var localized string strCampaignSendSize;
var localized string strCampaignHostProgress;
var localized string strCampaignClientProgress;
var localized string strCampaignClientProgressNoTotal;
var localized string strCampaignClientWaiting;
var localized string strCampaignHostRepair;
var localized string strDropHoldTitle;
var localized string strDropHoldText;
var localized string strDropHoldButton;
var localized string strCampaignClientRepair;
var localized string strCampaignMismatch;
var localized string strCampaignInvalid;
var localized string strClientArrived;
var localized string strArrivedClient;
var localized string strConnectionLostLoading;
var localized string strMirrorResync;
var localized string strMirrorGaveUp;
var localized string strHostOnMission;
var localized string strWatchBanner;
var localized string strWatchBannerMission;
var localized string strOrdersTitle;
var localized string strOrdersClosed;
var localized string strLockTitle;
var localized string strLockBanner;
var localized string strLockNotice;
var localized string strMissionTitle;
var localized string strMissionAsking;
var localized string strMissionYours;
var localized string strMissionRefused;
var localized string strMissionCancelled;
var localized string strMissionAskedHost;
var localized string strMissionStartedHost;
var localized string strMissionBannerHost;
var localized string strMissionSoldierHost;
var localized string strMissionSoldierClient;
var localized string strMissionReturning;
var localized string strMissionReturnFailed;
var localized string strMissionReturnMenu;
var localized string strAdoptingHost;
var localized string strAdoptingClient;
var localized string strReplaySummary;
var localized string strQueueNotice;
var localized string strQueueBlocked;
var localized string strQueueRefusedTitle;
var localized string strHandOverFailed;
var localized string strAdoptFailed;
var localized string strHostTimeStill;
var localized string strLostWaiting;
var localized string strWatchBannerLost;
var localized string strGeoscapeWaitTitleClient;
var localized string strGeoscapeWaitClient;
var localized string strGeoscapeWaitLineClient;
var localized string strGeoscapeWaitTitleHost;
var localized string strGeoscapeWaitHost;
var localized string strGeoscapeWaitLineHost;
var localized string strGeoscapeWaitSomething;
var localized string strWatchTitle;
var localized string strWatchOffer;
var localized string strWatchLoading;
var localized string strWatchStarted;
var localized string strWatchOver;
var localized string strWatchLost;
var localized string strWatchFailed;
var localized string strSkyrangerWaiting;
var localized string strAfterActionTitle;
var localized string strAfterActionPromote;
var localized string strWatchNotPossible;
var localized string strWatchFromMenu;
var localized string strSquadTitle;
var localized string strSquadYours;
var localized string strSquadTheirs;
var localized string strSquadOrderRefused;
var localized string strSquadGained;
var localized string strBackgroundScanTitle;
var localized string strBackgroundScanHost;
var localized string strBackgroundScanStopped;
var localized string strMapWaitTitle;
var localized string strMapWaitHost;
var localized string strMapWaitClient;
var localized string strMapWaitLineHost;
var localized string strMapWaitLineClient;
var localized string strMapWaitScanDone;
var localized string strMapWaitMonthEnd;
var localized string strMapWaitMission;
var localized string strMapWaitCovertAction;
var localized string strMapWaitUFO;
var localized string strMapWaitDoom;
var localized string strMapWaitRumor;
var localized string strMapWaitOther;
var localized string strBackgroundFlightTitle;
var localized string strBackgroundFlightHost;
var localized string strBackgroundFlightLanded;
var localized string strSquadLentToYou;
var localized string strSquadLentToYouBack;
var localized string strSquadLentByYou;
var localized string strSquadLentByYouBack;
var localized string strSquadNotUnderCommand;
var localized string strOrderNotUnderCommand;
var localized string strOrderNotYourTurn;
var localized string strOrderHostBusy;
var localized string strOrderNoLongerPossible;
var localized string strPanelNotUnderCommand;
var localized string strSquadSelectTitle;
var localized string strSquadSelectWaiting;
var localized string strSquadSelectLaunched;
var localized string strSquadSelectClosed;
var localized string strSquadSelectReopen;
var localized string strSquadSelectNotYourPlace;
var localized string strSquadSelectNobody;
var localized string strSquadSelectPanelHost;
var localized string strSquadSelectPanelClient;
var localized string strSquadSelectOtherReady;
var localized string strSquadSelectOtherChoosing;
var localized string strSquadSelectYouReady;
var localized string strSquadSelectPressReady;
var localized string strSquadSelectPanelClientBoth;
var localized string strSquadSelectPanelSecondSquadHost;
var localized string strSquadSelectSquadOf;
var localized string strSquadSelectPanelHostAll;
var localized string strSquadSelectPanelClientAll;
var localized string strSquadSelectPanelClientNext;
var localized string strSquadSelectNewSquad;
var localized string strSquadSelectPanelSecondSquadClient;
var localized string strSquadReadyYou;
var localized string strSquadReadyThem;
var localized string strSquadReadyIs;
var localized string strSquadReadyNot;
var localized string strSquadHostLaunchIsReady;
var localized string strSquadHostNextIsReady;
var localized string strSquadReadyDroppedHost;
var localized string strSquadReadyDroppedClient;
var localized string strSquadLaunchIn;
var localized string strSquadPlaceEditing;
var localized string strSquadOpenAsked;
var localized string strSquadOpenWaits;
var localized string strSquadOpenRefused;
var localized string strSquadOpenHost;
var localized string strSquadOpenHostWaits;
var localized string strSquadOpenButton;
var localized string strSquadOpenGaveUp;
var localized string strSquadNextIn;
var localized string strSquadHostWaitsReady;
var localized string strSquadClientMustReady;
var localized string strSquadSelectJoin;
var localized string strSquadSelectJoining;
var localized string strPanelWatching;
var localized string strPanelEnemyTurn;
var localized string strPanelYourOrders;
var localized string strPanelShowing;
var localized string strPanelOrderSent;
var localized string strPanelMissionOver;
var localized string strPanelOtherReady;
var localized string strPanelYouReady;
var localized string strPanelTheirSoldiers;
var localized string strPanelWaitingArrival;
var localized string strPanelOtherGone;
var localized string strPanelDone;
var localized string strTurnTitle;
var localized string strTurnOtherReady;
var localized string strTurnHeld;
var localized string strTurnHeldLoading;
var localized string strTurnNotNow;
var localized string strTogetherOn;
var localized string strTogetherOff;
var localized string strTogetherRequired;
var localized string strTogetherHostMission;
var localized string strTogetherAskedHost;
var localized string strTogetherStartingClient;
var localized string strTogetherRefused;
var localized string strTogetherJoining;

static function XComCoop_Session Get()
{
	return XComCoop_Session(class'XComEngine'.static.GetClassDefaultObject(class'XComCoop_Session'));
}

// --- Setup -----------------------------------------------------------------------------------

/// Listens for invites (Steam chat messages from friends). Called from the main menu, so
/// invites are caught even before the player opens the co-op screen.
function Init()
{
	local OnlinePlayerInterface PlayerInterface;

	EnsureInteraction();
	if (bInviteDelegateAdded)
	{
		return;
	}
	PlayerInterface = class'XComCoop_Util'.static.GetPlayerInterface();
	if (PlayerInterface == none)
	{
		Say("Session: Steam is not available, co-op is disabled");
		return;
	}
	PlayerInterface.AddFriendMessageReceivedDelegate(0, HandleFriendMessage);
	bInviteDelegateAdded = true;

	// Warm up the friends list so names are known when an invite arrives.
	PlayerInterface.ReadFriendsList(0);
	Say("Session: ready for co-op invites");
}

function AddNetDelegates()
{
	local XComGameStateNetworkManager NetMgr;

	EnsureInteraction();
	EnsureHeartbeat();
	// This game listens or joins now.
	SetNetLog(true);
	if (bNetDelegatesAdded)
	{
		return;
	}
	bNetDelegatesAdded = true;
	NetMgr = `XCOMNETMANAGER;
	NetMgr.AddReceiveRemoteCommandDelegate(HandleRemoteCommand);
	NetMgr.AddReceiveHistoryDelegate(HandleReceiveHistory);
	NetMgr.AddReceivePartialHistoryDelegate(HandleReceivePartialHistory);
	NetMgr.AddReceiveGameStateDelegate(HandleReceiveGameState);
	NetMgr.AddPlayerJoinedDelegate(HandlePlayerJoined);
	NetMgr.AddNotifyAcceptedConnectionDelegate(HandleAcceptedConnection);
	// Without this the game returns to the main menu when the connection closes.
	NetMgr.AddNotifyConnectionClosedDelegate(HandleConnectionClosed);
}

// --- Commands from the UI --------------------------------------------------------------------

/// Starts listening for the other player, who connects straight to this player's Steam ID.
///
/// No Steam lobby (tested between two PCs on 22.11.2026, see docs/KARTLEGGING-NETTVERK.md):
/// creating one starts a Steam game server, and from then until the game is closed the
/// game's Steam sockets go through that game server, both in and out. Its ID cannot be read
/// from script, so the other player could not find it. Invites go as Steam chat messages.
/// bOverIPArg: listen on plain IP instead (see HostOverIP).
function Host(optional bool bOverIPArg)
{
	if (IsActive())
	{
		return;
	}
	Reset();
	Init();

	bIsHost = true;
	bOverIP = bOverIPArg;
	class'XComCoop_Util'.static.GetMyId(HostId);
	if (!StartServer())
	{
		Fail(strServerFailed);
		return;
	}
	bHosting = true;
	SetState(eCoopState_WaitingForPlayer);
}

/// Connects to a friend who hosts: after an invite, or when the player picked the friend
/// from the list in the main menu.
function Join(UniqueNetId InHostId)
{
	if (IsActive())
	{
		Leave();
	}
	Reset();
	Init();

	bIsHost = false;
	HostId = InHostId;
	OtherPlayerName = class'XComCoop_Util'.static.GetFriendName(HostId);
	Say("Session: joining " $ OtherName());
	Connect();
}

/// Hosts over plain IP instead of Steam: the server listens on NetPort on every network the
/// PC is on, and the other player joins with the host's address (JoinOverIP). For a VPN such
/// as Hamachi, a LAN, or two copies of the game on one PC. Console: CoopHostLocal.
function HostOverIP()
{
	if (IsActive())
	{
		Say("Session: already in a session (" $ StateName() $ "). Press LEAVE first.");
		return;
	}
	Host(true);
}

/// Host, while waiting for a player: switches between Steam and plain IP and starts the
/// server again the new way. The choice is remembered for the next time.
function SetHostOverIP(bool bNewOverIP)
{
	if (!bIsHost || !bHosting || SessionState != eCoopState_WaitingForPlayer || bOverIP == bNewOverIP)
	{
		return;
	}
	bOverIP = bNewOverIP;
	class'XComCoop_Prefs'.static.RememberHostOverIP(bOverIP);
	Notices.Length = 0;
	// Closed and started again in the same moment, the new server never answered over IP
	// (27.11.2026); LEAVE and CO-OP again, seconds later, worked. The same pause as after a
	// player left (RestartServer).
	`XCOMNETMANAGER.Disconnect();
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.ServerRestartDelaySeconds, false, nameof(RestartServer), self);
	NotifyChanged();
}

/// Joins a host who listens over plain IP (HostOverIP). Address is an IP address or host
/// name, optionally with ":port". Console: CoopJoinLocal <address>.
function JoinOverIP(string Address)
{
	if (IsActive())
	{
		Leave();
	}
	Reset();
	Init();

	bIsHost = false;
	bOverIP = true;
	HostAddress = Address;
	Say("Session: joining the host at " $ Address $ " over IP");
	Connect();
}

/// Host only: invites a friend with a Steam chat message, which the friend's game turns into
/// a JOIN dialog (HandleFriendMessage). If it does not arrive, the friend can still pick the
/// host from the list in the main menu.
function bool Invite(UniqueNetId FriendId, string FriendName)
{
	local OnlinePlayerInterface PlayerInterface;
	local string Message;
	local bool bOk;

	if (!bIsHost || !bHosting)
	{
		return false;
	}
	PlayerInterface = class'XComCoop_Util'.static.GetPlayerInterface();
	Message = INVITE_PREFIX $ " " $ Repl(strInviteChat, "%PLAYER", class'XComCoop_Util'.static.GetMyName());
	bOk = PlayerInterface != none && PlayerInterface.SendMessageToFriend(0, FriendId, Message);
	Notices.AddItem(Repl(bOk ? strInviteSent : strInviteFailed, "%PLAYER", class'XComCoop_Util'.static.DisplayName(FriendName)));
	Say("Session: invite to " $ FriendName $ " " $ (bOk ? "sent" : "FAILED"));
	NotifyChanged();
	return bOk;
}

/// Host only: back to waiting for a player after a failed check.
function ResumeHosting()
{
	if (!bIsHost || !bHosting)
	{
		return;
	}
	Problems.Length = 0;
	Warnings.Length = 0;
	OtherPlayerName = "";
	bCompatSent = false;
	if (!StartServer())
	{
		Fail(strServerFailed);
		return;
	}
	SetState(eCoopState_WaitingForPlayer);
}

/// Closes the connection and stops hosting. With bKeepProblems the state ends as Failed and
/// the reasons stay visible; otherwise it ends as Idle.
function Leave(optional bool bKeepProblems)
{
	local XComGameStateNetworkManager NetMgr;
	local array<string> KeptProblems, KeptWarnings;
	local array<byte> NoParams;

	if (bKeepProblems)
	{
		KeptProblems = Problems;
		KeptWarnings = Warnings;
	}

	StopMirroring();
	class'XComCoop_Timers'.static.Cancel(nameof(AutoRejoin), self);
	EndQuietConnect(false);

	// Set the state first, so the connection-closed callback knows this was on purpose.
	SessionState = eCoopState_Idle;
	ConnectAttemptsLeft = 0;
	// The game's own network error handling comes back with the end of the session.
	GuardNetworkErrors();

	NetMgr = `XCOMNETMANAGER;
	if (NetMgr.HasServerConnection() || NetMgr.HasClientConnection())
	{
		// On purpose: the other player does not wait for this one to come back (HandleBye).
		if (class'XComCoop_Util'.static.IsConnected())
		{
			NoParams.Length = 0;
			SendCommand(CMD_BYE, NoParams);
		}
		NetMgr.Disconnect();
	}
	// Back to the game's own setting, so its multiplayer behaves as before.
	class'XComCoop_Util'.static.SetSteamRelay(false);
	bHosting = false;
	Say("Session: left");
	Reset();
	if (bKeepProblems && KeptProblems.Length > 0)
	{
		Problems = KeptProblems;
		Warnings = KeptWarnings;
		SessionState = eCoopState_Failed;
	}
	NotifyChanged();
}

function bool IsActive()
{
	return SessionState != eCoopState_Idle && SessionState != eCoopState_Failed;
}

// --- Invites ---------------------------------------------------------------------------------

/// Every Steam chat message from a friend comes here while the game runs. Only the ones that
/// start with INVITE_PREFIX are invites (see Invite).
function HandleFriendMessage(byte LocalUserNum, UniqueNetId SendingPlayer, string SendingNick, string Message)
{
	local string FriendName;

	if (Left(Message, Len(INVITE_PREFIX)) != INVITE_PREFIX)
	{
		return;
	}
	FriendName = SendingNick != "" ? SendingNick : class'XComCoop_Util'.static.GetFriendName(SendingPlayer);
	FriendName = class'XComCoop_Util'.static.DisplayName(FriendName);
	if (FriendName == "")
	{
		FriendName = strSomeone;
	}
	Say("Session: invite from " $ FriendName);

	if (IsActive() && HostId == SendingPlayer)
	{
		return;
	}
	if (!class'XComCoop_Util'.static.IsInShell())
	{
		// Only joins from the main menu.
		ShowMessage(strInviteTitle, Repl(strInviteNotInMenu, "%PLAYER", FriendName));
		return;
	}
	PendingInviteFriendId = SendingPlayer;
	ShowInviteDialog(FriendName);
}

function ShowInviteDialog(string FriendName)
{
	local XComPresentationLayerBase Pres;
	local TDialogueBoxData DialogData;

	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres == none)
	{
		return;
	}
	DialogData.eType = eDialog_Normal;
	DialogData.strTitle = strInviteTitle;
	DialogData.strText = Repl(strInviteText, "%PLAYER", FriendName);
	DialogData.strAccept = strInviteAccept;
	DialogData.strCancel = strInviteDecline;
	DialogData.fnCallback = HandleInviteDialog;
	Pres.UIRaiseDialog(DialogData);
}

function HandleInviteDialog(Name eAction)
{
	local UniqueNetId EmptyId;

	if (eAction == 'eUIAction_Accept' && PendingInviteFriendId != EmptyId)
	{
		AcceptInvite(PendingInviteFriendId);
	}
	PendingInviteFriendId = EmptyId;
}

function AcceptInvite(UniqueNetId InviterId)
{
	class'XComCoop_UILobby'.static.Open();
	Join(InviterId);
}

function ShowMessage(string Title, string Text)
{
	local XComPresentationLayerBase Pres;
	local TDialogueBoxData DialogData;

	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres == none)
	{
		return;
	}
	DialogData.eType = eDialog_Normal;
	DialogData.strTitle = Title;
	DialogData.strText = Text;
	DialogData.strAccept = class'UIUtilities_Text'.default.m_strGenericOK;
	Pres.UIRaiseDialog(DialogData);
}

// --- Network ---------------------------------------------------------------------------------

function bool StartServer()
{
	local XComGameStateNetworkManager NetMgr;
	local URL ServerURL;
	local string Error, Mode;

	NetMgr = `XCOMNETMANAGER;
	if (NetMgr.HasServerConnection() || NetMgr.HasClientConnection())
	{
		NetMgr.Disconnect();
	}
	AddNetDelegates();
	ServerURL.Port = class'XComCoop_Config'.default.NetPort;
	if (bOverIP)
	{
		// Plain IP: without "steamsockets" the game's net driver listens on a normal UDP port.
		// With it, the network manager also redirects IP connections to Steam sockets, so the
		// two ways cannot be offered at the same time.
		Mode = "over IP";
	}
	else
	{
		// Before the server exists, so the client's connection can use Steam's relay.
		class'XComCoop_Util'.static.SetSteamRelay(class'XComCoop_Config'.default.bAllowSteamRelay);
		ServerURL.Op.AddItem("steamsockets");
		Mode = "relay=" $ class'XComCoop_Config'.default.bAllowSteamRelay;
	}
	NetMgr.CreateServer(ServerURL, Error);
	Say("Session: server on port " $ ServerURL.Port $ " " $ Mode $ " error='" $ Error $ "' netmode="
		$ int(class'WorldInfo'.static.GetWorldInfo().NetMode));
	return Error == "";
}

/// Host: listens again after the other player left (see HandleConnectionClosed), or closed the
/// connection for its own mission (phase 4, ClientAway).
function RestartServer()
{
	if (!bIsHost || !bHosting || (SessionState != eCoopState_WaitingForPlayer && SessionState != eCoopState_ClientAway))
	{
		return;
	}
	if (!StartServer())
	{
		Fail(strServerFailed);
	}
}

function Connect()
{
	local XComGameStateNetworkManager NetMgr;
	local URL ClientURL;
	local string Error, Mode;

	// The state first: the closed callbacks of what is taken down here see a join in progress.
	SetState(eCoopState_Connecting);
	// A try of its own (AutoRejoin) goes first.
	EndQuietConnect(true);
	NetMgr = `XCOMNETMANAGER;
	if (NetMgr.HasServerConnection() || NetMgr.HasClientConnection())
	{
		NetMgr.Disconnect();
	}
	AddNetDelegates();
	Mode = BuildClientURL(ClientURL);
	bOtherSaidBye = false;
	NetMgr.CreateClient(ClientURL, Error);
	Say("Session: connecting to " $ ClientURL.Host $ ":" $ ClientURL.Port $ " " $ Mode $ " error='" $ Error $ "'");
	if (Error != "")
	{
		Fail(strConnectFailed);
		return;
	}

	// Same as the game's own flow: ask the host for a connection after a short delay.
	ConnectAttemptsLeft = class'XComCoop_Config'.default.ConnectAttempts;
	ScheduleConnectAttempt();
}

/// The host's address for CreateClient: IP and port, or the host's Steam ID. Returns how, for the log.
function string BuildClientURL(out URL ClientURL)
{
	local string AddressHost;
	local int AddressPort;

	ClientURL.Port = class'XComCoop_Config'.default.NetPort;
	if (bOverIP)
	{
		AddressPort = ClientURL.Port;
		SplitAddress(HostAddress, AddressHost, AddressPort);
		ClientURL.Host = AddressHost;
		ClientURL.Port = AddressPort;
		return "over IP";
	}
	// Straight to the host's own Steam ID. That only works because nobody makes a Steam
	// lobby (see Host), and with Steam's relay on (see XComCoop_Util.SetSteamRelay).
	class'XComCoop_Util'.static.SetSteamRelay(class'XComCoop_Config'.default.bAllowSteamRelay);
	ClientURL.Host = class'XComCoop_Util'.static.IdToSteamAddress(HostId);
	ClientURL.Op.AddItem("steamsockets");
	return "relay=" $ class'XComCoop_Config'.default.bAllowSteamRelay;
}

function ScheduleConnectAttempt()
{
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.ConnectRetrySeconds, false, nameof(ConnectAttempt), self);
}

function ConnectAttempt()
{
	local OnlineGameInterfaceXCom GameInterface;

	if (SessionState != eCoopState_Connecting)
	{
		return;
	}
	if (ConnectAttemptsLeft <= 0)
	{
		if (bReturningFromMission)
		{
			// Phase 4: the campaign here holds the mission's results. Stay on the Avenger and let the
			// player try again (REJOIN) instead of ending the session.
			Say("Session: could not reach " $ OtherName() $ " after the mission; waiting for REJOIN");
			SetState(eCoopState_ClientAway);
			`XCOMNETMANAGER.Disconnect();
			ShowBanner(strMissionTitle, Repl(strMissionReturnFailed, "%PLAYER", OtherName()), eUIState_Warning);
			Notices.AddItem(Repl(strMissionReturnFailed, "%PLAYER", OtherName()));
			NotifyChanged();
			return;
		}
		if (!bIsHost && class'XComCoop_Util'.static.IsInStrategy() && class'XComCoop_Config'.default.bClientRejoinsByItself)
		{
			// REJOIN from the Avenger, and the host did not answer: wait there and try again by
			// itself, instead of leaving the campaign copy.
			Say("Session: could not reach " $ OtherName() $ "; waiting on the Avenger and trying again by itself");
			EnterLostConnection(true);
			return;
		}
		if (bOverIP)
		{
			Problems.AddItem(Repl(strConnectFailedIP, "%ADDRESS", HostAddress));
		}
		else
		{
			Problems.AddItem(strConnectFailed);
			// Steam between two PCs has not worked yet; IP through a VPN has.
			Warnings.AddItem(strTryIP);
		}
		Leave(true);
		return;
	}
	ConnectAttemptsLeft--;
	if (!bOverIP)
	{
		// For the log: whether Steam has a P2P session with the host. In the tests on 22.11
		// and 27.11.2026 the host never saw a request at all.
		GameInterface = class'XComCoop_Util'.static.GetGameInterface();
		if (GameInterface != none)
		{
			`log("Session: connect attempt, Steam P2P session with the host: "
				$ (GameInterface.GetP2PSessionState(HostId) ? "active" : "none"),, 'XComCoop');
		}
	}
	`XCOMNETMANAGER.ForceConnectionAttempt();
	ScheduleConnectAttempt();
}

/// "host" or "host:port". OutPort keeps its value when the address has none.
static function SplitAddress(string Address, out string OutHost, out int OutPort)
{
	local int Colon;
	local string PortText;

	Colon = InStr(Address, ":");
	if (Colon != INDEX_NONE)
	{
		PortText = Mid(Address, Colon + 1);
		if (class'XComCoop_Util'.static.IsDigits(PortText))
		{
			OutHost = Left(Address, Colon);
			OutPort = int(PortText);
			return;
		}
	}
	OutHost = Address;
}

function HandlePlayerJoined(string RequestURL, string Address, const UniqueNetId UniqueId, bool bSupportsAuth)
{
	// The host gets this too, when a client has connected.
	if (bIsHost)
	{
		return;
	}
	if (bQuietConnecting && SessionState == eCoopState_HostAway)
	{
		// The host is back (AutoRejoin): on as after REJOIN.
		Say("Session: " $ OtherName() $ " answered; joining again by itself");
		class'XComCoop_Timers'.static.Cancel(nameof(QuietConnectAttempt), self);
		bQuietConnecting = false;
		StopMirroring();
		Problems.Length = 0;
		Warnings.Length = 0;
		bHostInMission = false;
		bConnectionLost = false;
		bCompatSent = false;
		bOtherSaidBye = false;
		SetState(eCoopState_Connecting);
	}
	if (SessionState != eCoopState_Connecting)
	{
		return;
	}
	Say("Session: connected to the host");
	NoteHeard();
	bHostInMission = false;
	bConnectionLost = false;
	SetState(eCoopState_Checking);
	SendCompat();
	if (class'XComCoop_Util'.static.IsInStrategy())
	{
		// Joining again from the Avenger: a host that still holds the old connection does not
		// answer the version check (HandleCompatCommand), so the client would wait for ever.
		class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.CompatAnswerTimeoutSeconds, false, nameof(CompatAnswerTimeout), self);
	}
}

/// Client, joining again from the Avenger: no answer to the version check. Back to waiting, and
/// the next try comes later (the host has dropped the old connection by then).
function CompatAnswerTimeout()
{
	if (bIsHost || SessionState != eCoopState_Checking || !class'XComCoop_Util'.static.IsInStrategy())
	{
		return;
	}
	Say("Session: no answer from " $ OtherName() $ " to the version check; trying again later");
	if (bReturningFromMission)
	{
		// Phase 4: this campaign holds the mission's results; wait on the Avenger for REJOIN, as
		// when the connection fails (ConnectAttempt).
		SetState(eCoopState_ClientAway);
		`XCOMNETMANAGER.Disconnect();
		ShowBanner(strMissionTitle, Repl(strMissionReturnFailed, "%PLAYER", OtherName()), eUIState_Warning);
		NotifyChanged();
		return;
	}
	EnterLostConnection(true);
}

/// Host: the game's server has a new connection. Not yet the other player for sure: the server
/// takes any packet from an address it does not know for a new connection (see StartClosedReview).
/// Who it is shows when the compatibility info comes (HandleCompatCommand).
function HandleAcceptedConnection(int ConnectionIdx)
{
	Say("Session: a connection came in (index " $ ConnectionIdx $ ", " $ ConnectionCount() $ " open)");
	NoteHeard();
	bOtherSaidBye = false;
	if (bIsHost && (SessionState == eCoopState_WaitingForPlayer || SessionState == eCoopState_ClientAway))
	{
		// The client sends its compatibility info first; we answer when it arrives.
		StateBeforeChecking = SessionState;
		SetState(eCoopState_Checking);
	}
}

/// Connections the game's network manager holds, open or not yet taken down. For the log.
function int ConnectionCount()
{
	return `XCOMNETMANAGER.Connections.Length;
}

function HandleConnectionClosed(int ConnectionIdx)
{
	local float NowTime;
	local bool bRepeated;

	if (!bIsHost && bTakingDownDead)
	{
		// This game is closing a connection it already took for closed (TakeConnectionForLost).
		return;
	}
	if (bIsHost)
	{
		// The game can report a closed connection it still holds again and again (seen on the client
		// on 01.12.2026). The host no longer starts the server again for every one, so the same
		// report within a heartbeat counts once.
		NowTime = class'XComCoop_Util'.static.Now();
		bRepeated = bClosedSeen && ConnectionIdx == LastClosedIdx && NowTime >= LastClosedAt
			&& NowTime - LastClosedAt < class'XComCoop_Config'.default.HeartbeatIntervalSeconds;
		bClosedSeen = true;
		LastClosedIdx = ConnectionIdx;
		LastClosedAt = NowTime;
		if (bRepeated)
		{
			return;
		}
	}
	Say("Session: connection closed in state " $ StateName() $ (bIsHost ? " (index " $ ConnectionIdx $ ", " $ ConnectionCount() $ " held)" : ""));
	if (SendingCommand != "")
	{
		// From inside SendCommand: the game closed it over what this game was sending.
		Say("Session: WARNING the game closed the connection while sending " $ SendingCommand $ " with " $ SendingCommandBytes
			$ " bytes (too big for one command? see MaxCommandBytes)");
	}
	if (bIsHost)
	{
		switch (SessionState)
		{
		case eCoopState_Checking:
		case eCoopState_Ready:
		case eCoopState_SendingCampaign:
		case eCoopState_InCampaign:
			// A connection the game closed over a command of this game's was the other player's:
			// a command goes to every connection, and the same size fails on each.
			if (bOtherSaidBye || SendingCommand != "" || !class'XComCoop_Util'.static.IsConnected())
			{
				HostPlayerLeft();
			}
			else
			{
				// Another connection is still open, and script cannot tell which one closed.
				StartClosedReview(ConnectionIdx);
			}
			break;
		case eCoopState_ClientAway:
			// Phase 4: expected, the client closed the connection for its mission. Listen again so it
			// can come back with the results; the state stays (and keeps time still).
			bCompatSent = false;
			class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.ServerRestartDelaySeconds, false, nameof(RestartServer), self);
			break;
		default:
			break;
		}
		return;
	}

	if (bReturningFromMission && SessionState != eCoopState_ClientAway)
	{
		// Phase 4: lost while handing over the mission's results. The campaign here still has them;
		// wait on the Avenger for REJOIN.
		SetState(eCoopState_ClientAway);
		ShowBanner(strMissionTitle, Repl(strMissionReturnFailed, "%PLAYER", OtherName()), eUIState_Warning);
		Notices.AddItem(Repl(strMissionReturnFailed, "%PLAYER", OtherName()));
		NotifyChanged();
		return;
	}
	if (bWatchingTactical && SessionState == eCoopState_InCampaign)
	{
		// Phase 5: the host closed the connection to go back to the Avenger, or it was lost.
		EndTacticalWatch();
		return;
	}
	if (bHostMissionLink && SessionState == eCoopState_HostAway)
	{
		// Phase 5: the connection to the host during its mission closed (the mission is over, or it
		// was lost). Waiting goes on as before the host listened there; the closed connection goes
		// first, then AutoRejoin finds the host back on the Avenger.
		Say("Session: the connection to " $ OtherName() $ " during its mission closed");
		bHostMissionLink = false;
		bClosedConnectionCleared = false;
		bWatchRequested = false;
		if (!IsStrategyRunning())
		{
			// On the mission's map, waiting for the mission (OpenWatchMap): the Avenger's timer for
			// joining again ended with its map.
			StartAutoRejoin();
		}
	}
	switch (SessionState)
	{
	case eCoopState_ClientAway:
		// Phase 4: closed by this client for its mission.
		break;
	case eCoopState_Checking:
	case eCoopState_Ready:
		if (!bOtherSaidBye && bMirrorReady && class'XComCoop_Config'.default.bClientRejoinsByItself
			&& class'XComCoop_Util'.static.IsInStrategy())
		{
			// Lost while joining again from the Avenger: wait there and try again by itself.
			EnterLostConnection(false);
			break;
		}
		if (!bOtherSaidBye && bWatchingTactical && class'XComCoop_Config'.default.bClientRejoinsByItself
			&& class'XComCoop_Util'.static.IsInTactical() && !IsOnTransitionMap())
		{
			// Phase 5: the same while joining again from the mission this game watched (after it, or after
			// a lost connection): stay there and try again by itself.
			EndTacticalWatch();
			break;
		}
		Problems.AddItem(strConnectionLost);
		Leave(true);
		break;
	case eCoopState_LoadingCampaign:
		if (ReceivedFingerprint == "" && bWatchingTactical && bTacticalWatch
			&& class'XComCoop_Util'.static.IsInTactical() && !IsOnTransitionMap())
		{
			// Phase 5: lost while the host's mission was on its way here once more (watching again after
			// a lost connection); this game still stands in the mission as it was. As any connection
			// lost while watching: stay, and join again by itself. Before 04.12.2026 the session ended
			// here, which left the player in a mission that stood still.
			Say("Session: the connection closed before " $ OtherName() $ "'s mission came again; staying in the mission");
			EndTacticalWatch();
		}
		else if (ReceivedFingerprint == "")
		{
			// Lost before the campaign arrived: nothing to load.
			Problems.AddItem(strConnectionLost);
			Leave(true);
			// Phase 5: waiting for it on the transition map, there is nothing to go back to (on the way
			// there, GlobalTick does this on arrival).
			LeaveTransitionMap();
		}
		else
		{
			// We have the campaign; load it anyway and report the lost connection.
			Notices.AddItem(strConnectionLostLoading);
			NotifyChanged();
		}
		break;
	case eCoopState_InCampaign:
		// The host left on purpose (CMD_BYE), or this client does not wait: the campaign on
		// screen is the host's, and on its own only a copy, so the player goes back to the main
		// menu (after a dialog that says why). The state changes first, so nothing runs twice.
		StopMirroring();
		if (!bOtherSaidBye && class'XComCoop_Config'.default.bClientRejoinsByItself && class'XComCoop_Util'.static.IsInStrategy())
		{
			// Lost (01.12.2026: twice, some 20 s after the last word, while a window was in the
			// background): stay on the Avenger, keep what the player does as during a host
			// mission, and join again by itself; the host sends the campaign again.
			EnterLostConnection(false);
			break;
		}
		Problems.AddItem(strConnectionLost);
		SetState(eCoopState_Failed);
		ShowLostDialog();
		break;
	case eCoopState_HostAway:
		if (bQuietConnecting)
		{
			// A try of its own to join again that got nowhere; AutoRejoin tries later.
			break;
		}
		// Expected: the host closes the connection for its mission. Wait on the Avenger. The
		// closed connection stays in the network manager until it is taken down: on 01.12.2026
		// it was reported closed every frame for minutes, and REJOIN stayed hidden.
		if (!bConnectionLost)
		{
			Notices.AddItem(Repl(strHostAwayClosed, "%PLAYER", OtherName()));
		}
		if (!bClosedConnectionCleared)
		{
			class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.ServerRestartDelaySeconds, false, nameof(ClearClosedConnection), self);
		}
		NotifyChanged();
		break;
	default:
		break;
	}
}

// --- Host: whose connection closed? ----------------------------------------------------------
//
// The game's server takes any packet from an address it does not know for a new connection (the
// engine's net driver does), and the network manager reports it accepted and, when it dies, closed,
// exactly like the other player's. Until 02.12.2026 the host took every closed connection for the
// other player leaving and started the server again, which closes the real connection too.
// That evening the client lost the connection all the time, and its logs showed a fixed rhythm:
// with nothing going on, 60.93 s from one loss to the next, six times in a row; with the clock
// running, flights or updates, sooner. That is the game's 60 s for a connection that hears nothing
// (InitialConnectTimeout), plus the 0.5 s the client waits before it takes its closed connection
// down, plus the 0.5 s before the host starts the server again. So read from the client's side
// only (the host's log was not at hand): the client's old connection goes on sending for that half
// second, to a server the host has just started again; the server takes it for a new connection;
// nobody answers on it; it dies 60 s later, or sooner when messages nobody confirms pile up on it;
// and the host starts the server again, which makes the next one.
// Script cannot tell which connection closed. So the host waits for a word from the other player:
// a message after the close came over a connection that is still open (EndClosedReview).

/// Host: the other player's connection is gone, or the one that closed never said who it was.
function HostPlayerLeft()
{
	bClosedUnderReview = false;
	bClosedSilenceSeen = false;
	bHostAloneSeen = false;
	if (!bIsHost)
	{
		return;
	}
	if (SessionState == eCoopState_Checking && !bCompatSent)
	{
		// Nobody said who they were on it. Back to waiting as before it came in, and a mission of
		// the client's stays as it was.
		Say("Session: the connection closed before anyone said who they were; waiting as before");
		SetState(StateBeforeChecking == eCoopState_ClientAway ? eCoopState_ClientAway : eCoopState_WaitingForPlayer);
		class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.ServerRestartDelaySeconds, false, nameof(RestartServer), self);
		return;
	}
	if (SessionState != eCoopState_Checking && SessionState != eCoopState_Ready
		&& SessionState != eCoopState_SendingCampaign && SessionState != eCoopState_InCampaign)
	{
		return;
	}
	// Keep the lobby open so the host can invite again. The state changes first and the
	// server starts again later: StartServer disconnects, the game then reports this
	// closed connection once more, and calling it from here looped until the game
	// crashed (22.11.2026, when the host quit the game). The timer also never fires
	// while the game shuts down.
	// A client that had the campaign gets it again by itself when it is back.
	bResendOnRejoin = bResendOnRejoin || SessionState == eCoopState_InCampaign || SessionState == eCoopState_SendingCampaign;
	if (bClientMission)
	{
		// Phase 4: lost before the client's mission began (or while it brought it back): the
		// mission is off, and the client's copy goes when it is back.
		Say("Session: the client's mission is off, the connection closed before it began");
		ResetMissionFlags();
	}
	bWaitingForQueuedRequests = false;
	StopMirroring();
	Notices.AddItem(Repl(strPlayerLeft, "%PLAYER", OtherName()));
	OtherPlayerName = "";
	bCompatSent = false;
	SetState(eCoopState_WaitingForPlayer);
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.ServerRestartDelaySeconds, false, nameof(RestartServer), self);
}

/// Host: a connection closed while the game still holds another. Whose it was shows when the other
/// player speaks (EndClosedReview), or stays silent (WatchHostConnections).
function StartClosedReview(int ConnectionIdx)
{
	if (bClosedUnderReview && class'XComCoop_Util'.static.Now() >= ClosedNoticedAt)
	{
		// One wait at a time; the first one covers this one too.
		return;
	}
	bClosedUnderReview = true;
	bClosedSilenceSeen = false;
	ClosedNoticedAt = class'XComCoop_Util'.static.Now();
	Say("Session: a connection closed (index " $ ConnectionIdx $ ") and another is open; a word from " $ OtherName() $ " shows whose it was");
}

/// Host: the other player spoke after a connection closed, so that one was not theirs.
function EndClosedReview()
{
	if (!bClosedUnderReview)
	{
		return;
	}
	bClosedUnderReview = false;
	bClosedSilenceSeen = false;
	StrayConnectionsClosed++;
	Say("Session: " $ OtherName() $ " is still here; the closed connection was a stray one (number " $ StrayConnectionsClosed $ " this session)");
}

/// Host, every heartbeat: ends the wait after a closed connection when the other player stays
/// silent, and notices when no connection is open any more without the game having said so.
function WatchHostConnections()
{
	local float Waited, Grace;

	if (!bIsHost || !IsConnectedState())
	{
		bClosedUnderReview = false;
		bClosedSilenceSeen = false;
		bHostAloneSeen = false;
		return;
	}
	if (!class'XComCoop_Util'.static.IsConnected())
	{
		// Twice in a row, so the moment between two connections is not taken for it.
		if (!bHostAloneSeen)
		{
			bHostAloneSeen = true;
			return;
		}
		Say("Session: no connection is open any more");
		HostPlayerLeft();
		return;
	}
	bHostAloneSeen = false;
	if (!bClosedUnderReview)
	{
		return;
	}
	Waited = class'XComCoop_Util'.static.Now() - ClosedNoticedAt;
	// A client that loads a map says nothing meanwhile.
	Grace = bClientLoading ? class'XComCoop_Config'.default.CampaignTransferTimeoutSeconds : class'XComCoop_Config'.default.ClosedConnectionReviewSeconds;
	// Waited < 0: a new map, where Now() starts again.
	if (Waited >= 0 && Waited < Grace)
	{
		return;
	}
	if (Waited >= 0 && !bClosedSilenceSeen)
	{
		// Once more: after a long frame here, the other player's words are read after this timer.
		bClosedSilenceSeen = true;
		return;
	}
	Say("Session: no word from " $ OtherName() $ " since a connection closed "
		$ class'XComCoop_Util'.static.FormatSeconds(Waited) $ " s ago; it was theirs");
	HostPlayerLeft();
}

/// Host: the client's compatibility info came while the host still counts it as connected. The
/// client sends it once per connection, so it is back on a new one, and the game has not reported
/// its old one closed yet (a silent connection lives 60 s). On as when it left and came back, but
/// the server stays up; the old connection is a stray one from here on.
function HostClientReconnected()
{
	Say("Session: " $ OtherName() $ " is back on a new connection; starting over with it");
	bClosedUnderReview = false;
	bClosedSilenceSeen = false;
	bResendOnRejoin = bResendOnRejoin || SessionState == eCoopState_InCampaign || SessionState == eCoopState_SendingCampaign;
	if (bClientMission)
	{
		Say("Session: the client's mission is off, its connection was replaced before it began");
		ResetMissionFlags();
	}
	bWaitingForQueuedRequests = false;
	StopMirroring();
	bCompatSent = false;
	StateBeforeChecking = eCoopState_WaitingForPlayer;
	SetState(eCoopState_Checking);
}

/// Client: true while the campaign on screen is the host's (loading it or watching it). Not
/// while the client leads a mission (phase 4): then the campaign is its own.
function bool IsWatching()
{
	return !bIsHost && !bLocalMission
		&& (SessionState == eCoopState_InCampaign || SessionState == eCoopState_LoadingCampaign || SessionState == eCoopState_HostAway)
		&& class'XComCoop_Util'.static.IsInStrategy();
}

/// Client, watching: its Geoscape must not run time or game logic of its own; only the host
/// runs the campaign (X2EventListener_XComCoop). Asked in every frame in which time would pass.
/// Host (phase 4): time stands still while the client leads a mission (DESIGN.md, chapter 4);
/// the host's campaign is taken over by the client's when it is back.
function bool ShouldFreezeGeoscape()
{
	if (bIsHost)
	{
		return bClientMission && class'XComCoop_Config'.default.bFreezeTimeDuringClientMission && class'XComCoop_Util'.static.IsInStrategy();
	}
	if (!IsWatching())
	{
		return false;
	}
	if (!bLoggedGeoscapeFreeze)
	{
		bLoggedGeoscapeFreeze = true;
		`log("Session: held the client's Geoscape still (time would have run here); only the host runs the campaign",, 'XComCoop');
	}
	return true;
}

/// Client: the listener that holds the Geoscape still is registered once per strategy load.
/// The event manager changes with every update from the host; if the listener is gone, it is
/// registered again (and the log says so).
function EnsureGeoscapeListener()
{
	if (class'X2EventListener_XComCoop'.static.EnsureRegistered())
	{
		`log("Session: the Geoscape listener was missing from the event manager; registered it again",, 'XComCoop');
	}
}

/// Client: the connection to the host closed while watching. One button: the main menu.
function ShowLostDialog()
{
	local XComPresentationLayerBase Pres;
	local TDialogueBoxData DialogData;

	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres == none)
	{
		ReturnToMainMenu();
		return;
	}
	DialogData.eType = eDialog_Normal;
	DialogData.strTitle = strLostTitle;
	DialogData.strText = Repl(strLostText, "%PLAYER", OtherName());
	DialogData.strAccept = strLostAccept;
	DialogData.fnCallback = HandleLostDialog;
	Pres.UIRaiseDialog(DialogData);
}

function HandleLostDialog(Name eAction)
{
	ReturnToMainMenu();
}

/// Client: leaves the host's campaign for the main menu, the way the pause menu's EXIT GAME
/// does (UIPauseMenu.Disconnect). Call Leave first if the session should end.
function ReturnToMainMenu()
{
	local XComPresentationLayerBase Pres;
	local PlayerController PC;

	if (!class'XComCoop_Util'.static.IsInStrategy())
	{
		return;
	}
	Say("Session: back to the main menu");
	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres != none)
	{
		if (Pres.m_kNarrativeUIMgr != none)
		{
			Pres.m_kNarrativeUIMgr.EndCurrentConversation(true);
		}
		Pres.UIEndGame();
	}
	`XCOMHISTORY.ResetHistory();
	PC = class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController();
	if (PC != none)
	{
		PC.ConsoleCommand("disconnect");
	}
}

// --- Commands of any size --------------------------------------------------------------------
//
// The game sends a remote command as one bunch, and a bunch has to fit in one network packet (the
// engine's usual size is 512 bytes with all headers; not measured here). With more parameters than
// that leaves room for, the game logs "Error: XCom channel bunch overflowed" and closes the
// connection. Found on 02.12.2026 in the host's log:
// in a mission, every lost connection came right after a popup went out (UIWorldMessage, ten times
// in six minutes), and the losses on the Avenger all evening fit the same (alerts with staff or
// loot in them, as when a room is cleared). 397 bytes of parameters go through (the compatibility
// info with 8 mods), so that one would have failed with a few more mods. Everything the mod sends
// now goes through SendCommand, which sends a big command in parts of at most MaxCommandBytes; the
// other side puts them together (HandlePart) and handles the command as if it had come whole.

/// Both: sends a command to the other player, in parts when it is too big for one of the game's.
function SendCommand(string Command, array<byte> Params)
{
	local XComGameStateNetworkManager Mgr;
	local array<byte> Part;
	local int MaxBytes, Room, Count, Index, Offset, i;

	Mgr = `XCOMNETMANAGER;
	MaxBytes = class'XComCoop_Config'.default.MaxCommandBytes;
	// The game reports a connection it closes over a command from inside the call that sends it
	// (HandleConnectionClosed), so that one knows which command it was.
	SendingCommand = Command;
	SendingCommandBytes = Params.Length;
	if (MaxBytes <= 0 || Params.Length <= MaxBytes)
	{
		Mgr.SendRemoteCommand(Command, Params);
		SendingCommand = "";
		return;
	}
	PartTransfersSent++;
	// How much room a part has after its header (with the biggest numbers, should their size vary).
	WritePartHeader(Part, PartTransfersSent, MaxInt, MaxInt, Command);
	Room = MaxBytes - Part.Length;
	if (Room <= 0)
	{
		Say("Session: WARNING " $ Command $ " (" $ Params.Length $ " bytes) not sent: MaxCommandBytes " $ MaxBytes $ " leaves no room for a part");
		SendingCommand = "";
		return;
	}
	Count = (Params.Length + Room - 1) / Room;
	`log("Session: " $ Command $ " has " $ Params.Length $ " bytes, more than one command holds; sent in " $ Count $ " parts",, 'XComCoop');
	Offset = 0;
	for (Index = 0; Index < Count; Index++)
	{
		WritePartHeader(Part, PartTransfersSent, Index, Count, Command);
		for (i = 0; i < Room && Offset < Params.Length; i++)
		{
			Part.AddItem(Params[Offset]);
			Offset++;
		}
		Mgr.SendRemoteCommand(CMD_PART, Part);
	}
	SendingCommand = "";
}

/// CMD_PART wire format: which big command (a running number), which part, how many parts, the
/// command's name, then this part's bytes of its parameters.
static function WritePartHeader(out array<byte> Part, int Transfer, int Index, int Count, string Command)
{
	Part.Length = 0;
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Transfer, Part);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Index, Part);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Count, Part);
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(Command, Part);
}

/// Both: one part of a big command. The connection keeps the order, so the parts come one after
/// the other; a part that does not follow drops the whole command.
function HandlePart(array<byte> RawParams)
{
	local array<byte> Whole;
	local string Command;
	local int Transfer, Index, Count, i;

	if (RawParams.Length == 0) return;
	Transfer = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	if (RawParams.Length == 0) return;
	Index = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	if (RawParams.Length == 0) return;
	Count = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	if (RawParams.Length == 0) return;
	Command = class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams);
	if (Index == 0)
	{
		PartTransfer = Transfer;
		PartCommand = Command;
		PartNext = 0;
		PartBuffer.Length = 0;
	}
	if (Count <= 0 || Command == CMD_PART || Transfer != PartTransfer || Command != PartCommand || Index != PartNext)
	{
		Say("Session: WARNING part " $ Index $ " of " $ Count $ " of " $ Command $ " does not follow (waiting for part " $ PartNext $ " of '" $ PartCommand $ "'); dropped");
		PartNext = -1;
		PartBuffer.Length = 0;
		return;
	}
	for (i = 0; i < RawParams.Length; i++)
	{
		PartBuffer.AddItem(RawParams[i]);
	}
	PartNext++;
	if (PartNext < Count)
	{
		return;
	}
	Whole = PartBuffer;
	PartBuffer.Length = 0;
	PartNext = -1;
	HandleRemoteCommand(Command, Whole);
}

function HandleRemoteCommand(string Command, array<byte> RawParams)
{
	NoteHeard();
	if (bIsHost)
	{
		// Only an open connection carries a message.
		EndClosedReview();
	}
	if (Command == CMD_PART)
	{
		HandlePart(RawParams);
		return;
	}
	if (Command == CMD_PING)
	{
		// Only so the connection always carries something (Heartbeat).
		return;
	}
	if (Command == CMD_COMPAT)
	{
		HandleCompatCommand(RawParams);
	}
	else if (Command == CMD_CAMPAIGN)
	{
		HandleCampaignCommand(RawParams);
	}
	else if (Command == CMD_CAMPAIGN_ACK)
	{
		HandleCampaignAck(RawParams);
	}
	else if (Command == CMD_CAMPAIGN_PROGRESS)
	{
		HandleCampaignProgress(RawParams);
	}
	else if (Command == CMD_CAMPAIGN_MISSING)
	{
		HandleCampaignMissing(RawParams);
	}
	else if (Command == CMD_UPDATE_PROGRESS)
	{
		HandleUpdateProgress(RawParams);
	}
	else if (Command == CMD_UPDATE_MISSING)
	{
		HandleUpdateMissing(RawParams);
	}
	else if (Command == CMD_ARRIVED)
	{
		HandleArrived(RawParams);
	}
	else if (Command == CMD_MIRROR)
	{
		HandleMirrorCommand(RawParams);
	}
	else if (Command == CMD_MIRROR_ACK)
	{
		HandleMirrorAck(RawParams);
	}
	else if (Command == CMD_CLOCK)
	{
		HandleClock(RawParams);
	}
	else if (Command == CMD_MOVE)
	{
		HandleMove(RawParams);
	}
	else if (Command == CMD_POPUP)
	{
		HandlePopup(RawParams);
	}
	else if (Command == CMD_HOST_MISSION)
	{
		HandleHostMission(RawParams);
	}
	else if (Command == CMD_REQUEST)
	{
		HandleRequest(RawParams);
	}
	else if (Command == CMD_REQUEST_RESULT)
	{
		HandleRequestResult(RawParams);
	}
	else if (Command == CMD_ORDERS)
	{
		HandleOrders(RawParams);
	}
	else if (Command == CMD_LOCK)
	{
		HandleLock(RawParams);
	}
	else if (Command == CMD_MISSION_ASK)
	{
		HandleMissionAsk(RawParams);
	}
	else if (Command == CMD_MISSION_ANSWER)
	{
		HandleMissionAnswer(RawParams);
	}
	else if (Command == CMD_MISSION_CANCEL)
	{
		HandleMissionCancel();
	}
	else if (Command == CMD_MISSION_STARTED)
	{
		HandleMissionStarted(RawParams);
	}
	else if (Command == CMD_MISSION_DONE)
	{
		HandleMissionDone();
	}
	else if (Command == CMD_SEND_CAMPAIGN)
	{
		HandleSendCampaign();
	}
	else if (Command == CMD_QUEUE_DONE)
	{
		HandleQueueDone();
	}
	else if (Command == CMD_WATCH)
	{
		HandleWatchRequest();
	}
	else if (Command == CMD_MISSION_OVER)
	{
		HandleMissionOver();
	}
	else if (Command == CMD_OWNERS)
	{
		HandleOwners(RawParams);
	}
	else if (Command == CMD_ORDER)
	{
		HandleOrder(RawParams);
	}
	else if (Command == CMD_ORDER_RESULT)
	{
		HandleOrderResult(RawParams);
	}
	else if (Command == CMD_END_TURN)
	{
		HandleEndTurnVote(RawParams);
	}
	else if (Command == CMD_TURN_STATE)
	{
		HandleTurnState(RawParams);
	}
	else if (Command == CMD_TOGETHER_ASK)
	{
		HandleTogetherAsk(RawParams);
	}
	else if (Command == CMD_TOGETHER_ANSWER)
	{
		HandleTogetherAnswer(RawParams);
	}
	else if (Command == CMD_TOGETHER_GO)
	{
		HandleTogetherGo();
	}
	else if (Command == CMD_SQUAD_SELECT)
	{
		HandleSquadSelect(RawParams);
	}
	else if (Command == CMD_SQUAD_READY)
	{
		HandleSquadReady(RawParams);
	}
	else if (Command == CMD_SQUAD_HOST_READY)
	{
		HandleSquadHostReady(RawParams);
	}
	else if (Command == CMD_SQUAD_OPEN_ASK)
	{
		HandleSquadOpenAsk(RawParams);
	}
	else if (Command == CMD_SQUAD_OPEN_ANSWER)
	{
		HandleSquadOpenAnswer(RawParams);
	}
	else if (Command == CMD_HACK)
	{
		HandleHackChoice(RawParams);
	}
	else if (Command == CMD_FILM)
	{
		HandleFilm(RawParams);
	}
	else if (Command == CMD_MAP_WAIT)
	{
		HandleMapWait(RawParams);
	}
	else if (Command == CMD_VOICE)
	{
		HandleVoice(RawParams);
	}
	else if (Command == CMD_MISSION_IMAGE)
	{
		HandleMissionImage(RawParams);
	}
	else if (Command == CMD_DROP_HOLD)
	{
		HandleDropHold();
	}
	else if (Command == CMD_DROP_READY)
	{
		HandleDropReady();
	}
	else if (Command == CMD_DROP_GO)
	{
		HandleDropGo();
	}
	else if (Command == CMD_BYE)
	{
		Say("Session: " $ OtherName() $ " left the session");
		bOtherSaidBye = true;
	}
}

// --- Staying connected -----------------------------------------------------------------------
//
// A connection that carries nothing for ConnectionTimeout seconds is closed by the game's net
// driver (20 s in its XComEngine.ini; 60 in this mod's). On 01.12.2026 the client lost the
// connection twice that way, some 20 s after the last word, while a game window was in the
// background. Both players now send a small message every HeartbeatSeconds, the log says when
// the other went silent and whether this window had the focus, and a client that loses the
// connection stays on the Avenger and joins again by itself (EnterLostConnection, AutoRejoin).

/// Both: the heartbeat runs while the session's net delegates are in use (AddNetDelegates), and
/// is set again after every map load (timers end with their map).
function EnsureHeartbeat()
{
	if (!class'XComCoop_Timers'.static.IsScheduled(nameof(Heartbeat), self))
	{
		class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.HeartbeatIntervalSeconds, true, nameof(Heartbeat), self);
	}
}

function Heartbeat()
{
	local array<byte> Params;
	local float Silence;
	local bool bLinked;

	if (!IsActive())
	{
		return;
	}
	LogFocusChange();
	WatchHostConnections();
	// Phase 5: also a client on the Avenger that is connected to the host during its mission.
	if (bQuietConnecting || !(IsConnectedState() || bHostMissionLink))
	{
		return;
	}
	bLinked = class'XComCoop_Util'.static.IsConnected();
	if (bLinked)
	{
		Params.Length = 0;
		SendCommand(CMD_PING, Params);
	}
	else if (bIsHost)
	{
		return;
	}
	// A client goes on from here without a connection too: its state says it has one, and the game
	// has not said that it closed (WatchHostLink).
	if (LastHeardAt <= 0 || class'XComCoop_Util'.static.Now() < LastHeardAt)
	{
		// Now() starts again at 0 on every map.
		LastHeardAt = class'XComCoop_Util'.static.Now();
		return;
	}
	Silence = class'XComCoop_Util'.static.Now() - LastHeardAt;
	if (!bSilenceLogged && Silence >= class'XComCoop_Config'.default.HeartbeatSilenceLogSeconds)
	{
		bSilenceLogged = true;
		Say("Session: no word from " $ OtherName() $ " for " $ class'XComCoop_Util'.static.FormatSeconds(Silence)
			$ " s (state " $ StateName() $ ", this window " $ (bWindowFocused ? "has the focus" : "is in the background") $ ")");
	}
	if (!bIsHost)
	{
		WatchHostLink(Silence);
	}
	else if (SessionState == eCoopState_SendingCampaign)
	{
		WatchCampaignSend();
	}
	else if (SessionState == eCoopState_InCampaign)
	{
		// Also when nothing new happens here that would send the next update (MirrorSend).
		WatchMirrorAck();
	}
}

/// Client (Heartbeat, while its state says it is connected to the host): is the host still there?
///
/// The host says a word every HeartbeatIntervalSeconds while it is connected. The game's net driver
/// closes a connection that hears nothing for ConnectionTimeout seconds, and the session takes it from
/// there (HandleConnectionClosed). Two things that does not cover:
/// - A connection the host closed without this game hearing of it. On 02.12.2026 the host closed the
///   connection at the end of its mission, and the client went on sending on it for 1 min 46 s, to
///   nobody, and then to the server the host had started again on the Avenger. That server takes any
///   packet from an address it does not know for a new connection and answers it, so the client's
///   dead connection never fell silent for the net driver, nobody ever spoke on it, and the client
///   never came back. So silence is counted here in the session's own messages. After the host's word
///   that its mission is over, the close is expected within seconds (MissionOverSilenceSeconds), and
///   the dead connection is down before the host listens again. Otherwise the limit is above the
///   net driver's (HostSilenceTimeoutSeconds), so it only decides where the driver cannot.
/// - A campaign or mission the host announced that never comes while the connection is fine. The
///   same evening the client waited 14 s for the host's mission, which normally took 2 s, until
///   the host closed the connection. Waiting on the transition map that is a loading screen with no
///   way out (CampaignTransferTimeoutSeconds).
function WatchHostLink(float Silence)
{
	local float Limit;

	Limit = class'XComCoop_Config'.default.HostSilenceTimeoutSeconds;
	// Only on the connection to the mission itself: in it, or linked to it from the Avenger or the
	// transition map. Joined again afterwards, the host is on the Avenger and the usual limit holds.
	if (bMissionOverHeard && ((bWatchingTactical && SessionState == eCoopState_InCampaign)
		|| (bHostMissionLink && SessionState == eCoopState_HostAway)))
	{
		Limit = class'XComCoop_Config'.default.MissionOverSilenceSeconds;
	}
	if (Limit > 0 && Silence >= Limit)
	{
		Say("Session: no word from " $ OtherName() $ " for " $ class'XComCoop_Util'.static.FormatSeconds(Silence)
			$ " s" $ (bMissionOverHeard ? ", and its mission is over" : "") $ "; taking the connection for closed (state " $ StateName() $ ")");
		TakeConnectionForLost();
		return;
	}
	if (SessionState == eCoopState_InCampaign && IncomingUpdate != 0)
	{
		// An update on its way (see "updates that get stuck").
		WatchStuckUpdate();
	}
	if (SessionState != eCoopState_LoadingCampaign || ReceivedFingerprint != "")
	{
		HistoryWaitSeconds = 0;
		return;
	}
	// Late parts of an update would stand in the way of the whole history.
	PurgeForeignParts();
	// Counted in heartbeats, which stand still while this game loads a map, and from the last part that
	// came. On 08.12.2026 two players from the Workshop could not start: the client gave up a minute after
	// the host announced the campaign, while the same build worked between the user and the usual test
	// partner, whose campaign arrives in about a second. The host's log showed that it was not slow: 1149 of
	// its 1244 parts had come after 9 s, and then nothing more came (AskForMissingParts).
	HistoryWaitTotalSeconds += class'XComCoop_Config'.default.HeartbeatIntervalSeconds;
	if (NoteIncomingHistory())
	{
		HistoryWaitSeconds = 0;
		RepairAskedWait = 0;
		return;
	}
	// The CO-OP screen counts the seconds (CampaignProgressText), so the player sees that it still waits.
	NotifyChanged();
	HistoryWaitSeconds += class'XComCoop_Config'.default.HeartbeatIntervalSeconds;
	if (class'XComCoop_Config'.default.CampaignTransferTimeoutSeconds > 0
		&& HistoryWaitSeconds >= class'XComCoop_Config'.default.CampaignTransferTimeoutSeconds)
	{
		Say("Session: " $ OtherName() $ " announced " $ (bTacticalWatch ? "its mission" : "the campaign") $ " "
			$ class'XComCoop_Util'.static.FormatSeconds(HistoryWaitTotalSeconds) $ " s ago and it has not come; "
			$ (HistoryInBytes > 0 ? HistoryInBytes $ " bytes in " $ HistoryInParts $ " parts of it came, then nothing for "
				$ class'XComCoop_Util'.static.FormatSeconds(HistoryWaitSeconds) $ " s" : "none of it came")
			$ (RepairAsks > 0 ? "; asked for the rest " $ RepairAsks $ " times" : "")
			$ "; taking the connection for closed");
		TakeConnectionForLost();
		return;
	}
	if (class'XComCoop_Config'.default.CampaignRepairAfterSeconds > 0
		&& HistoryWaitSeconds - RepairAskedWait >= class'XComCoop_Config'.default.CampaignRepairAfterSeconds)
	{
		RepairAskedWait = HistoryWaitSeconds;
		AskForMissingParts();
	}
}

/// Client: the connection to the host counts as closed although the game has not said so
/// (WatchHostLink). The session's state changes first, exactly as when the game reports a closed
/// connection; then the connection itself is taken down, and the game's report of that is kept out.
function TakeConnectionForLost()
{
	if (bIsHost)
	{
		return;
	}
	bSilenceLogged = false;
	LastHeardAt = 0;
	HistoryWaitSeconds = 0;
	HandleConnectionClosed(0);
	if (class'XComCoop_Util'.static.IsConnected())
	{
		bTakingDownDead = true;
		bClosedConnectionCleared = true;
		`XCOMNETMANAGER.Disconnect();
		bTakingDownDead = false;
	}
}

/// Both: something came from the other player.
function NoteHeard()
{
	local float Silence;

	if (bSilenceLogged)
	{
		Silence = class'XComCoop_Util'.static.Now() - LastHeardAt;
		Say("Session: heard from " $ OtherName() $ " again after " $ class'XComCoop_Util'.static.FormatSeconds(Silence) $ " s");
		bSilenceLogged = false;
	}
	LastHeardAt = class'XComCoop_Util'.static.Now();
	if (bMirrorHeldForSilence)
	{
		bMirrorHeldForSilence = false;
		Say("Session: " $ OtherName() $ " answers again; the updates that waited go out");
		// Not from inside the call that brought the word (MirrorSendNow says why).
		class'XComCoop_Timers'.static.Schedule(0.01, false, nameof(SendWhatWaited), self);
	}
	if (bOwnTransitionSeen)
	{
		// Waiting on the transition map: the host is there, so the wait is not one that never ends
		// (WatchOwnTransition counts the seconds since its last word).
		OwnTransitionSeconds = 0;
	}
}

/// Both: for the log, when the game window loses or gets the focus during a session.
function LogFocusChange()
{
	local PlayerController PC;
	local XComInputBase PlayerInputBase;
	local bool bFocused;

	PC = class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController();
	if (PC == none)
	{
		return;
	}
	PlayerInputBase = XComInputBase(PC.PlayerInput);
	if (PlayerInputBase == none)
	{
		return;
	}
	bFocused = PlayerInputBase.IsAppWindowFocused();
	if (bFocusKnown && bFocused == bWindowFocused)
	{
		return;
	}
	if (bFocusKnown || !bFocused)
	{
		Say("Session: the game window " $ (bFocused ? "has the focus again" : "lost the focus"));
	}
	bFocusKnown = true;
	bWindowFocused = bFocused;
}

/// Both: the states in which the two games are connected.
function bool IsConnectedState()
{
	switch (SessionState)
	{
	case eCoopState_Checking:
	case eCoopState_Ready:
	case eCoopState_SendingCampaign:
	case eCoopState_LoadingCampaign:
	case eCoopState_InCampaign:
		return true;
	}
	return false;
}

/// Client: the closed connection to the host is taken down, so REJOIN shows and the next try
/// starts clean. From a timer, never from the closed-connection callback itself (CLAUDE.md).
function ClearClosedConnection()
{
	// Phase 5: the connection to a host on its mission is open, not closed (LinkToHostMission).
	if (bIsHost || SessionState != eCoopState_HostAway || bClosedConnectionCleared || bQuietConnecting || bHostMissionLink)
	{
		return;
	}
	// First, so the closed callback that Disconnect sets off leaves it at that.
	bClosedConnectionCleared = true;
	if (class'XComCoop_Util'.static.IsConnected())
	{
		Say("Session: taking down the closed connection to " $ OtherName());
		`XCOMNETMANAGER.Disconnect();
	}
	NotifyChanged();
}

/// Client: the connection to the host was lost while watching (or a REJOIN got no answer, with
/// bTakeDown). Stays on the Avenger as while the host is on a mission: what the player does is
/// kept and goes to the host first when the client is back (KeepQueuedChanges), and the client
/// tries to join again by itself (AutoRejoin). The host sends the whole campaign again then.
function EnterLostConnection(bool bTakeDown)
{
	// A REJOIN without an answer while the host is still on its mission waits for that mission,
	// with its soldiers and what the player did meanwhile (QueuedRequests) kept.
	bConnectionLost = !bHostInMission;
	Say("Session: " $ (bConnectionLost ? "lost the connection to " : "no answer yet from ") $ OtherName()
		$ "; staying on the Avenger and joining again by itself");
	if (bConnectionLost)
	{
		MissionSquad.Length = 0;
	}
	PendingUntil = 0;
	bMirrorReady = true;
	SetState(eCoopState_HostAway);
	GuardNetworkErrors();
	if (bTakeDown)
	{
		// From a timer (ConnectAttempt); the closed callback this sets off sees the new state.
		bClosedConnectionCleared = true;
		`XCOMNETMANAGER.Disconnect();
	}
	else
	{
		bClosedConnectionCleared = false;
		class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.ServerRestartDelaySeconds, false, nameof(ClearClosedConnection), self);
	}
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.MirrorGuardSeconds, true, nameof(MirrorGuard), self);
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.ClientTimeFreezeSeconds, true, nameof(FreezeClientTime), self);
	if (bConnectionLost)
	{
		ShowBanner(strLostTitle, Repl(strLostWaiting, "%PLAYER", OtherName()), eUIState_Warning);
		Notices.AddItem(Repl(strLostWaiting, "%PLAYER", OtherName()));
	}
	else
	{
		ShowBanner(strMissionTitle, Repl(strHostOnMission, "%PLAYER", OtherName()), eUIState_Normal);
	}
	StartAutoRejoin();
	NotifyChanged();
}

/// Client while the host is away (its mission, or a lost connection): tries every
/// RejoinRetrySeconds to join again, without leaving the Avenger. The state stays HostAway until
/// the host answers (HandlePlayerJoined); a try without an answer is taken down quietly.
function StartAutoRejoin()
{
	if (bIsHost || !class'XComCoop_Config'.default.bClientRejoinsByItself)
	{
		return;
	}
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.RejoinRetrySeconds, true, nameof(AutoRejoin), self);
}

function AutoRejoin()
{
	if (bIsHost || SessionState != eCoopState_HostAway || !class'XComCoop_Config'.default.bClientRejoinsByItself)
	{
		class'XComCoop_Timers'.static.Cancel(nameof(AutoRejoin), self);
		return;
	}
	// Phase 5: also from the host's mission that this client watched, once it is over, and from its
	// map while the mission has not come yet.
	if (bQuietConnecting || (!IsStrategyRunning() && !bWatchingTactical && !bWatchMapPending))
	{
		return;
	}
	if (bHostMissionLink && class'XComCoop_Util'.static.IsConnected())
	{
		// Connected to the host during its mission (LinkToHostMission); nothing to do.
		return;
	}
	if (!bClosedConnectionCleared && class'XComCoop_Util'.static.IsConnected())
	{
		// The host's closed connection is still there; that goes first.
		ClearClosedConnection();
		return;
	}
	QuietConnect();
}

/// Client: one try to reach the host, as Connect does, but the state and the guard stay as they
/// are while the host is away, and the game's network errors are still ignored (HostAway).
function QuietConnect()
{
	local XComGameStateNetworkManager NetMgr;
	local URL ClientURL;
	local string Error, Mode;

	NetMgr = `XCOMNETMANAGER;
	AddNetDelegates();
	Mode = BuildClientURL(ClientURL);
	// Before CreateClient, so a closed callback during it is taken for this try.
	bQuietConnecting = true;
	NetMgr.CreateClient(ClientURL, Error);
	if (Error != "")
	{
		Say("Session: could not try to join " $ OtherName() $ " again (" $ Mode $ "): " $ Error);
		EndQuietConnect(true);
		return;
	}
	`log("Session: trying to join " $ OtherName() $ " again by itself (" $ Mode $ ")",, 'XComCoop');
	QuietAttemptsLeft = class'XComCoop_Config'.default.RejoinConnectAttempts;
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.ConnectRetrySeconds, true, nameof(QuietConnectAttempt), self);
}

function QuietConnectAttempt()
{
	if (!bQuietConnecting || SessionState != eCoopState_HostAway)
	{
		class'XComCoop_Timers'.static.Cancel(nameof(QuietConnectAttempt), self);
		return;
	}
	if (QuietAttemptsLeft <= 0)
	{
		`log("Session: no answer from " $ OtherName() $ " yet; trying again later",, 'XComCoop');
		EndQuietConnect(true);
		return;
	}
	QuietAttemptsLeft--;
	`XCOMNETMANAGER.ForceConnectionAttempt();
}

/// Client: ends a try of its own. With bTakeDown its connection is taken down while the flag
/// still says it is this try, so the closed callback stays quiet.
function EndQuietConnect(bool bTakeDown)
{
	if (!bQuietConnecting)
	{
		return;
	}
	class'XComCoop_Timers'.static.Cancel(nameof(QuietConnectAttempt), self);
	if (bTakeDown && (`XCOMNETMANAGER.HasServerConnection() || `XCOMNETMANAGER.HasClientConnection()))
	{
		`XCOMNETMANAGER.Disconnect();
	}
	bQuietConnecting = false;
}

// --- Compatibility check ---------------------------------------------------------------------

function HandleCompatCommand(array<byte> RawParams)
{
	// The client's info can arrive before the host has seen the accepted connection.
	if (bIsHost && (SessionState == eCoopState_WaitingForPlayer || SessionState == eCoopState_ClientAway))
	{
		StateBeforeChecking = SessionState;
		SetState(eCoopState_Checking);
	}
	else if (bIsHost && (SessionState == eCoopState_Ready || SessionState == eCoopState_SendingCampaign || SessionState == eCoopState_InCampaign))
	{
		HostClientReconnected();
	}
	if (SessionState != eCoopState_Checking)
	{
		return;
	}
	if (!bCompatSent)
	{
		SendCompat();
	}
	CheckCompat(RawParams);
}

function SendCompat()
{
	local XComCoop_CompatInfo Info;
	local array<byte> Data;

	Info = class'XComCoop_CompatInfo'.static.BuildLocal();
	// The host, answering from a mission it started for both players: the client's game goes there on
	// this word too (CheckCompat). The word at the mission's start (CMD_HOST_MISSION) goes out once, in
	// the frame the connection closes (OnMissionStart); a client that never got it, or had lost the
	// connection before it, would link to the mission and wait on the Avenger for good.
	Info.bMissionForBoth = bIsHost && bTacticalHosting && bTogetherMission && !bMissionEnded;
	Info.WriteBytes(Data);
	SendCommand(CMD_COMPAT, Data);
	bCompatSent = true;
	Say("Session: sent compatibility info (" $ Data.Length $ " bytes)" $ (Info.bMissionForBoth ? ", from a mission for both players" : ""));
}

function CheckCompat(array<byte> Data)
{
	local XComCoop_CompatInfo RemoteInfo;
	local array<string> NewProblems, NewWarnings;
	local array<byte> Params;
	local string Reason;
	local int i;

	RemoteInfo = class'XComCoop_CompatInfo'.static.ReadBytes(Data);
	if (RemoteInfo != none && RemoteInfo.PlayerName != "")
	{
		OtherPlayerName = RemoteInfo.PlayerName;
	}

	Warnings.Length = 0;
	if (class'XComCoop_CompatInfo'.static.Compare(class'XComCoop_CompatInfo'.static.BuildLocal(), RemoteInfo, NewProblems, NewWarnings))
	{
		Warnings = NewWarnings;
		Say("Session: compatible with " $ OtherPlayerName $ " (" $ Warnings.Length $ " warnings)");
		SetState(eCoopState_Ready);
		if (bIsHost && bClientMission)
		{
			// Phase 4: the client is back from its mission and sends CMD_MISSION_DONE.
			Say("Session: " $ OtherName() $ " is back from the mission");
		}
		else if (bIsHost && bResendOnRejoin && CanStartCampaign(Reason))
		{
			// The client is back (after a mission or a lost connection): no START CO-OP needed. First
			// what it did while the host was away (phase 4), then the campaign (HandleQueueDone).
			Say("Session: " $ OtherName() $ " is back; the campaign goes out again by itself once its own changes are in");
			bWaitingForQueuedRequests = true;
			class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.QueuedRequestsWaitSeconds, false, nameof(QueuedRequestsTimeout), self);
		}
		else if (!bIsHost)
		{
			if (RemoteInfo != none && RemoteInfo.bOnMission)
			{
				// Phase 5: the host answered from its mission; the campaign is not there to send.
				if (RemoteInfo.bMissionForBoth && !bJoinHostMission && !bWatchingTactical && !bWatchMapPending)
				{
					// The mission is for both players and this game is not in it: the word at its start
					// never came here (HandleHostMission), or the connection was lost before it.
					Say("Session: " $ OtherName() $ " says its mission is for both players; this game goes there too");
					bTogetherMission = true;
					bJoinHostMission = true;
				}
				LinkToHostMission();
			}
			else if (bReturningFromMission)
			{
				// Phase 4: the host takes over the campaign with this mission's results.
				Params.Length = 0;
				SendCommand(CMD_MISSION_DONE, Params);
				Say("Session: told " $ OtherName() $ " the mission is done");
			}
			else
			{
				FlushQueuedRequests();
			}
		}
		return;
	}

	Say("Session: NOT compatible with " $ OtherPlayerName);
	for (i = 0; i < NewProblems.Length; i++)
	{
		Say("  problem: " $ NewProblems[i]);
	}
	Problems = NewProblems;
	Warnings = NewWarnings;
	if (bIsHost)
	{
		// The client leaves; the host keeps the lobby, shows why and can try again.
		SetState(eCoopState_Failed);
	}
	else
	{
		Leave(true);
	}
}

// --- Phase 2: hand the campaign to the client ------------------------------------------------

/// Host: can the campaign be sent now? Reason is empty when the button simply does not apply.
function bool CanStartCampaign(out string Reason)
{
	local XComGameState_CampaignSettings Settings;

	Reason = "";
	if (!bIsHost || SessionState != eCoopState_Ready)
	{
		return false;
	}
	if (!class'XComCoop_Util'.static.IsInStrategy())
	{
		Reason = strNotOnAvenger;
		return false;
	}
	Settings = XComGameState_CampaignSettings(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_CampaignSettings', true));
	if (Settings == none)
	{
		Reason = strNotOnAvenger;
		return false;
	}
	if (Settings.bIronmanEnabled && !class'XComCoop_Config'.default.bAllowIronman)
	{
		Reason = strIronmanNotSupported;
		return false;
	}
	return true;
}

/// Host: sends the whole campaign. The client confirms with CMD_CAMPAIGN_ACK.
function StartCampaign()
{
	local string Reason;

	if (!CanStartCampaign(Reason))
	{
		if (Reason != "")
		{
			Notices.AddItem(Reason);
			NotifyChanged();
		}
		return;
	}
	MirrorResyncs = 0;
	SendCampaign();
}

/// Host: announces the fingerprint and sends the whole history. Also used to get the
/// client back in sync after a mismatch. Phase 5: in a mission, the history is the mission so
/// far, and the client opens it to watch (bMission).
function SendCampaign()
{
	local XComGameStateNetworkManager NetMgr;
	local array<byte> Params;
	local bool bMission;
	local int PartsBefore, BytesBefore, PartsAfter, BytesAfter;

	// Nothing else goes out until the client has what follows.
	bClientLoading = true;
	if (HistoryBeingBuilt())
	{
		// The whole mission is read the same way as an update (HistoryBeingBuilt): on a frame soon.
		bCampaignSendWaiting = true;
		return;
	}
	bCampaignSendWaiting = false;
	NetMgr = `XCOMNETMANAGER;
	bMission = class'XComCoop_Util'.static.IsInTactical();
	bAwaitingMirrorAck = false;
	bMirrorDirty = false;
	SentFingerprint = class'XComCoop_Util'.static.HistoryFingerprint(`XCOMHISTORY);
	CampaignSentIndex = `XCOMHISTORY.GetCurrentHistoryIndex();
	ClientHasIndex = CampaignSentIndex;
	bLastSendWasFrames = false;
	bFramesSinceFullHistory = false;
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(SentFingerprint, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(bMission, Params);
	SendCommand(CMD_CAMPAIGN, Params);
	CampaignSendTime = class'XComCoop_Util'.static.Now();
	// Weighed for the screen and the log: on 08.12.2026 a campaign took more than a minute to arrive for two
	// players from the Workshop, and nothing said how big it was or how far it had come.
	OutDataSize(NetMgr, PartsBefore, BytesBefore);
	NetMgr.SendHistory(`XCOMHISTORY, `XEVENTMGR);
	OutDataSize(NetMgr, PartsAfter, BytesAfter);
	CampaignSendBytes = Max(0, BytesAfter - BytesBefore);
	CampaignSendParts = Max(0, PartsAfter - PartsBefore);
	KeepCampaignParts(NetMgr, CampaignSendParts);
	ClientHasBytes = -1;
	ClientHasParts = 0;
	ClientOfParts = 0;
	CampaignProgressLoggedAt = CampaignSendTime;
	Say("Session: " $ (bMission ? "the mission so far" : "campaign") $ " sent to " $ OtherName() $ ", index " $ CampaignSentIndex
		$ ", fingerprint " $ SentFingerprint $ ", " $ CampaignSendBytes $ " bytes in " $ CampaignSendParts $ " parts");
	SetState(eCoopState_SendingCampaign);
}

/// Client: the host announces the campaign that follows (the first time, or again to get
/// back in sync).
function HandleCampaignCommand(array<byte> RawParams)
{
	if (bIsHost && bAdoptingClientCampaign && SessionState == eCoopState_LoadingCampaign)
	{
		// Phase 4: the client's campaign with its mission's results follows.
		ExpectedFingerprint = class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams);
		Say("Session: " $ OtherName() $ " is sending the campaign with the mission's results: " $ ExpectedFingerprint);
		return;
	}
	// Phase 5: also the host's mission, asked for from the Avenger (RequestWatch).
	if (bIsHost || (SessionState != eCoopState_Ready && SessionState != eCoopState_InCampaign
		&& !(SessionState == eCoopState_HostAway && bWatchRequested)))
	{
		return;
	}
	StopMirroring();
	// The whole history replaces whatever came before it, also what never came whole (see "updates that get stuck").
	ClearIncomingLeftovers();
	IncomingUpdate = 0;
	UpdateRepairAsks = 0;
	ExpectedFingerprint = class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams);
	bTacticalWatch = RawParams.Length > 0 && class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	if (!bTacticalWatch)
	{
		bHostInMission = false;
	}
	// What follows is not here yet: the fingerprint of the history before must not be taken for it
	// (HandleConnectionClosed while loading, OnMapChanged).
	ReceivedFingerprint = "";
	bEnterCampaignPending = false;
	// The wait for it starts now (WatchHostLink).
	HistoryWaitSeconds = 0;
	HistoryWaitTotalSeconds = 0;
	HistoryInBytes = 0;
	HistoryInParts = 0;
	HistoryInOfParts = 0;
	RepairAsks = 0;
	RepairAskedWait = 0;
	CampaignProgressLoggedAt = class'XComCoop_Util'.static.Now();
	if (bWatchingTactical)
	{
		// The host is back on the Avenger; its campaign replaces the mission watched here. Nothing
		// may play that history any more. (No word to the player that the mission is over now: the
		// next thing on screen is the way home, OnWatchOver.)
		bWatchOverShown = true;
		StopWatchReplay(true);
		if (!bTacticalWatch && class'XComCoop_Config'.default.bLeaveMissionBeforeCampaign)
		{
			// Phase 5, step 5: and nothing of the mission runs when the campaign arrives.
			LeaveMissionForCampaign();
		}
	}
	Say("Session: the host is sending " $ (bTacticalWatch ? "its mission so far: " : "the campaign: ") $ ExpectedFingerprint);
	SetState(eCoopState_LoadingCampaign);
}

/// Client: the campaign arrived. The network manager has already put it in XCOMHISTORY.
function HandleReceiveHistory(XComGameStateHistory InHistory, X2EventManager EventManager)
{
	local array<byte> Params;

	NoteHeard();
	if (bIsHost && bAdoptingClientCampaign && SessionState == eCoopState_LoadingCampaign)
	{
		// Phase 4: the client's campaign is in XCOMHISTORY now, in place of the host's (the host's own
		// actions since the client split off were read before: BuildHostReplay).
		class'XComCoop_Timers'.static.Cancel(nameof(AdoptTimeout), self);
		ReceivedFingerprint = class'XComCoop_Util'.static.HistoryFingerprint(`XCOMHISTORY);
		ReceivedHistoryIndex = `XCOMHISTORY.GetCurrentHistoryIndex();
		Say("Session: the campaign with " $ OtherName() $ "'s mission arrived, index " $ ReceivedHistoryIndex $ ", fingerprint " $ ReceivedFingerprint);
		if (ExpectedFingerprint != "" && ExpectedFingerprint != ReceivedFingerprint)
		{
			Say("Session: fingerprints DIFFER " $ class'XComCoop_Util'.static.DescribeDifference(ExpectedFingerprint, ReceivedFingerprint));
		}
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(ReceivedFingerprint, Params);
		SendCommand(CMD_CAMPAIGN_ACK, Params);
		NotifyChanged();
		// Give the confirmation a moment to go out; then close the connection and load.
		class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.CampaignLoadDelaySeconds, false, nameof(AdoptClientCampaign), self);
		return;
	}
	if (bIsHost || (SessionState != eCoopState_LoadingCampaign && SessionState != eCoopState_Ready && SessionState != eCoopState_InCampaign))
	{
		Say("Session: ignored a history in state " $ StateName());
		return;
	}
	StopMirroring();
	if (InHistory != none && InHistory != `XCOMHISTORY)
	{
		Say("Session: WARNING the received history is not XCOMHISTORY");
	}

	ReceivedFingerprint = class'XComCoop_Util'.static.HistoryFingerprint(`XCOMHISTORY);
	ReceivedHistoryIndex = `XCOMHISTORY.GetCurrentHistoryIndex();
	Say("Session: campaign received, index " $ ReceivedHistoryIndex $ ", fingerprint " $ ReceivedFingerprint);
	if (ExpectedFingerprint != "" && ExpectedFingerprint != ReceivedFingerprint)
	{
		Say("Session: fingerprints DIFFER " $ class'XComCoop_Util'.static.DescribeDifference(ExpectedFingerprint, ReceivedFingerprint));
	}

	class'XComGameStateNetworkManager'.static.AddCommandParam_String(ReceivedFingerprint, Params);
	SendCommand(CMD_CAMPAIGN_ACK, Params);

	if (SessionState != eCoopState_LoadingCampaign)
	{
		SetState(eCoopState_LoadingCampaign);
	}
	else
	{
		NotifyChanged();
	}

	// Give the confirmation a moment to go out before the map load. Should the map change under this
	// timer (LeaveMissionForCampaign, when the history was quicker than the map), OnMapChanged sets it again.
	bEnterCampaignPending = true;
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.CampaignLoadDelaySeconds, false, nameof(EnterCampaign), self);
}

/// Client: loads the Avenger from the received campaign, as if loading a save.
function EnterCampaign()
{
	local PlayerController PC;

	bEnterCampaignPending = false;
	if ((bIsHost && !bAdoptingClientCampaign) || SessionState != eCoopState_LoadingCampaign)
	{
		return;
	}
	if (!bIsHost && bTacticalWatch)
	{
		bWatchMapPending = false;
		OpenTacticalWatch();
		return;
	}
	if (`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_HeadquartersXCom', true) == none)
	{
		Problems.AddItem(strCampaignInvalid);
		Leave(true);
		return;
	}
	PC = class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController();
	if (PC == none)
	{
		Say("Session: no player controller, cannot load the campaign");
		return;
	}
	// Without this the load crashes if a save was loaded earlier in this game session.
	if (!class'XComCoop_Util'.static.PrepareStandardLoad())
	{
		Say("Session: cannot load the campaign: this PC has no saves, and the game needs one to load from");
		Problems.AddItem(strNeedSave);
		Leave(true);
		return;
	}
	Say("Session: loading the host's campaign: " $ STRATEGY_LOAD_COMMAND);
	PC.ConsoleCommand(STRATEGY_LOAD_COMMAND);
}

/// Called from X2DownloadableContentInfo_XComCoop.OnLoadedSavedGameToStrategy.
function OnLoadedToStrategy()
{
	if (bIsHost)
	{
		if (bAdoptingClientCampaign && SessionState == eCoopState_LoadingCampaign)
		{
			// Phase 4: the client's campaign is the host's now. Do the host's own actions again on it,
			// once the strategy game runs (ReplayWhenReady).
			Say("Session: on the Avenger with " $ OtherName() $ "'s mission results");
			class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.MirrorGuardSeconds, true, nameof(ReplayWhenReady), self);
		}
		else if (SessionState == eCoopState_InCampaign || SessionState == eCoopState_SendingCampaign)
		{
			// The host loaded another save: the client needs this campaign instead.
			Say("Session: the host loaded a save, the whole campaign goes to " $ OtherName() $ " again");
			ResendWhenStrategyRuns();
		}
		else if (SessionState == eCoopState_HostAway)
		{
			// The host left the mission by loading a save: listen again, as after the mission.
			ResumeAfterMission();
		}
		return;
	}
	if (SessionState == eCoopState_ClientAway)
	{
		// Phase 4: the client left its mission by loading a save. That campaign is what it brings back.
		ReturnFromMission();
		return;
	}
	if (SessionState != eCoopState_LoadingCampaign)
	{
		return;
	}
	Notices.AddItem(Repl(strArrivedClient, "%PLAYER", OtherName()));
	// Phase 5: back from a mission in the host's game, its report is due (before the mission's flags go).
	NoteAfterActionDue();
	bSkyrangerRide = false;
	bSkyrangerReturn = false;
	bSkyrangerScenePending = false;
	bClientSummaryShown = false;
	NoteLossDue();
	bDropInShown = false;
	SyncedIndex = ReceivedHistoryIndex;
	ExaminedUntil = ReceivedHistoryIndex;
	PendingUntil = 0;
	bMirrorReady = false;
	// Phase 4: whatever mission there was is in this campaign now.
	bHostInMission = false;
	bLocalMission = false;
	bMissionAsked = false;
	bReturningFromMission = false;
	// Phase 5: back on the Avenger after watching the host's mission, if this client did.
	bWatchingTactical = false;
	bMissionOverHeard = false;
	bTacticalWatch = false;
	bWatchRequested = false;
	bWatchMapPending = false;
	bHostMissionLink = false;
	bJoinHostMission = false;
	bTogetherMission = false;
	bClientStartedMission = false;
	bTogetherAsked = false;
	OwnedUnitIDs.Length = 0;
	LentToMeIDs.Length = 0;
	LentFromMeIDs.Length = 0;
	HostVoices.Length = 0;
	OwnVoiceKeys.Length = 0;
	OwnVoicePaths.Length = 0;
	OwnVoiceTimes.Length = 0;
	ClearTurnVotes();
	MissionSquad.Length = 0;
	QueuedRequests.Length = 0;
	bLoggedGeoscapeFreeze = false;
	// The Avenger streamed its rooms from the campaign just loaded.
	RoomMapsSwappedTo.Length = 0;
	SetState(eCoopState_InCampaign);
	if (!class'XComCoop_Util'.static.IsConnected())
	{
		// Only a copy of the host's campaign without the connection: back to the main menu.
		Say("Session: on the Avenger, but the connection to the host is closed");
		Problems.AddItem(strConnectionLostLoading);
		SetState(eCoopState_Failed);
		ShowLostDialog();
		return;
	}
	// The load itself adds a few game states. The guard drops them once the Avenger is up
	// and then tells the host, which starts sending changes.
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.MirrorGuardSeconds, true, nameof(MirrorGuard), self);
	// Only the host runs time; keep the client's Geoscape stopped.
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.ClientTimeFreezeSeconds, true, nameof(FreezeClientTime), self);
}

/// Host: the client confirms what arrived.
function HandleCampaignAck(array<byte> RawParams)
{
	local string Fp, Seconds;

	if (!bIsHost && bReturningFromMission && SessionState == eCoopState_SendingCampaign)
	{
		// Phase 4: the host has the campaign with this mission's results and loads it now.
		class'XComCoop_Timers'.static.Cancel(nameof(HandOverTimeout), self);
		Fp = class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams);
		Say("Session: " $ OtherName() $ " has the campaign with the mission's results"
			$ (Fp == SentFingerprint ? "; fingerprints MATCH" : "; fingerprints DIFFER " $ class'XComCoop_Util'.static.DescribeDifference(SentFingerprint, Fp)));
		AfterCampaignHandedOver();
		return;
	}
	if (!bIsHost || SessionState != eCoopState_SendingCampaign)
	{
		return;
	}
	Fp = class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams);
	Seconds = class'XComCoop_Util'.static.FormatSeconds(class'XComCoop_Util'.static.Now() - CampaignSendTime);
	Say("Session: " $ OtherName() $ " confirmed the campaign after " $ Seconds $ " s (round trip, " $ CampaignSendBytes $ " bytes)");
	if (Fp == SentFingerprint)
	{
		Say("Session: fingerprints MATCH");
		Notices.AddItem(Repl(Repl(strCampaignReceived, "%PLAYER", OtherName()), "%SECONDS", Seconds));
	}
	else
	{
		Say("Session: fingerprints DIFFER " $ class'XComCoop_Util'.static.DescribeDifference(SentFingerprint, Fp));
		Warnings.AddItem(Repl(strCampaignMismatch, "%PLAYER", OtherName()));
	}
	SetState(eCoopState_InCampaign);
}

/// Host: how much of the whole campaign or mission the client has so far. It says so while the parts come
/// (NoteIncomingHistory), for the CO-OP screen here.
function HandleCampaignProgress(array<byte> RawParams)
{
	if (!bIsHost || SessionState != eCoopState_SendingCampaign)
	{
		return;
	}
	ClientHasBytes = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	ClientHasParts = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	ClientOfParts = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	if (CampaignRepairRounds > 0 && CampaignRepairUpTo < CampaignParts.Length && ClientHasParts >= CampaignRepairUpTo)
	{
		// What went out again has come and more is missing: the next round goes now, not when the client
		// finds that nothing more comes. (The parts come in order, so how many it has says which.)
		SendMissingParts(CampaignRepairUpTo);
	}
	QueueMoreParts(ClientHasParts);
	NotifyChanged();
}

/// Host: keeps a copy of the parts SendHistory just put at the end of the game's send queue (Count of them), to
/// send again what does not arrive (SendMissingParts). Let go when the transfer is over (SetState).
function KeepCampaignParts(XComGameStateNetworkManager NetMgr, int Count, optional bool bUpdate)
{
	local int i;

	CampaignParts.Length = 0;
	CampaignRepairRounds = 0;
	CampaignRepairUpTo = 0;
	// The campaign or mission sent whole; an update sets its number after this (MirrorSend).
	KeptUpdate = 0;
	for (i = Max(0, NetMgr.OutGameData.Length - Count); i < NetMgr.OutGameData.Length; i++)
	{
		CampaignParts.AddItem(NetMgr.OutGameData[i]);
	}
	// Every update keeps its copy too; only the whole campaign's is worth a line in the log.
	if (CampaignParts.Length > 0 && !bUpdate)
	{
		Say("Session: kept a copy of its parts to send again what gets lost: the first " $ DescribePart(CampaignParts[0])
			$ ", the last " $ DescribePart(CampaignParts[CampaignParts.Length - 1]));
	}
	HoldBackParts(NetMgr);
}

/// Host (KeepCampaignParts, right after the game queued a transfer): the parts past the first MaxPartsInFlight
/// come out of the game's send queue again, and go when the client has the ones before them (QueueMoreParts).
/// On 08.12, 09.12 and 11.12.2026 the client got the first 1149 parts of a big transfer and none after them (the
/// client's own log: "Found Out of Order Data @ 1149"), and on 10.12.2026 the only two updates of more than 1149
/// parts never came, while all 365 smaller ones did (the largest had 1123). Why the game loses them is not known;
/// a smaller batch it has never lost. The old answer to such an update (the next one on top of it) left the
/// client's history without its base, and the client hung or crashed a few turns into each mission.
function HoldBackParts(XComGameStateNetworkManager NetMgr)
{
	local int Limit, First, Held, i;

	PartsQueuedUpTo = CampaignParts.Length;
	Limit = class'XComCoop_Config'.default.MaxPartsInFlight;
	if (Limit <= 0 || CampaignParts.Length <= Limit)
	{
		return;
	}
	// The copy is the end of the queue (KeepCampaignParts), so its part number Limit is here. Only parts the
	// game has not started on come out.
	First = NetMgr.OutGameData.Length - CampaignParts.Length + Limit;
	for (i = NetMgr.OutGameData.Length - 1; i >= First && NetMgr.OutGameData[i].PendingState == ePDS_NotHandled; i--)
	{
		Held++;
	}
	if (Held <= 0)
	{
		return;
	}
	NetMgr.OutGameData.Remove(NetMgr.OutGameData.Length - Held, Held);
	PartsQueuedUpTo = CampaignParts.Length - Held;
	`log("Session: " $ PartsQueuedUpTo $ " of the " $ CampaignParts.Length $ " parts go now; the other " $ Held
		$ " when " $ OtherName() $ " has the first ones",, 'XComCoop');
}

/// Host: the client has ClientHas parts of the transfer on its way (CMD_CAMPAIGN_PROGRESS, CMD_UPDATE_PROGRESS,
/// or its asking for the rest). Held-back parts (HoldBackParts) go in the game's send queue, up to
/// MaxPartsInFlight ahead of what it has. They follow the ones before them, as the game queued them.
function QueueMoreParts(int ClientHas)
{
	local XComGameStateNetworkManager NetMgr;
	local XComGameStateNetworkManager.PendingGameData Part;
	local int Limit, From, EndPart, i;

	Limit = class'XComCoop_Config'.default.MaxPartsInFlight;
	if (Limit <= 0 || PartsQueuedUpTo >= CampaignParts.Length)
	{
		return;
	}
	EndPart = Min(CampaignParts.Length, Max(0, ClientHas) + Limit);
	if (EndPart <= PartsQueuedUpTo)
	{
		return;
	}
	NetMgr = `XCOMNETMANAGER;
	From = PartsQueuedUpTo;
	for (i = From; i < EndPart; i++)
	{
		Part = CampaignParts[i];
		Part.PendingState = ePDS_NotHandled;
		NetMgr.OutGameData.AddItem(Part);
	}
	PartsQueuedUpTo = EndPart;
	`log("Session: " $ OtherName() $ " has " $ ClientHas $ " of the " $ CampaignParts.Length $ " parts; parts " $ From
		$ " to " $ (EndPart - 1) $ " go in the game's send queue",, 'XComCoop');
}

/// Host: nothing more of the whole campaign or mission reaches the client, and it says what it has
/// (AskForMissingParts). The game takes a part as delivered when the client's game has answered for it, and its
/// receiving side throws away a part that does not follow the one before (the game's own log text: "Found Out of
/// Order Data ... removing this data!"). On 08.12.2026 the game's send queue here was empty 11 s after the campaign
/// went out, while the client had 1149 of its 1244 parts and nothing more came: the game had nothing left to send.
/// Which part went missing first, and why, is not in the log. So the rest goes out again from the copy kept when it
/// was sent.
function HandleCampaignMissing(array<byte> RawParams)
{
	local string Fp;
	local int Bytes, Have, DataType, HistoryIdx, OrderIdx, LastOffset, OfParts, StartPart;

	if (!bIsHost || SessionState != eCoopState_SendingCampaign)
	{
		return;
	}
	Fp = class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams);
	Bytes = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	Have = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	DataType = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	HistoryIdx = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	OrderIdx = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	LastOffset = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	OfParts = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	if (Fp != SentFingerprint)
	{
		Say("Session: " $ OtherName() $ " asked for the rest of another campaign or mission (" $ Fp $ "); left");
		return;
	}
	// The same as a progress report, for the CO-OP screen.
	ClientHasBytes = Bytes;
	ClientHasParts = Have;
	if (OfParts > 0)
	{
		ClientOfParts = OfParts;
	}
	NotifyChanged();
	if (CampaignParts.Length == 0)
	{
		Say("Session: " $ OtherName() $ " asked for the rest, and no copy of the parts is kept here; nothing to send again");
		return;
	}
	Say("Session: " $ OtherName() $ " has " $ ClientHasBytes $ " bytes in " $ Have $ " of " $ CampaignParts.Length
		$ " parts and nothing more comes" $ (Have > 0 ? "; its last (type " $ DataType $ ", history " $ HistoryIdx
		$ ", order " $ OrderIdx $ ", offset " $ LastOffset $ " of " $ OfParts $ ")" : ""));
	StartPart = FindPartAfter(Have, DataType, HistoryIdx, OrderIdx, LastOffset);
	SendMissingParts(StartPart);
	QueueMoreParts(Have);
}

/// Host: where in the kept copy the parts the client lacks begin, after the one it has last. With none there,
/// from the start; when its last is not one of the copy's by its numbers, after as many as it has.
function int FindPartAfter(int Have, int DataType, int HistoryIdx, int OrderIdx, int LastOffset)
{
	local int i;

	if (Have <= 0)
	{
		return 0;
	}
	for (i = 0; i < CampaignParts.Length; i++)
	{
		if (CampaignParts[i].OrderIndex == OrderIdx && CampaignParts[i].BunchOffset == LastOffset
			&& CampaignParts[i].HistoryIndex == HistoryIdx && int(CampaignParts[i].GameDataType) == DataType)
		{
			if (i + 1 != Have)
			{
				Say("Session: WARNING " $ OtherName() $ " has " $ Have $ " parts, and its last is part " $ i
					$ " here: it does not have all those before it, and only those after it go out again");
			}
			return i + 1;
		}
	}
	Say("Session: " $ OtherName() $ "'s last part is none of the " $ CampaignParts.Length
		$ " kept here by its numbers; going by how many it has");
	return Min(Have, CampaignParts.Length);
}

/// Host: puts the kept parts from StartPart on back in the game's send queue, at most CampaignRepairParts at a time,
/// as SendHistory queued them. The game sends them as it did the first time, and they follow the client's last part
/// there. A part that is still in the queue stays as it is.
function SendMissingParts(int StartPart)
{
	local XComGameStateNetworkManager NetMgr;
	local XComGameStateNetworkManager.PendingGameData Part;
	local int EndPart, Added, Queued, i;

	if (StartPart < 0 || StartPart >= CampaignParts.Length)
	{
		Say("Session: by the copy kept here " $ OtherName() $ " has every part; nothing to send again");
		return;
	}
	NetMgr = `XCOMNETMANAGER;
	EndPart = Min(CampaignParts.Length, StartPart + Max(1, class'XComCoop_Config'.default.CampaignRepairParts));
	for (i = StartPart; i < EndPart; i++)
	{
		if (IsPartQueued(NetMgr, i))
		{
			Queued++;
			continue;
		}
		Part = CampaignParts[i];
		Part.PendingState = ePDS_NotHandled;
		NetMgr.OutGameData.AddItem(Part);
		Added++;
	}
	CampaignRepairRounds++;
	CampaignRepairUpTo = EndPart;
	// Held-back parts among them are in the queue now too (QueueMoreParts goes on after them).
	PartsQueuedUpTo = Max(PartsQueuedUpTo, EndPart);
	Say("Session: sending parts " $ StartPart $ " to " $ (EndPart - 1) $ " of " $ CampaignParts.Length $ " again (round "
		$ CampaignRepairRounds $ "): " $ Added $ " back in the game's send queue" $ (Queued > 0 ? ", " $ Queued $ " still in it" : ""));
	NotifyChanged();
}

/// Host: is this part of the kept copy in the game's send queue now (sent and not answered for, or not sent yet)?
function bool IsPartQueued(XComGameStateNetworkManager NetMgr, int PartIdx)
{
	local int i;

	for (i = 0; i < NetMgr.OutGameData.Length; i++)
	{
		if (NetMgr.OutGameData[i].OrderIndex == CampaignParts[PartIdx].OrderIndex
			&& NetMgr.OutGameData[i].BunchOffset == CampaignParts[PartIdx].BunchOffset
			&& NetMgr.OutGameData[i].HistoryIndex == CampaignParts[PartIdx].HistoryIndex
			&& NetMgr.OutGameData[i].GameDataType == CampaignParts[PartIdx].GameDataType)
		{
			return true;
		}
	}
	return false;
}

/// Client (WatchHostLink): nothing more of the announced campaign or mission has come for
/// CampaignRepairAfterSeconds. Tells the host what the game's network layer holds of it, so the host sends the rest
/// again (HandleCampaignMissing): its bytes and parts, and the numbers of the last part.
function AskForMissingParts()
{
	local XComGameStateNetworkManager NetMgr;
	local array<byte> Params;
	local string Which;
	local int Have, Bytes;

	NetMgr = `XCOMNETMANAGER;
	RepairAsks++;
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(ExpectedFingerprint, Params);
	Have = AddInDataParams(NetMgr, Params, Which, Bytes);
	SendCommand(CMD_CAMPAIGN_MISSING, Params);
	Say("Session: nothing more of " $ (bTacticalWatch ? "the mission" : "the campaign") $ " from " $ OtherName() $ " for "
		$ class'XComCoop_Util'.static.FormatSeconds(HistoryWaitSeconds) $ " s; " $ Bytes $ " bytes in " $ Have $ " parts here"
		$ Which $ "; asking for the rest again (" $ RepairAsks $ ")");
	NotifyChanged();
}

/// Client (AskForMissingParts, AskForUpdateParts): what the game's network layer holds of what is coming, put in
/// Params as the host reads it (HandleCampaignMissing, HandleUpdateMissing): its bytes and parts, then the last
/// part's data type, history index, order index, bunch offset and parts in all. Which: the first and the last
/// part, for the log. Returns the parts.
function int AddInDataParams(XComGameStateNetworkManager NetMgr, out array<byte> Params, out string Which, out int Bytes)
{
	local int Have, i;

	Have = NetMgr.InGameData.Length;
	Bytes = 0;
	for (i = 0; i < Have; i++)
	{
		Bytes += NetMgr.InGameData[i].GameStateRaw.Length;
	}
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Bytes, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Have, Params);
	Which = "";
	if (Have > 0)
	{
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(int(NetMgr.InGameData[Have - 1].GameDataType), Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(NetMgr.InGameData[Have - 1].HistoryIndex, Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(NetMgr.InGameData[Have - 1].OrderIndex, Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(NetMgr.InGameData[Have - 1].BunchOffset, Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(NetMgr.InGameData[Have - 1].TotalBunches, Params);
		Which = ", the first " $ DescribePart(NetMgr.InGameData[0]) $ ", the last " $ DescribePart(NetMgr.InGameData[Have - 1]);
	}
	else
	{
		for (i = 0; i < 5; i++)
		{
			class'XComGameStateNetworkManager'.static.AddCommandParam_Int(0, Params);
		}
	}
	return Have;
}

// --- Updates that get stuck ------------------------------------------------------------------------
//
// On 10.12.2026 the client's game stood still in the middle of a mission (the host's log): update 366, 700 KB in
// 1152 parts, never came whole, and the client stood at the update before it for three minutes, its connection
// up. The repair of 08.12.2026 (AskForMissingParts) only looked after a whole campaign or mission on its way. An
// update is sent in parts the same way (SendPartialHistory), and the game's receiving side throws away every part
// that does not follow the one before; with one part lost, nothing after it could come in. The host's answer, the
// next update "anyway", could not help either: the game makes each update as the difference from the one before
// (XComGameStateNetworkManager.BaseHistoryData, which both sides move on with each update; the client's log of
// 09.12.2026 shows the two match), so one that never arrived leaves the next without its base. And when the host
// then sent the mission whole, the client's network layer still held the parts of the broken updates (2983, then
// 5012 parts of 2686), and the mission never came whole either. Updates in a mission grow with the mission: from
// about 90 KB in its first minutes to 360 KB after ten, up to 725 KB (the same log), so the longer it runs, the
// likelier a part goes missing. Two players from the Workshop lost their mission on 09.12.2026 with what they
// called a crash; that this was it is a guess, as the client's log they posted ends before the mission.
//
// Now:
// - The host keeps a copy of every update's parts (MirrorSend), and the client asks for the rest of the update
//   when nothing more of it has come for CampaignRepairAfterSeconds (AskForUpdateParts), again right after each
//   round of resent parts has come. The host puts what is missing back in the game's send queue, as for the
//   campaign (HandleUpdateMissing, SendMissingParts). The client also says when more has come
//   (CMD_UPDATE_PROGRESS).
// - An update that has not moved on for MirrorAckTimeoutSeconds goes out whole: the campaign, or the mission so
//   far (WatchMirrorAck). Never the next one on top of it.
// - Before the whole campaign or mission comes, the client's game throws away what it still holds of an earlier
//   transfer (ClearIncomingLeftovers), and late parts of an update while it comes (PurgeForeignParts).
// - (11.12.2026) No more than MaxPartsInFlight parts of one transfer are in the game's send queue at a time; the
//   rest go as the client says how far it has come (HoldBackParts, QueueMoreParts). The part that went missing was
//   no chance loss: the two updates of 10.12.2026 that never came were the only two of more than 1149 parts, and
//   the two Workshop players' client got exactly 1149 parts of their campaign on 08.12, 09.12 and 11.12.2026. The
//   same two lost three missions on 11.12.2026, the client "always" crashing after a few turns, with the build of
//   08.12.2026 (the client's log: the host's updates carried no number); their updates are bigger (a campaign of
//   19000 frames), so they reach that size sooner.
//
// Read from the game's code and the logs; not yet seen running (built 10.12 and 11.12.2026).

/// Host (Heartbeat, MirrorSend): has the update on its way stood still too long? Then the client is sent the
/// campaign or the mission so far whole.
function WatchMirrorAck()
{
	if (!bIsHost || !bAwaitingMirrorAck || SessionState != eCoopState_InCampaign || bClientLoading)
	{
		return;
	}
	if (class'XComCoop_Util'.static.Now() - MirrorAckWaitFrom < class'XComCoop_Config'.default.MirrorAckTimeoutSeconds
		&& class'XComCoop_Util'.static.Now() >= MirrorAckWaitFrom)
	{
		return;
	}
	Say("Session: update " $ MirrorSent $ " has not moved on for " $ class'XComCoop_Util'.static.FormatSeconds(class'XComCoop_Config'.default.MirrorAckTimeoutSeconds)
		$ " s (" $ OtherName() $ " has " $ UpdateClientHas $ " of its " $ CampaignParts.Length $ " parts); the next one would have no base there, so "
		$ (class'XComCoop_Util'.static.IsInTactical() ? "the mission so far" : "the campaign") $ " goes to " $ OtherName() $ " whole");
	if (bLastSendWasFrames)
	{
		EndFrameSyncTrial("no answer to an update sent as single frames");
	}
	Resync();
}

/// Host: more of the update on its way has come to the client (CMD_UPDATE_PROGRESS).
function HandleUpdateProgress(array<byte> RawParams)
{
	local int Num, Bytes, Have;

	if (!bIsHost || SessionState != eCoopState_InCampaign)
	{
		return;
	}
	Num = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	Bytes = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	Have = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	if (!bAwaitingMirrorAck || Num != MirrorSent)
	{
		return;
	}
	if (Have > UpdateClientHas)
	{
		UpdateClientHas = Have;
		MirrorAckWaitFrom = class'XComCoop_Util'.static.Now();
	}
	`log("Session: " $ OtherName() $ " has " $ Bytes $ " bytes in " $ Have $ " of the " $ CampaignParts.Length $ " parts of update " $ Num,, 'XComCoop');
	if (KeptUpdate == MirrorSent)
	{
		QueueMoreParts(Have);
	}
}

/// Host: nothing more of the update on its way reaches the client, and it says what it has (AskForUpdateParts).
/// The rest goes out again from the copy kept when it was sent, as for the campaign (HandleCampaignMissing).
function HandleUpdateMissing(array<byte> RawParams)
{
	local int Num, Bytes, Have, DataType, HistoryIdx, OrderIdx, LastOffset, OfParts, StartPart;

	if (!bIsHost || SessionState != eCoopState_InCampaign)
	{
		return;
	}
	Num = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	Bytes = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	Have = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	DataType = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	HistoryIdx = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	OrderIdx = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	LastOffset = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	OfParts = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	if (!bAwaitingMirrorAck || Num != MirrorSent || KeptUpdate != MirrorSent || CampaignParts.Length == 0)
	{
		Say("Session: " $ OtherName() $ " asked for the rest of update " $ Num $ "; the one on its way is "
			$ (bAwaitingMirrorAck ? string(MirrorSent) : "none") $ "; left");
		return;
	}
	if (Have > UpdateClientHas)
	{
		UpdateClientHas = Have;
		MirrorAckWaitFrom = class'XComCoop_Util'.static.Now();
	}
	Say("Session: " $ OtherName() $ " has " $ Bytes $ " bytes in " $ Have $ " of the " $ CampaignParts.Length
		$ " parts of update " $ Num $ " and nothing more comes" $ (Have > 0 ? "; its last (type " $ DataType $ ", history "
		$ HistoryIdx $ ", order " $ OrderIdx $ ", offset " $ LastOffset $ " of " $ OfParts $ ")" : ""));
	StartPart = FindPartAfter(Have, DataType, HistoryIdx, OrderIdx, LastOffset);
	SendMissingParts(StartPart);
	QueueMoreParts(Have);
}

/// Client (WatchHostLink, every heartbeat while an update is on its way): what the game's network layer holds
/// of it. More than before: the host hears of it. Nothing more for CampaignRepairAfterSeconds, or right after a
/// round of parts sent again has come: asks for the rest (AskForUpdateParts).
function WatchStuckUpdate()
{
	local XComGameStateNetworkManager NetMgr;
	local array<byte> Params;
	local int Parts, Bytes, i;

	NetMgr = `XCOMNETMANAGER;
	Parts = NetMgr.InGameData.Length;
	for (i = 0; i < Parts; i++)
	{
		Bytes += NetMgr.InGameData[i].GameStateRaw.Length;
	}
	if (Parts != UpdateInParts || Bytes != UpdateInBytes)
	{
		bUpdateMovedSinceAsk = UpdateRepairAsks > 0 && UpdateInParts >= 0;
		UpdateInParts = Parts;
		UpdateInBytes = Bytes;
		UpdateStillSeconds = 0;
		// The parts are word from the host too (as for the campaign: NoteIncomingHistory).
		NoteHeard();
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(IncomingUpdate, Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Bytes, Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Parts, Params);
		SendCommand(CMD_UPDATE_PROGRESS, Params);
		return;
	}
	UpdateStillSeconds += class'XComCoop_Config'.default.HeartbeatIntervalSeconds;
	if (class'XComCoop_Config'.default.CampaignRepairAfterSeconds > 0
		&& (bUpdateMovedSinceAsk || UpdateStillSeconds >= class'XComCoop_Config'.default.CampaignRepairAfterSeconds))
	{
		bUpdateMovedSinceAsk = false;
		UpdateStillSeconds = 0;
		AskForUpdateParts();
	}
}

/// Client (WatchStuckUpdate): tells the host what has come of the update on its way, so it sends the rest
/// again (HandleUpdateMissing).
function AskForUpdateParts()
{
	local XComGameStateNetworkManager NetMgr;
	local array<byte> Params;
	local string Which;
	local int Have, Bytes;

	NetMgr = `XCOMNETMANAGER;
	UpdateRepairAsks++;
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(IncomingUpdate, Params);
	Have = AddInDataParams(NetMgr, Params, Which, Bytes);
	SendCommand(CMD_UPDATE_MISSING, Params);
	Say("Session: nothing more of update " $ IncomingUpdate $ " from " $ OtherName() $ " comes; " $ Bytes $ " bytes in "
		$ Have $ " parts here" $ Which $ "; asking for the rest (" $ UpdateRepairAsks $ ")");
}

/// Client (HandleMirrorCommand): an update of the host's is on its way; this game watches it come
/// (WatchStuckUpdate) until it is in (UpdateArrived).
function NoteUpdateComing(int Num)
{
	IncomingUpdate = Num;
	UpdateInParts = -1;
	UpdateInBytes = -1;
	UpdateStillSeconds = 0;
	bUpdateMovedSinceAsk = false;
	UpdateRepairAsks = 0;
}

/// Client: the update on its way is in, or no longer coming (the whole campaign or mission is).
function UpdateArrived()
{
	if (IncomingUpdate != 0 && UpdateRepairAsks > 0)
	{
		Say("Session: update " $ IncomingUpdate $ " from " $ OtherName() $ " came whole after asking for the rest " $ UpdateRepairAsks $ " times");
	}
	IncomingUpdate = 0;
	UpdateRepairAsks = 0;
}

/// Client (HandleCampaignCommand): the whole campaign or mission comes now. What the game's network layer still
/// holds of an earlier transfer that never came whole would stand in its way (10.12.2026: 2983 parts of a mission
/// of 2686, and it never came), and nothing of it is of use any more: the whole history replaces it.
function ClearIncomingLeftovers()
{
	local XComGameStateNetworkManager NetMgr;
	local int Count;

	NetMgr = `XCOMNETMANAGER;
	Count = NetMgr.InGameData.Length;
	if (Count == 0)
	{
		return;
	}
	NetMgr.InGameData.Length = 0;
	Say("Session: threw away " $ Count $ " parts of an earlier transfer from " $ OtherName() $ " that never came whole");
}

/// Client (WatchHostLink, while the whole campaign or mission comes): parts of an update that come late, after the
/// leftovers were thrown away, are not of the whole history (that comes as eGDT_History) and would stand in its way
/// the same way. Thrown away as they come.
function PurgeForeignParts()
{
	local XComGameStateNetworkManager NetMgr;
	local int Count, i;

	NetMgr = `XCOMNETMANAGER;
	for (i = NetMgr.InGameData.Length - 1; i >= 0; i--)
	{
		if (NetMgr.InGameData[i].GameDataType != eGDT_History)
		{
			NetMgr.InGameData.Remove(i, 1);
			Count++;
		}
	}
	if (Count > 0)
	{
		Say("Session: threw away " $ Count $ " late parts of an update while the whole " $ (bTacticalWatch ? "mission" : "campaign") $ " comes");
	}
}

/// For the log: one part of what the game's network layer sends or receives, by the numbers it keeps.
static function string DescribePart(XComGameStateNetworkManager.PendingGameData Part)
{
	return "(type " $ int(Part.GameDataType) $ ", history " $ Part.HistoryIndex $ ", order " $ Part.OrderIndex $ ", offset "
		$ Part.BunchOffset $ " of " $ Part.TotalBunches $ ", " $ Part.GameStateRaw.Length $ " bytes, state " $ int(Part.PendingState) $ ")";
}

/// Both: the game's own network logs (NetLogNames: the engine's DevNet, Firaxis' XCom_Net and so on) are off by
/// default. They are on from the moment this game listens or joins (AddNetDelegates) until the session ends
/// (Reset), so Launch.log says what the game itself does with the connection and with the parts it sends, which
/// script cannot see. The user asked for them on 08.12.2026, after a campaign stopped coming without a word.
function SetNetLog(bool bOn)
{
	local WorldInfo WI;
	local string Names;
	local int i;

	if (bNetLogOpen == bOn || class'XComCoop_Config'.default.NetLogNames.Length == 0)
	{
		return;
	}
	WI = class'WorldInfo'.static.GetWorldInfo();
	if (WI == none)
	{
		return;
	}
	bNetLogOpen = bOn;
	for (i = 0; i < class'XComCoop_Config'.default.NetLogNames.Length; i++)
	{
		// The engine's console command; it answers in the log ("Unsuppressed event ...").
		WI.ConsoleCommand((bOn ? "UNSUPPRESS " : "SUPPRESS ") $ class'XComCoop_Config'.default.NetLogNames[i]);
		Names $= (i > 0 ? ", " : "") $ class'XComCoop_Config'.default.NetLogNames[i];
	}
	Say("Session: the game's own network logs " $ (bOn ? "on" : "off") $ ": " $ Names);
}

/// Host (Heartbeat, while the whole campaign or mission is on its way): the screen counts the seconds, and
/// the log says now and then what the game's network layer still holds to send and what the client has.
function WatchCampaignSend()
{
	local XComGameStateNetworkManager NetMgr;
	local int Parts, Bytes, NotSent, Unconfirmed, i;

	NotifyChanged();
	if (!ProgressLogDue())
	{
		return;
	}
	NetMgr = `XCOMNETMANAGER;
	OutDataSize(NetMgr, Parts, Bytes);
	for (i = 0; i < NetMgr.OutGameData.Length; i++)
	{
		// ePendingDataState: 0 = ePDS_NotHandled, 1 = ePDS_Sent, 2 = ePDS_Processed.
		if (int(NetMgr.OutGameData[i].PendingState) == 0)
		{
			NotSent++;
		}
		else if (int(NetMgr.OutGameData[i].PendingState) == 1)
		{
			Unconfirmed++;
		}
	}
	Say("Session: " $ (class'XComCoop_Util'.static.IsInTactical() ? "the mission" : "the campaign") $ " has been on its way to " $ OtherName()
		$ " for " $ class'XComCoop_Util'.static.FormatSeconds(class'XComCoop_Util'.static.Now() - CampaignSendTime) $ " s ("
		$ CampaignSendBytes $ " bytes in " $ CampaignSendParts $ " parts); the game's send queue holds " $ Bytes $ " bytes in " $ Parts
		$ " parts (" $ NotSent $ " not sent yet, " $ Unconfirmed $ " sent and not confirmed); " $ OtherName()
		$ (ClientHasBytes < 0 ? " has not said how much it has" : " has " $ ClientHasBytes $ " bytes in " $ ClientHasParts $ " parts"
			$ (ClientOfParts > 0 ? " of " $ ClientOfParts : ""))
		$ (CampaignRepairRounds > 0 ? "; parts went out again in " $ CampaignRepairRounds $ " rounds, up to part " $ CampaignRepairUpTo : "")
		$ (PartsQueuedUpTo < CampaignParts.Length ? "; " $ (CampaignParts.Length - PartsQueuedUpTo) $ " parts wait for room (MaxPartsInFlight)" : ""));
}

/// Client (WatchHostLink, while an announced campaign or mission has not come): what of it the game's
/// network layer holds so far. When more has come, the host hears of it (CMD_CAMPAIGN_PROGRESS); true then.
function bool NoteIncomingHistory()
{
	local XComGameStateNetworkManager NetMgr;
	local array<byte> Params;
	local int Bytes, OfParts, i;

	NetMgr = `XCOMNETMANAGER;
	for (i = 0; i < NetMgr.InGameData.Length; i++)
	{
		Bytes += NetMgr.InGameData[i].GameStateRaw.Length;
		OfParts = Max(OfParts, NetMgr.InGameData[i].TotalBunches);
	}
	if (ProgressLogDue())
	{
		Say("Session: " $ (bTacticalWatch ? "the mission" : "the campaign") $ " from " $ OtherName() $ ": " $ Bytes $ " bytes in "
			$ NetMgr.InGameData.Length $ " parts" $ (OfParts > 0 ? " of " $ OfParts : "") $ " here, "
			$ class'XComCoop_Util'.static.FormatSeconds(HistoryWaitTotalSeconds) $ " s after it was announced");
	}
	if (Bytes == HistoryInBytes && NetMgr.InGameData.Length == HistoryInParts)
	{
		return false;
	}
	HistoryInBytes = Bytes;
	HistoryInParts = NetMgr.InGameData.Length;
	HistoryInOfParts = OfParts;
	// The parts are word from the host too: its small messages can wait behind them on the line, and the
	// silence limit (HostSilenceTimeoutSeconds) must not end a transfer that is still coming.
	NoteHeard();
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(HistoryInBytes, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(HistoryInParts, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(HistoryInOfParts, Params);
	SendCommand(CMD_CAMPAIGN_PROGRESS, Params);
	NotifyChanged();
	return true;
}

/// Both: has CampaignProgressLogSeconds passed since the log last said how far the whole campaign or
/// mission had come? Then it is due now.
function bool ProgressLogDue()
{
	local float TimeNow;

	TimeNow = class'XComCoop_Util'.static.Now();
	// Now() starts again at 0 on every map.
	if (TimeNow >= CampaignProgressLoggedAt && TimeNow - CampaignProgressLoggedAt < class'XComCoop_Config'.default.CampaignProgressLogSeconds)
	{
		return false;
	}
	CampaignProgressLoggedAt = TimeNow;
	return true;
}

/// Both, for the CO-OP screen while a whole campaign or mission is on its way: how far it has come ("" =
/// nothing to say yet).
function string CampaignProgressText()
{
	local string Seconds, Line;

	if (bIsHost)
	{
		if (SessionState != eCoopState_SendingCampaign || CampaignSendBytes <= 0)
		{
			return "";
		}
		Seconds = string(int(class'XComCoop_Util'.static.Now() - CampaignSendTime));
		if (ClientHasBytes < 0)
		{
			Line = Repl(Repl(strCampaignSendSize, "%SIZE", class'XComCoop_Util'.static.FormatBytes(CampaignSendBytes)), "%SECONDS", Seconds);
		}
		else
		{
			Line = Repl(Repl(Repl(Repl(Repl(strCampaignHostProgress, "%PLAYER", OtherName()),
				"%DONE", class'XComCoop_Util'.static.FormatBytes(ClientHasBytes)),
				"%SIZE", class'XComCoop_Util'.static.FormatBytes(CampaignSendBytes)),
				"%PERCENT", string(WholePercent(ClientHasBytes, CampaignSendBytes))),
				"%SECONDS", Seconds);
		}
		// Parts got lost on the way and go out again (SendMissingParts).
		return Line $ (CampaignRepairRounds > 0 ? "<br>" $ strCampaignHostRepair : "");
	}
	if (SessionState != eCoopState_LoadingCampaign || ReceivedFingerprint != "")
	{
		return "";
	}
	if (HistoryInBytes <= 0)
	{
		Line = Repl(strCampaignClientWaiting, "%SECONDS", string(int(HistoryWaitTotalSeconds)));
	}
	else if (HistoryInOfParts > 0)
	{
		Line = Repl(Repl(strCampaignClientProgress, "%DONE", class'XComCoop_Util'.static.FormatBytes(HistoryInBytes)),
			"%PERCENT", string(WholePercent(HistoryInParts, HistoryInOfParts)));
	}
	else
	{
		Line = Repl(strCampaignClientProgressNoTotal, "%DONE", class'XComCoop_Util'.static.FormatBytes(HistoryInBytes));
	}
	// It asked the host for the rest (AskForMissingParts).
	return Line $ (RepairAsks > 0 ? "<br>" $ Repl(strCampaignClientRepair, "%PLAYER", OtherName()) : "");
}

/// 0 to 100: Part of Whole in whole percent (worked out in floats: bytes times 100 can be more than an int holds).
static function int WholePercent(int Part, int Whole)
{
	if (Whole <= 0)
	{
		return 0;
	}
	return Clamp(int(float(Part) * 100.0 / float(Whole)), 0, 100);
}

/// Host: the client is on the Avenger, in sync, and the connection survived its map load.
/// Start sending changes.
function HandleArrived(array<byte> RawParams)
{
	local string Fp;

	if (!bIsHost)
	{
		return;
	}
	Fp = class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams);
	Say("Session: " $ OtherName() $ (class'XComCoop_Util'.static.IsInTactical() ? " has loaded our mission" : " is on the Avenger")
		$ ", the connection survived the map load. fingerprint " $ Fp);
	if (Fp != SentFingerprint)
	{
		Say("Session: " $ OtherName() $ " arrived with another campaign: " $ class'XComCoop_Util'.static.DescribeDifference(SentFingerprint, Fp));
		if (!class'XComCoop_Util'.static.IsInTactical())
		{
			Resync();
			return;
		}
		// Phase 5, step 1: watching a mission; sending it again would load it again. The log shows
		// what the client's load added, for the next step.
		Say("Session: watching goes on anyway (in a mission)");
	}
	Notices.AddItem(Repl(strClientArrived, "%PLAYER", OtherName()));
	bClientLoading = false;
	MirrorAckIndex = CampaignSentIndex;
	StartMirroring();
	if (!class'XComCoop_Util'.static.IsInTactical())
	{
		SendPopupsKeptForReturn();
	}
	if (class'XComCoop_Util'.static.IsInTactical())
	{
		// Phase 5, step 2: the client's soldiers in this mission, and where the turn stands (step 3).
		bClientArrivedInMission = true;
		AssignClientUnits();
		SendOwners();
		SendTurnState();
		SendMissedFilms();
	}
	if (`XCOMHISTORY.GetCurrentHistoryIndex() > CampaignSentIndex)
	{
		// Changes made while the client was loading.
		bMirrorDirty = true;
		ScheduleMirrorSend();
	}
	NotifyChanged();
}

// --- Phase 2: mirroring ------------------------------------------------------------------------

/// Host: listen for new game states. The history drops its delegates on map changes, so
/// this registers again every time.
function StartMirroring()
{
	`XCOMHISTORY.UnRegisterOnNewGameStateDelegate(HandleNewGameState);
	`XCOMHISTORY.RegisterOnNewGameStateDelegate(HandleNewGameState);
	bAwaitingMirrorAck = false;
	ClockYear = 0;
	ClockScale = -1;
	MoversInFlight.Length = 0;
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.MirrorClockSeconds, true, nameof(MirrorClock), self);
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.MirrorMoverSeconds, true, nameof(MirrorMovers), self);
	Say("Session: mirroring started");
}

/// Both: stop sending (host) or throwing away own game states (client).
function StopMirroring()
{
	local XComCoop_Timers TimerActor;

	`XCOMHISTORY.UnRegisterOnNewGameStateDelegate(HandleNewGameState);
	TimerActor = class'XComCoop_Timers'.static.Find(false);
	if (TimerActor != none)
	{
		TimerActor.ClearTimer(nameof(MirrorSend), self);
		TimerActor.ClearTimer(nameof(MirrorGuard), self);
		TimerActor.ClearTimer(nameof(MirrorClock), self);
		TimerActor.ClearTimer(nameof(MirrorMovers), self);
		TimerActor.ClearTimer(nameof(FreezeClientTime), self);
		TimerActor.ClearTimer(nameof(ResendWhenReady), self);
	}
	MoversInFlight.Length = 0;
	MoverTracks.Length = 0;
	bMoverPlayback = false;
	MoverNewestHostTime = 0;
	PendingUntil = 0;
	PopupsToSend.Length = 0;
	PopupsToShow.Length = 0;
	bResendWhenReady = false;
	RemoveWatchBanner();
	RemoveLockBanner();
	LockSentID = 0;
	LockSignature = "";
	OtherLockID = 0;
	LockNoticeShownFor = 0;
	ClientRequestPopups.Length = 0;
	bMirrorDirty = false;
	bAwaitingMirrorAck = false;
	bMirrorReady = false;
}

/// Host: a new game state was added to the history.
function HandleNewGameState(XComGameState NewGameState)
{
	if (!bIsHost || SessionState != eCoopState_InCampaign || bClientLoading)
	{
		return;
	}
	bMirrorDirty = true;
	ScheduleMirrorSend();
}

/// Host: send after a short delay, so a burst of game states goes out as one update. Shorter in a
/// mission, where the other player waits for every change (MirrorSendDelayTacticalSeconds).
function ScheduleMirrorSend()
{
	local float Delay;

	if (!class'XComCoop_Timers'.static.IsScheduled(nameof(MirrorSend), self))
	{
		Delay = class'XComCoop_Util'.static.IsInTactical() ? class'XComCoop_Config'.default.MirrorSendDelayTacticalSeconds
			: class'XComCoop_Config'.default.MirrorSendDelaySeconds;
		class'XComCoop_Timers'.static.Schedule(FMax(0.01, Delay), false, nameof(MirrorSend), self);
	}
}

/// Host (ProcessOrderQueue): the client's order is in the history; its result goes out on the next
/// tick (not from inside the call that brought the order). While the update before it is still on its
/// way, it goes out when that one is confirmed (HandleMirrorAck).
function MirrorSendNow()
{
	if (!bIsHost || !bMirrorDirty || bAwaitingMirrorAck)
	{
		return;
	}
	class'XComCoop_Timers'.static.Cancel(nameof(MirrorSend), self);
	class'XComCoop_Timers'.static.Schedule(0.01, false, nameof(MirrorSend), self);
}

/// Host: tells the client to drop its own game states, then sends the frames it lacks.
///
/// The game's own way (SendPartialHistory) is a binary difference of the whole history as it was sent
/// last (XComGameStateNetworkManager.BaseHistoryData, eGDT_HistoryDelta), and the other game takes it
/// in as a whole history (ProcessIncomingHistory). Measured on 06.12.2026 in a mission: this game spent
/// 20 ms on an update at 2000 frames and 75 ms at 3700, the client's game 0.3-0.5 s and 0.9-1.0 s, for
/// a handful of new frames each time. The game's own multiplayer uses it too, on histories that start
/// with the match.
///
/// A trial beside it (CoopFrameSync in the console, bFrameSync in the ini; off unless asked for): in a
/// mission the new frames go out one by one, each as a game state of its own (SendGameState, which the
/// game's multiplayer lobby uses for a player's loadout), and the client's game adds them to its
/// history (HandleReceiveGameState). What the game's network layer does with such a game state on
/// the other side is not known from its script; the client says how it went with every confirmation,
/// and one that went wrong ends the trial for the mission.
///
/// Going back to the game's own way after single frames (the trial ended or was turned off): the
/// game's network layer counts by itself which frames the other side has, and it has not seen the
/// single ones. Whether it would then add them a second time is not known either, so the mission goes
/// out as a whole first (SendCampaign), as to a client that joins again: its game loads the mission
/// once more, and both sides count from the same history.
function MirrorSend()
{
	local XComGameStateNetworkManager NetMgr;
	local XComGameStateHistory History;
	local array<XComGameState> Frames;
	local XComGameState Frame;
	local array<byte> Params;
	local int StartMs, SendMs, PartsBefore, BytesBefore, Parts, Bytes, First, i;
	local bool bFrames, bWantFrames, bNewFrames;

	if (!bIsHost || SessionState != eCoopState_InCampaign || bClientLoading || !bMirrorDirty || !class'XComCoop_Util'.static.IsConnected())
	{
		return;
	}
	if (HistoryBeingBuilt())
	{
		// Sent on a frame soon, when the rules are through (TacticalFrame).
		bMirrorSendWaiting = true;
		return;
	}
	if (OtherSideSilent())
	{
		// Sent when the client is heard again (NoteHeard).
		bMirrorSendWaiting = true;
		return;
	}
	bMirrorSendWaiting = false;
	if (bAwaitingMirrorAck)
	{
		// HandleMirrorAck sends again when the answer comes; one that stands still too long goes out whole
		// (WatchMirrorAck).
		WatchMirrorAck();
		return;
	}

	NetMgr = `XCOMNETMANAGER;
	History = `XCOMHISTORY;
	// The trial: every frame the client lacks, as it is kept in the history.
	First = ClientHasIndex + 1;
	bWantFrames = UseFrameSync() && ClientHasIndex > 0;
	bNewFrames = History.GetCurrentHistoryIndex() >= First;
	bFrames = bWantFrames && bNewFrames;
	for (i = First; bFrames && i <= History.GetCurrentHistoryIndex(); i++)
	{
		Frame = History.GetGameStateFromHistory(i, eReturnType_Reference);
		bFrames = Frame != none;
		Frames.AddItem(Frame);
	}
	if (bFramesSinceFullHistory && (!bWantFrames || (bNewFrames && !bFrames)))
	{
		Say("Session: back to the game's own way of sending; the mission goes to " $ OtherName() $ " as a whole first, and its game loads it once more");
		SendCampaign();
		return;
	}
	if (bWantFrames && !bNewFrames)
	{
		// Nothing new to send, and an empty update the game's own way would mix the two ways.
		bMirrorDirty = false;
		return;
	}
	bFramesSinceFullHistory = bFramesSinceFullHistory || bFrames;
	bMirrorDirty = false;
	bAwaitingMirrorAck = true;
	bLastSendWasFrames = bFrames;
	MirrorSendTime = class'XComCoop_Util'.static.Now();
	MirrorSentFingerprint = MirrorFingerprint();
	MirrorSent++;
	Params.Length = 0;
	// Its number, so the client can ask for the rest of this one (AskForUpdateParts).
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(MirrorSent, Params);
	if (bFrames)
	{
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(First, Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Frames.Length, Params);
	}
	SendCommand(CMD_MIRROR, Params);
	// Timed and weighed: on 05.12.2026 the updates in a mission took longer and longer to be confirmed,
	// and nothing said whether this game, the line or the other game spent the time.
	OutDataSize(NetMgr, PartsBefore, BytesBefore);
	StartMs = DayMs();
	if (bFrames)
	{
		foreach Frames(Frame)
		{
			NetMgr.SendGameState(Frame, FRAME_SYNC_INDEX);
		}
	}
	else
	{
		NetMgr.SendPartialHistory(History, `XEVENTMGR);
	}
	SendMs = MsSince(StartMs);
	OutDataSize(NetMgr, Parts, Bytes);
	// A copy of its parts, to send again what gets lost on the way (HandleUpdateMissing).
	KeepCampaignParts(NetMgr, Parts - PartsBefore, true);
	KeptUpdate = MirrorSent;
	MirrorAckWaitFrom = MirrorSendTime;
	UpdateClientHas = 0;
	ClientHasIndex = History.GetCurrentHistoryIndex();
	// Popups shown since the last update go after the changes they belong to.
	SendPopups();
	`log("Session: update " $ MirrorSent $ " sent, index " $ ClientHasIndex $ ", fingerprint " $ MirrorSentFingerprint
		$ ", handing it to the game took " $ SendMs $ " ms, " $ (Bytes - BytesBefore) $ " bytes in " $ (Parts - PartsBefore) $ " parts"
		$ (bFrames ? ", as " $ Frames.Length $ " single frames from index " $ First : "") $ NetBaseInfo(NetMgr),, 'XComCoop');
	NotifyChanged();
}

/// Host: are the tactical rules building a game state right now, in another thread? A move that can
/// be interrupted is worked out that way (X2GameRuleset.LatentSubmitGameStateContext,
/// BuildingLatentGameState: "true while a game state is building on another thread"), and until it is
/// done the history must not be read as a whole: the game itself does not save then
/// (X2TacticalGameRuleset.IsSavingAllowed). Sending the history reads it the same way.
///
/// On 06.12.2026 the host's game crashed twice, ten minutes into a mission, both times with a read of
/// address 0xE0 at XCom2.exe+0x4ce235 in a thread that was not the game's own, while this mod's update
/// was being handed to the game, a tenth of a second after the aliens' turn had begun with a move. Both
/// times the history counted one game state more than its newest index (the one being built). Updates
/// in a mission had gone out 0.1 s after a change since the day before (MirrorSendDelayTacticalSeconds),
/// which is when the first move of a turn is being worked out. That the two met is read from the two
/// logs and the two crash dumps; the crash itself is in the game's own code.
///
/// Also while the history holds a game state that is not its newest index yet, whoever is building it:
/// but only for MirrorBusyMaxSeconds, so that a count this mod misreads cannot stop the updates for good.
function bool HistoryBeingBuilt()
{
	local X2TacticalGameRuleset Rules;
	local XComGameStateHistory History;
	local bool bLatent, bPending;

	if (!bIsHost || !class'XComCoop_Util'.static.IsInTactical())
	{
		HistoryBusySince = 0;
		return false;
	}
	Rules = `TACTICALRULES;
	bLatent = Rules != none && (Rules.BuildingLatentGameState || Rules.IsDoingLatentSubmission());
	History = `XCOMHISTORY;
	bPending = History.GetNumGameStates() - 1 != History.GetCurrentHistoryIndex();
	if (!bLatent && !bPending)
	{
		HistoryBusySince = 0;
		return false;
	}
	if (HistoryBusySince <= 0 || class'XComCoop_Util'.static.Now() < HistoryBusySince)
	{
		HistoryBusySince = class'XComCoop_Util'.static.Now();
	}
	if (!bLatent && class'XComCoop_Util'.static.Now() - HistoryBusySince > class'XComCoop_Config'.default.MirrorBusyMaxSeconds)
	{
		`log("Session: the history has counted " $ History.GetNumGameStates() $ " game states at index " $ History.GetCurrentHistoryIndex()
			$ " for " $ class'XComCoop_Config'.default.MirrorBusyMaxSeconds $ " s and the rules build nothing; sending anyway",, 'XComCoop');
		HistoryBusySince = 0;
		return false;
	}
	return true;
}

/// Host: has the client said nothing for MirrorHoldSilenceSeconds? Then its game is likely standing still:
/// a film (Bink) stops a game's frames for as long as it plays. On 06.12.2026 the host sent an update of
/// 300 KB into a client whose game stood still for 14 s while a film played there, the game's network
/// layer gave up on the connection, and the client's soldiers went to the host. The updates wait until the
/// client is heard again (NoteHeard); the small words between the two (the heartbeat) go on.
function bool OtherSideSilent()
{
	local float Silence;
	local bool bSilent;

	if (!bIsHost || class'XComCoop_Config'.default.MirrorHoldSilenceSeconds <= 0 || LastHeardAt <= 0)
	{
		return false;
	}
	// Now() starts again on every map; a word from another map does not count either way.
	Silence = class'XComCoop_Util'.static.Now() - LastHeardAt;
	bSilent = Silence > class'XComCoop_Config'.default.MirrorHoldSilenceSeconds;
	if (bSilent && !bMirrorHeldForSilence)
	{
		bMirrorHeldForSilence = true;
		Say("Session: nothing from " $ OtherName() $ " for " $ class'XComCoop_Util'.static.FormatSeconds(Silence)
			$ " s (a film may hold its game still); updates wait until it answers");
	}
	return bSilent;
}

/// Host (TacticalFrame, every frame in a mission; NoteHeard): what waited for the rules, or for the client
/// to answer, goes out now.
function SendWhatWaited()
{
	if (!bMirrorSendWaiting && !bCampaignSendWaiting)
	{
		return;
	}
	if (HistoryBeingBuilt() || (bMirrorSendWaiting && !bCampaignSendWaiting && OtherSideSilent()))
	{
		return;
	}
	if (bCampaignSendWaiting)
	{
		bCampaignSendWaiting = false;
		bMirrorSendWaiting = false;
		if (class'XComCoop_Util'.static.IsConnected())
		{
			SendCampaign();
		}
	}
	else
	{
		bMirrorSendWaiting = false;
		MirrorSend();
	}
}

/// Both, for the log: what the game's network layer keeps to work out the next difference of the history
/// (BaseHistoryData: "Last sent history data used for binary Delta updates"), and how far it counts the
/// other side. Measured on 06.12.2026: an update the game's own way grew by about 180 bytes for every frame
/// since the last whole history, whatever was new in it (one or two new frames: 50 KB just after the
/// mission went out, 140 KB 740 frames later). If this base stays as it was at the whole history, the
/// difference is worked out against that and grows with the mission; if it grows with every update, the
/// growth comes from elsewhere.
function string NetBaseInfo(XComGameStateNetworkManager NetMgr)
{
	local string Info;

	Info = "; the game's base for differences " $ NetMgr.BaseHistoryData.Length $ " bytes";
	if (NetMgr.Connections.Length > 0)
	{
		Info $= ", it counts " $ OtherName() $ " at sent index " $ NetMgr.Connections[0].CurrentSendHistoryIndex
			$ " and received index " $ NetMgr.Connections[0].CurrentRecvHistoryIndex
			$ (NetMgr.Connections[0].bHasFullHistory ? ", full history" : "");
	}
	return Info;
}

/// Host: what the game's network layer holds to send, in parts and bytes (its queue is open to script).
/// Read before and after a send, the difference is what that send put there.
function OutDataSize(XComGameStateNetworkManager NetMgr, out int Parts, out int Bytes)
{
	local int i;

	Parts = NetMgr.OutGameData.Length;
	Bytes = 0;
	for (i = 0; i < Parts; i++)
	{
		Bytes += NetMgr.OutGameData[i].GameStateRaw.Length;
	}
}

/// Host: do the mission's new frames go out one by one (the trial in MirrorSend)? Only in a mission
/// the client is in, to its last frame, and not again in a mission where it went wrong.
function bool UseFrameSync()
{
	if (!bIsHost || !bTacticalHosting || bFrameSyncFailed || !class'XComCoop_Util'.static.IsInTactical())
	{
		return false;
	}
	return bFrameSyncSet ? bFrameSync : class'XComCoop_Config'.default.bFrameSync;
}

/// Host (CoopFrameSync in the console): turns the trial on or off for this game session.
function SetFrameSync(bool bOn)
{
	bFrameSync = bOn;
	bFrameSyncSet = true;
	bFrameSyncFailed = false;
	Say("Session: the mission's new frames go out " $ (bOn ? "one by one (a trial)" : "the game's own way") $ " from the next update"
		$ (bIsHost ? "" : "; only the host's setting counts"));
}

/// Host: the trial did not work in this mission. The mission goes out as a whole next (MirrorSend
/// says why), whatever state the trial left the client's history in, and then the game's own way.
function EndFrameSyncTrial(string Why)
{
	if (bFrameSyncFailed)
	{
		return;
	}
	bFrameSyncFailed = true;
	Say("Session: single frames did not work (" $ Why $ "); the game's own way for the rest of this mission");
	// The client lacks what that update held: something must go out even if nothing new happens here.
	bMirrorDirty = true;
	ScheduleMirrorSend();
}

/// The time of day in milliseconds, from the PC's clock. The game's own clocks stand still within a
/// frame, and this is for timing what happens inside one (MsSince).
function int DayMs()
{
	local int Year, Month, DayOfWeek, Day, Hour, Min, Sec, MSec;

	GetSystemTime(Year, Month, DayOfWeek, Day, Hour, Min, Sec, MSec);
	return ((Hour * 60 + Min) * 60 + Sec) * 1000 + MSec;
}

/// Milliseconds since StartMs (a value of DayMs), also across midnight.
function int MsSince(int StartMs)
{
	local int Elapsed;

	Elapsed = DayMs() - StartMs;
	if (Elapsed < 0)
	{
		Elapsed += 86400000;
	}
	return Elapsed;
}

/// Both: what the two games compare after an update. On the Avenger the campaign in short
/// (HistoryFingerprint, which reads every object there is); a difference there sends the campaign
/// again. In a mission only the number of frames: a difference there is only written to the log
/// (HandleMirrorAck), and the long one was read through on both sides for every update.
function string MirrorFingerprint()
{
	if (class'XComCoop_Util'.static.IsInTactical())
	{
		return "frames=" $ `XCOMHISTORY.GetNumGameStates();
	}
	return class'XComCoop_Util'.static.HistoryFingerprint(`XCOMHISTORY);
}

/// Host: the client applied an update. A different fingerprint means the campaigns drifted
/// apart, so the whole campaign goes out again.
function HandleMirrorAck(array<byte> RawParams)
{
	local int ClientIndex, ClientMs, HitchMs, TransferMs, SeenBytes, FrameResult, FramesIn;
	local string Fp, Timing;

	if (!bIsHost || SessionState != eCoopState_InCampaign)
	{
		return;
	}
	ClientIndex = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	Fp = class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams);
	// In a mission, from 05.12.2026: how long the client's game took from the word that an update was
	// on its way until its frames were in. -1 = not said (the Avenger, or an older build).
	ClientMs = RawParams.Length > 0 ? class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams) : -1;
	// From 06.12.2026, to tell the line from the client's own work: how long the frame that put the
	// update in had run by then, when the client's network layer last got more of it, how much it held
	// at most, and how single frames went (0 = the game's own way, 1 = all in, -1 = not).
	HitchMs = RawParams.Length > 0 ? class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams) : -1;
	TransferMs = RawParams.Length > 0 ? class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams) : -1;
	SeenBytes = RawParams.Length > 0 ? class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams) : -1;
	FrameResult = RawParams.Length > 0 ? class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams) : 0;
	FramesIn = RawParams.Length > 0 ? class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams) : 0;
	bAwaitingMirrorAck = false;
	MirrorAckIndex = ClientIndex;
	if (FrameResult < 0)
	{
		EndFrameSyncTrial(OtherName() $ "'s game could put in " $ FramesIn $ " of them and stands at index " $ ClientIndex);
	}
	if (Fp != MirrorSentFingerprint)
	{
		Say("Session: update " $ MirrorSent $ " DIFFERS on " $ OtherName() $ " (index " $ ClientIndex $ "): "
			$ class'XComCoop_Util'.static.DescribeDifference(MirrorSentFingerprint, Fp));
		if (!class'XComCoop_Util'.static.IsInTactical())
		{
			Resync();
			return;
		}
		// Phase 5, step 1: the client only watches the mission; logged, not sent again.
	}
	if (ClientMs >= 0)
	{
		Timing = ", of which " $ ClientMs $ " ms in " $ OtherName() $ "'s game from the word to the frames being in";
		if (HitchMs >= 0)
		{
			Timing $= " (the frame that put them in had run " $ HitchMs $ " ms; its network layer last got more "
				$ (TransferMs >= 0 ? TransferMs $ " ms after the word, " $ SeenBytes $ " bytes at most" : "at a time this mod did not see") $ ")";
		}
		if (FrameResult != 0)
		{
			Timing $= (FrameResult > 0 ? "; " $ FramesIn $ " single frames in" : "; single frames FAILED after " $ FramesIn);
		}
	}
	`log("Session: update " $ MirrorSent $ " confirmed after "
		$ class'XComCoop_Util'.static.FormatSeconds(class'XComCoop_Util'.static.Now() - MirrorSendTime) $ " s, client index " $ ClientIndex
		$ Timing,, 'XComCoop');
	if (bMirrorDirty)
	{
		ScheduleMirrorSend();
	}
	else
	{
		// Popups shown while this update was on its way, with no new changes to wait for.
		SendPopups();
	}
	NotifyChanged();
}

/// Host: sends the whole campaign again, a limited number of times.
function Resync()
{
	StopMirroring();
	if (MirrorResyncs >= class'XComCoop_Config'.default.MirrorMaxResyncs)
	{
		Say("Session: giving up on mirroring after " $ MirrorResyncs $ " resends");
		Warnings.AddItem(Repl(strMirrorGaveUp, "%PLAYER", OtherName()));
		bClientLoading = true;
		NotifyChanged();
		return;
	}
	MirrorResyncs++;
	Notices.AddItem(Repl(strMirrorResync, "%PLAYER", OtherName()));
	SendCampaign();
}

/// Client: changes from the host follow; make sure they land on a clean history. Everything of
/// its own goes now, also actions kept for the host (they come back in the host's version).
function HandleMirrorCommand(array<byte> RawParams)
{
	if (bIsHost || SessionState != eCoopState_InCampaign || !bMirrorReady)
	{
		return;
	}
	// Its number first: this game asks for the rest of it if it stops coming (WatchStuckUpdate).
	NoteUpdateComing(RawParams.Length > 0 ? class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams) : -1);
	if (bWatchingTactical)
	{
		// Phase 5: the host's mission. The update lands right after the host's last frame.
		DropOwnWatchStates();
		bReceivingMirror = true;
		// Timed until the frames are in (HandleWatchUpdate), and told to the host with the confirmation.
		MirrorWordMs = DayMs();
		MirrorInBytes = 0;
		MirrorInMaxBytes = 0;
		MirrorInLastMs = -1;
		FrameSyncFirst = 0;
		FrameSyncCount = 0;
		FrameSyncGot = 0;
		bFrameSyncBroken = false;
		if (RawParams.Length > 0)
		{
			// The host's trial (MirrorSend): the frames come one by one, this many, from this index on.
			FrameSyncFirst = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
			FrameSyncCount = RawParams.Length > 0 ? class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams) : 0;
			if (FrameSyncCount <= 0 || FrameSyncFirst != `XCOMHISTORY.GetNumGameStates())
			{
				Say("Session: " $ FrameSyncCount $ " single frames from index " $ FrameSyncFirst $ " cannot follow a history of "
					$ `XCOMHISTORY.GetNumGameStates() $ " frames");
				FrameSyncCount = Max(FrameSyncCount, 1);
				bFrameSyncBroken = true;
				HandleWatchUpdate();
			}
		}
		return;
	}
	if (bLocalMission)
	{
		// Should not come: the host stopped sending when it agreed. Nothing here is dropped.
		Say("Session: WARNING an update from " $ OtherName() $ " came while leading a mission");
		return;
	}
	if (bMissionAsked)
	{
		// Phase 4: the host changed its campaign at the same moment; it refuses the mission (TryAgain).
		CancelLocalMission('TryAgain', false);
	}
	// How the open soldier looks now, with the player's own change still in: the host's version
	// that follows only gets a new figure if it looks different (RefreshOpenScreen).
	NoteDrawnSoldier();
	RollbackLocalChanges(true);
}

/// Client: the host's changes are in XCOMHISTORY now. Show them and confirm.
function HandleReceivePartialHistory(XComGameStateHistory InHistory, X2EventManager EventManager)
{
	local array<byte> Params;
	local string Fp;
	local int Index;

	NoteHeard();
	UpdateArrived();
	if (!bIsHost && bWatchingTactical)
	{
		HandleWatchUpdate();
		return;
	}
	if (bIsHost || SessionState != eCoopState_InCampaign)
	{
		Say("Session: ignored changes in state " $ StateName());
		return;
	}
	Index = `XCOMHISTORY.GetCurrentHistoryIndex();
	`log("Session: update " $ (MirrorReceived + 1) $ " applied, index " $ SyncedIndex $ " -> " $ Index,, 'XComCoop');
	SyncedIndex = Index;
	// The history is the host's again up to here; own states come after it.
	ExaminedUntil = Index;
	MirrorReceived++;
	EnsureGeoscapeListener();
	// Before the redraw: a screen may make a game state of its own when it is drawn again, and that is this
	// game's own change, not a difference from the host's campaign. On 06.12.2026 the hero promotion screen
	// did ("Trigger Opened Hero Promotion Screen", UIArmory_PromotionHero.PopulateData, until the campaign
	// says it has been seen): two frames more than the host's, the host sent the whole campaign again, and
	// the client's player got a loading screen after each promotion from squad select.
	Fp = class'XComCoop_Util'.static.HistoryFingerprint(`XCOMHISTORY);
	// Before the redraw: the update that starts a flight pauses the projects (01.12.2026 the
	// list drawn here showed millions of days for the whole flight).
	HoldPausedProjects();
	RefreshStrategyView(true);

	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Index, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(Fp, Params);
	SendCommand(CMD_MIRROR_ACK, Params);
	NotifyChanged();
}

/// Client timer: throws away own game states. The first time, once the Avenger is up, it
/// also tells the host that mirroring can start.
function MirrorGuard()
{
	local array<byte> Params;
	local string Fp;

	// Also while the host is on a mission: the copy here stays as the host left it.
	if (bIsHost || (SessionState != eCoopState_InCampaign && SessionState != eCoopState_HostAway))
	{
		return;
	}
	if (bLocalMission)
	{
		// Phase 4: the client leads a mission; its campaign is its own until the host takes it over.
		// Phase 5, step 4: once its player has launched, the host is asked to start it for both.
		WatchTogetherLaunch();
		return;
	}
	if (bMissionAsked)
	{
		// Phase 4: everything stays until the host answers (HandleMissionAnswer), or gives up.
		if (class'XComCoop_Util'.static.Now() - MissionAskedAt > class'XComCoop_Config'.default.MissionAskTimeoutSeconds
			|| class'XComCoop_Util'.static.Now() < MissionAskedAt)
		{
			Say("Session: no answer from " $ OtherName() $ " about the mission; it is off");
			CancelLocalMission('Unknown', true);
		}
		return;
	}
	UpdateWatchBanner();
	UpdateSoldierLine();
	RefreshOpenScreen();
	// Phase 5: back from a mission in the host's game, its after action report; or the campaign is lost.
	TryShowAfterAction();
	TryShowLoss();
	// Phase 5, step 6: the host's squad select is shared; the copy here opens when this game stands
	// free, and goes when the session can no longer carry it (the host away, the connection lost).
	if (bSquadSelectShared)
	{
		if (SessionState != eCoopState_InCampaign || !class'XComCoop_Util'.static.IsConnected())
		{
			CloseSquadSelectCopy(false);
		}
		else
		{
			TryOpenSquadSelectCopy();
		}
	}
	UpdateJoinSquadButton();
	if (!bMirrorReady)
	{
		if (!IsStrategyRunning())
		{
			return;
		}
		RollbackLocalChanges();
		bMirrorReady = true;
		Fp = class'XComCoop_Util'.static.HistoryFingerprint(`XCOMHISTORY);
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(Fp, Params);
		SendCommand(CMD_ARRIVED, Params);
		Say("Session: on the Avenger and in sync with the host, index " $ SyncedIndex $ ". fingerprint " $ Fp);
		EnsureGeoscapeListener();
		// Phase 4: what the host could not do of the changes kept while it was away.
		ShowPendingRefusals();
		NotifyChanged();
		return;
	}
	RollbackLocalChanges();
	ResetClientFlightUI();
	SyncFlightUI();
	if (HoldPausedProjects())
	{
		// The lists drawn before still show the pause (the year 9999).
		bScreenRefreshPending = true;
	}
	EnsureGeoscapeListener();
	EnsureHeartbeat();
	// Rooms changed while the Geoscape was open are swapped once the Avenger is back.
	SyncRoomMaps();
	UpdateSoftLock();
	UpdateGeoscapeWaitLine();
}

/// Client: while the host's Avenger flies, the Geoscape here is in flight mode as on the host's:
/// the map's icons hidden (01.12.2026 they stayed). Out of it when the Avenger has landed, or
/// when no update from the host is coming (a mission, a lost connection), so it never sticks.
function SyncFlightUI()
{
	local XComHQPresentationLayer HQPres;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_Skyranger Skyranger;
	local bool bFlying, bSkyrangerFlying;

	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres == none || HQPres.StrategyMap2D == none || HQPres.ScreenStack == none)
	{
		bShowingHostFlight = false;
		return;
	}
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	// The Skyranger as well (06.12.2026): the host's map is in flight mode while it flies to a mission
	// (XComGameState_Skyranger.OnTakeOff).
	if (XComHQ != none && class'XComCoop_Config'.default.bFollowSkyrangerFlight)
	{
		Skyranger = XComGameState_Skyranger(`XCOMHISTORY.GetGameStateForObjectID(XComHQ.SkyrangerRef.ObjectID));
		bSkyrangerFlying = Skyranger != none && Skyranger.IsCurrentlyInFlight();
	}
	bFlying = SessionState == eCoopState_InCampaign && IsWatching() && XComHQ != none && (XComHQ.IsCurrentlyInFlight() || bSkyrangerFlying)
		&& HQPres.ScreenStack.GetCurrentScreen() == HQPres.StrategyMap2D;
	if (bFlying && HQPres.StrategyMap2D.m_eUIState != eSMS_Flight)
	{
		HQPres.StrategyMap2D.SetUIState(eSMS_Flight);
		bShowingHostFlight = true;
		if (bSkyrangerFlying && !XComHQ.IsCurrentlyInFlight())
		{
			// As the host's game does at take-off; from here the camera follows it (FollowFlyingShip).
			bSkyrangerFlightAwaited = false;
			HQPres.UIFocusOnEntity(Skyranger, class'XComCoop_Config'.default.SkyrangerFlightZoom);
			`log("Session: the host's Skyranger flies; the camera follows it",, 'XComCoop');
		}
	}
	else if (!bFlying && bShowingHostFlight)
	{
		bShowingHostFlight = false;
		if (HQPres.StrategyMap2D.m_eUIState == eSMS_Flight)
		{
			HQPres.StrategyMap2D.SetUIState(eSMS_Default);
		}
	}
}

/// Client: the Avenger's projects pause while it flies (XComGameState_HeadquartersProject.
/// PauseProject sets their end to the year 9999), so the HQ's list showed thousands of hours
/// here while the host's Avenger flew (01.12.2026). The host is on the Geoscape then, where the
/// list is hidden. While the host's Avenger flies, the paused projects here show the time they
/// had left when it took off: the newest object of each, in memory only; the host's next version
/// of a project replaces it. Runs before the redraw after each update (HandleReceivePartialHistory)
/// and on the guard timer. True when it held a project it had not held before: the lists drawn
/// since the update still show the pause.
function bool HoldPausedProjects()
{
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_HeadquartersProject Project;
	local X2StrategyGameRulesetDataStructures.TDateTime Done;
	local int Hours, Version, i;
	local bool bNewlyHeld;

	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	if (!IsWatching() || XComHQ == none || !XComHQ.IsCurrentlyInFlight())
	{
		HeldProjectIDs.Length = 0;
		HeldProjectVersions.Length = 0;
		HeldProjectHours.Length = 0;
		return false;
	}
	foreach `XCOMHISTORY.IterateByClassType(class'XComGameState_HeadquartersProject', Project)
	{
		Version = Project.GetParentGameState() != none ? Project.GetParentGameState().HistoryIndex : -1;
		i = HeldProjectIDs.Find(Project.ObjectID);
		if (i != INDEX_NONE && HeldProjectVersions[i] != Version)
		{
			// The host sent a newer version of it.
			HeldProjectIDs.Remove(i, 1);
			HeldProjectVersions.Remove(i, 1);
			HeldProjectHours.Remove(i, 1);
			i = INDEX_NONE;
		}
		if (i == INDEX_NONE)
		{
			if (Project.CompletionDateTime.m_iYear != 9999 || !Project.MakingProgress() || !IsPausedForFlight(Project))
			{
				continue;
			}
			Hours = Project.GetProjectedNumHoursRemaining();
			if (Hours < 0)
			{
				continue;
			}
			HeldProjectIDs.AddItem(Project.ObjectID);
			HeldProjectVersions.AddItem(Version);
			HeldProjectHours.AddItem(Hours);
			bNewlyHeld = true;
		}
		else
		{
			// Held already; the clock here has moved on with the host's since.
			Hours = HeldProjectHours[i];
		}
		Done = `STRATEGYRULES.GameTime;
		class'X2StrategyGameRulesetDataStructures'.static.AddHours(Done, Hours);
		Project.CompletionDateTime = Done;
	}
	if (bNewlyHeld)
	{
		`log("Session: the host's Avenger flies; " $ HeldProjectIDs.Length $ " paused projects show the time they had left",, 'XComCoop');
	}
	return bNewlyHeld;
}

/// The project's newest version comes from the pause at take-off ("Pause All Projects"), not
/// from the player switching research or the like.
static function bool IsPausedForFlight(XComGameState_HeadquartersProject Project)
{
	local XComGameStateContext_ChangeContainer Context;

	if (Project.GetParentGameState() == none)
	{
		return false;
	}
	Context = XComGameStateContext_ChangeContainer(Project.GetParentGameState().GetContext());
	return Context != none && Context.ChangeInfo == "Pause All Projects";
}

/// Client: the Geoscape is in flight mode (map items hidden, Esc ignored) only when this
/// client's own game started a flight; the host's flights are only shown here. The flight's
/// states are undone, so it never lands, and the map stayed in flight mode until the console
/// command "disconnect" (28.11.2026). Back to normal, with the notice that only the host can
/// change the campaign.
function ResetClientFlightUI()
{
	local XComHQPresentationLayer HQPres;
	local float Elapsed;

	// The flight mode for the host's flight is SyncFlightUI's.
	if (!IsWatching() || bShowingHostFlight)
	{
		return;
	}
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres == none || HQPres.StrategyMap2D == none || HQPres.StrategyMap2D.m_eUIState != eSMS_Flight)
	{
		return;
	}
	`log("Session: the client's own flight was undone; the Geoscape leaves flight mode",, 'XComCoop');
	HQPres.StrategyMap2D.SetUIState(eSMS_Default);
	// Phase 3: a flight sent to the host as a request is the host's now; the airship shows its
	// flight (MirrorMovers), and a refusal comes with its reason.
	Elapsed = class'XComCoop_Util'.static.Now() - FlightRequestedAt;
	if (FlightRequestedAt > 0 && Elapsed >= 0 && Elapsed < class'XComCoop_Config'.default.ClientActionHoldSeconds * 2)
	{
		return;
	}
	if (SessionState == eCoopState_HostAway)
	{
		// Phase 4: KeepQueuedChanges has said why (time stands still while the host is away);
		// "only the host can change this" came on top of it (01.12.2026).
		return;
	}
	ShowUndoNotice();
}

/// Client: removes its own game states after the last one that came from the host.
///
/// Phase 3: before that, each new own state is looked at once (ExaminedUntil). An action the
/// host can do goes to it as a request (XComCoop_Requests). On the guard timer, the states of
/// a request stay, so the player sees the change at once instead of it vanishing until the
/// host's version comes: up to PendingUntil, for at most ClientActionHoldSeconds. With bAll
/// (the host's update follows, HandleMirrorCommand) everything goes, and the host's version
/// replaces it. Any other action of the player's is undone with a short notice that only the
/// host can change it.
function int RollbackLocalChanges(optional bool bAll)
{
	local XComGameStateHistory History;
	local XComGameState GameState;
	local CoopRequest Request;
	local int Count, Index, Last, KeepUntil;
	local bool bPlayerAction, bThisAction, bSentRequest, bUndidKept;

	if (!bIsHost && !bAll && (bLocalMission || bMissionAsked))
	{
		// Phase 4: the client leads a mission (or asked to); its own states are the mission's.
		return 0;
	}
	if (!bIsHost && !bAll && SessionState == eCoopState_HostAway && class'XComCoop_Config'.default.bClientActsWhileHostAway)
	{
		// Phase 4: kept, and sent when the client joins again.
		return KeepQueuedChanges();
	}
	History = `XCOMHISTORY;
	Last = History.GetCurrentHistoryIndex();
	if (PendingUntil > Last)
	{
		// The history went back past the kept states (a new campaign, a load): nothing is kept.
		PendingUntil = 0;
	}
	if (ExaminedUntil > Last)
	{
		ExaminedUntil = 0;
	}
	for (Index = Max(SyncedIndex, ExaminedUntil) + 1; Index <= Last; Index++)
	{
		GameState = History.GetGameStateFromHistory(Index);
		if (GameState == none)
		{
			continue;
		}
		// What the client creates by itself, and which objects it changed: tells looking around
		// apart from acting (ClientActionClasses), and shows what each action writes.
		bThisAction = IsPlayerAction(GameState);
		`log("Session: own game state " $ Index $ ": "
			$ (GameState.GetContext() != none ? GameState.GetContext().SummaryString() : "?")
			$ " [" $ ObjectSummary(GameState, SyncedIndex) $ "]" $ (bThisAction ? " player action" : ""),, 'XComCoop');
		bPlayerAction = bPlayerAction || bThisAction;
		// The first rollback only removes what loading the Avenger added (bMirrorReady).
		if (bMirrorReady && SendsRequestsToHost() && class'XComCoop_Requests'.static.Recognize(GameState, SyncedIndex, Request))
		{
			if (!bAll && Request.Kind == 'FlyTo' && class'XComCoop_Config'.default.bClientMayStartMissions
				&& class'XComCoop_Requests'.static.IsMissionSite(Request.ObjectID))
			{
				// Phase 4: the player chose a mission (squad select opens next). Ask the host to lead
				// it, and keep everything meanwhile.
				ExaminedUntil = Last;
				AskForMission(Request.ObjectID);
				return 0;
			}
			SendRequest(Request);
			bSentRequest = true;
		}
	}
	ExaminedUntil = Last;

	KeepUntil = SyncedIndex;
	if (!bAll && class'XComCoop_Config'.default.bClientKeepsSentActions)
	{
		if (bSentRequest)
		{
			// The request and everything its action set off stay until the host's version comes.
			PendingSince = class'XComCoop_Util'.static.Now();
			PendingUntil = Last;
		}
		if (PendingUntil > SyncedIndex)
		{
			if (class'XComCoop_Util'.static.Now() - PendingSince < class'XComCoop_Config'.default.ClientActionHoldSeconds)
			{
				KeepUntil = PendingUntil;
			}
			else
			{
				// The host's version never came: the change did not get into the campaign.
				Say("Session: no answer from " $ OtherName() $ " to the change sent; undoing it here");
				PendingUntil = 0;
				bUndidKept = true;
				ShowActionLostNotice();
			}
		}
	}
	if (bAll || KeepUntil == SyncedIndex)
	{
		PendingUntil = 0;
	}

	Count = Last - KeepUntil;
	if (Count <= 0)
	{
		return 0;
	}
	History.ObliterateGameStatesFromHistory(Count);
	ExaminedUntil = KeepUntil;
	MirrorRolledBack += Count;
	`log("Session: dropped " $ Count $ " own game states, back at index " $ KeepUntil
		$ (KeepUntil > SyncedIndex ? " (keeping the change sent to the host until its version comes)" : ""),, 'XComCoop');
	if (bPlayerAction && bMirrorReady && !bSentRequest)
	{
		ShowUndoNotice();
	}
	// Before the host's update (bAll) nothing is redrawn: the update follows at once and redraws
	// everything, so a kept change does not blink. Otherwise screens only need redrawing when a
	// change of the player's is gone now. Redrawing after every rollback could also loop: a
	// redraw that itself writes a game state is rolled back again.
	if (!bAll)
	{
		RefreshStrategyView(false, !((bPlayerAction && KeepUntil == SyncedIndex) || bUndidKept));
	}
	return Count;
}

/// Client: whether the player's actions go to the host as requests (phase 3) instead of only
/// being undone. Not while the host is on a mission: the connection is closed then.
function bool SendsRequestsToHost()
{
	return !bIsHost && SessionState == eCoopState_InCampaign && !bHostInMission
		&& class'XComCoop_Config'.default.bClientRequestsToHost && class'XComCoop_Util'.static.IsConnected();
}

/// Client: sends one request; the host answers with CMD_REQUEST_RESULT.
function SendRequest(out CoopRequest Request)
{
	local array<byte> Params;

	RequestsSent++;
	Request.Id = RequestsSent;
	LastRequestSentAt = class'XComCoop_Util'.static.Now();
	if (Request.Kind == 'FlyTo' || Request.Kind == 'MakeContact' || Request.Kind == 'BuildOutpost')
	{
		// The client's own flight that follows is undone without the undo notice (ResetClientFlightUI).
		FlightRequestedAt = class'XComCoop_Util'.static.Now();
	}
	if (class'XComCoop_Requests'.static.IsGeoscapeRequest(Request.Kind))
	{
		// For the line while it waits for the host's Geoscape (StartClientGeoscapeWait).
		LastGeoscapeRequestId = Request.Id;
		LastGeoscapeRequestText = class'XComCoop_Requests'.static.DoneText(Request.Kind, class'XComCoop_Requests'.static.Describe(Request));
	}
	class'XComCoop_Requests'.static.Write(Request, Params);
	SendCommand(CMD_REQUEST, Params);
	Say("Session: request " $ Request.Id $ " to " $ OtherName() $ ": " $ Request.Kind $ " "
		$ class'XComCoop_Requests'.static.Describe(Request) $ " (object " $ Request.ObjectID $ ", template " $ Request.TemplateName
		$ "), built on index " $ Request.BaseIndex);
	NotifyChanged();
}

/// Client: the host refused a request, or did it without anything new to send back: the
/// client's own version of the change goes now. New own states are still looked at first, so
/// a request made meanwhile is not lost (it comes back with the host's next update).
function UndoKeptChanges()
{
	PendingUntil = 0;
	if (`XCOMHISTORY.GetCurrentHistoryIndex() <= SyncedIndex)
	{
		return;
	}
	RollbackLocalChanges(true);
	RefreshStrategyView(false);
}

/// Client: the host could not do what the player did, and why. The same reason only once every
/// ClientUndoNoticeSeconds (ShouldShowReason).
function ShowRequestRefused(name Reason)
{
	local XComPresentationLayerBase Pres;

	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres == none || Pres.m_kEventNotices == none || !ShouldShowReason(Reason))
	{
		return;
	}
	Pres.NotifyBanner(strActionLostTitle, class'UIUtilities_Image'.const.EventQueue_Resistance,
		Repl(Repl(strRequestRefused, "%REASON", class'XComCoop_Requests'.static.ReasonText(Reason)), "%PLAYER", OtherName()), "", eUIState_Bad);
}

/// Client: a change kept for the host never came back in the host's version.
function ShowActionLostNotice()
{
	local XComPresentationLayerBase Pres;

	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres == none || Pres.m_kEventNotices == none)
	{
		return;
	}
	Pres.NotifyBanner(strActionLostTitle, class'UIUtilities_Image'.const.EventQueue_Resistance,
		Repl(strActionLostText, "%PLAYER", OtherName()), "", eUIState_Bad);
}

/// The objects in a game state for the log, as class#ID: "new" when the ID did not exist at
/// BaseIndex in this history, "CLASH with <class>" when it was another kind of object there.
/// Shows what an action of the player's writes, for new kinds of requests.
static function string ObjectSummary(XComGameState GameState, int BaseIndex)
{
	local XComGameStateHistory History;
	local XComGameState_BaseObject StateObject, OldObject;
	local string Result;

	History = `XCOMHISTORY;
	foreach GameState.IterateByClassType(class'XComGameState_BaseObject', StateObject)
	{
		if (Result != "")
		{
			Result $= ", ";
		}
		Result $= Repl(string(StateObject.Class.Name), "XComGameState_", "") $ "#" $ StateObject.ObjectID;
		OldObject = History.GetGameStateForObjectID(StateObject.ObjectID, eReturnType_Reference, BaseIndex);
		if (OldObject == none)
		{
			Result $= " new";
		}
		else if (OldObject.Class != StateObject.Class)
		{
			Result $= " CLASH with " $ Repl(string(OldObject.Class.Name), "XComGameState_", "");
		}
	}
	return Result;
}

/// True when the game state changed something only a player action changes (the class list
/// is ClientActionClasses in XComCoop.ini). Entering rooms, popups and the clock change other
/// objects (headquarters flags, objectives, the game time) and stay silent.
static function bool IsPlayerAction(XComGameState GameState)
{
	local XComGameStateContext_ChangeContainer ChangeContext;
	local XComGameState_BaseObject StateObject;
	local name ClassName;

	// Some changes the game makes by itself touch those classes too, for example when the
	// globe opens (ClientAutomaticChanges).
	ChangeContext = XComGameStateContext_ChangeContainer(GameState.GetContext());
	if (ChangeContext != none && class'XComCoop_Config'.default.ClientAutomaticChanges.Find(ChangeContext.ChangeInfo) != INDEX_NONE)
	{
		return false;
	}
	foreach GameState.IterateByClassType(class'XComGameState_BaseObject', StateObject)
	{
		foreach class'XComCoop_Config'.default.ClientActionClasses(ClassName)
		{
			if (StateObject.IsA(ClassName))
			{
				return true;
			}
		}
	}
	return false;
}

/// Client: a banner (bottom left, like "research complete") that only the host can change
/// the campaign in this version. At most once every ClientUndoNoticeSeconds.
function ShowUndoNotice()
{
	local XComPresentationLayerBase Pres;
	local float Elapsed;

	// Now() starts again at 0 on every map, so a negative time counts as long ago.
	Elapsed = class'XComCoop_Util'.static.Now() - LastUndoNotice;
	if (LastUndoNotice > 0 && Elapsed >= 0 && Elapsed < class'XComCoop_Config'.default.ClientUndoNoticeSeconds)
	{
		return;
	}
	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres == none || Pres.m_kEventNotices == none)
	{
		return;
	}
	LastUndoNotice = class'XComCoop_Util'.static.Now();
	Pres.NotifyBanner(strUndoTitle, class'UIUtilities_Image'.const.EventQueue_Resistance,
		Repl(strUndoText, "%PLAYER", OtherName()), "", eUIState_Warning);
}

/// Client: the strategy ruleset keeps its own copy of the clock, and the resource bar only
/// redraws when asked. After an update from the host (bAfterUpdate) the Avenger overview
/// and the room props are redrawn too. The screen the player looks at and the HUD around it
/// follow (RefreshOpenScreen) unless bSkipScreen. Other screens read the history when they open.
function RefreshStrategyView(optional bool bAfterUpdate, optional bool bSkipScreen)
{
	local XComGameState_GameTime TimeState;
	local XComHQPresentationLayer HQPres;
	local XGGeoscape Geoscape;

	if (!class'XComCoop_Util'.static.IsInStrategy())
	{
		return;
	}
	if (bHaveHostClock)
	{
		// The host's running clock is never behind the one in the history.
		ApplyHostClock();
	}
	else
	{
		foreach `XCOMHISTORY.IterateByClassType(class'XComGameState_GameTime', TimeState)
		{
			`STRATEGYRULES.GameTime = TimeState.CurrentTime;
			break;
		}
	}
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres != none && HQPres.m_kAvengerHUD != none)
	{
		HQPres.m_kAvengerHUD.UpdateResources();
	}
	// The screen the player is looking at; also after their own changes were undone.
	if (!bSkipScreen)
	{
		bScreenRefreshPending = true;
		RefreshOpenScreen();
	}
	if (!bAfterUpdate)
	{
		return;
	}
	if (HQPres != none && HQPres.m_kFacilityGrid != none)
	{
		HQPres.m_kFacilityGrid.UpdateData();
	}
	// SyncRoomMaps redraws the room props itself when it swapped a room.
	if (SyncRoomMaps() > 0)
	{
		return;
	}
	Geoscape = GetGeoscape();
	if (Geoscape != none && Geoscape.m_kBase != none)
	{
		Geoscape.m_kBase.UpdateFacilityProps();
	}
}

/// Client: a change of the player's went to the host less than ClientActionHoldSeconds ago, so the
/// host's version of it may not be here yet.
function bool RequestOnItsWay()
{
	local float Elapsed;

	if (LastRequestSentAt <= 0)
	{
		return false;
	}
	// Now() starts again at 0 on every map: negative means another map, long ago.
	Elapsed = class'XComCoop_Util'.static.Now() - LastRequestSentAt;
	return Elapsed >= 0 && Elapsed < class'XComCoop_Config'.default.ClientActionHoldSeconds;
}

/// Client: each Avenger room is a map of its own. The game swaps a room's map only when the
/// Avenger becomes visible and the room is flagged (XGBase.SetAvengerVisibility,
/// UpdateRoomMap). The host clears the flag as soon as it has swapped, so the room usually
/// arrives here with the flag already cleared, and the old map stayed. A room's own screens
/// are part of its map (the Proving Ground's project list is drawn in the room,
/// UIBlueprint_ProvingGrounds), so the client could not start a project there (29.11.2026,
/// after the host's GiveFacility). This swaps each room whose map is not the one the campaign
/// says, the way XGBase.QueueRoomSwap does. Rooms still flagged are left to the game: it swaps
/// them itself, and a second swap would load the same map twice. Returns how many it swapped.
function int SyncRoomMaps()
{
	local XGGeoscape Geoscape;
	local XGBase Base;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_HeadquartersRoom Room;
	local XGBase.QueuedRoomSwapInfo SwapInfo;
	local name Wanted;
	local int i, Swapped;

	if (bIsHost || !bMirrorReady || !class'XComCoop_Config'.default.bClientSyncsRoomMaps)
	{
		return 0;
	}
	if (RequestOnItsWay())
	{
		// The host's update for an earlier change takes this game's own version of the latest one
		// out until the host's next update brings it, so the room went back to its old map and came
		// again (02.12.2026). Rooms wait until the host's version is likely here.
		return 0;
	}
	Geoscape = GetGeoscape();
	if (Geoscape == none || Geoscape.m_kBase == none)
	{
		return 0;
	}
	Base = Geoscape.m_kBase;
	// As in the game: a room map streams in visible, so only while the rooms are shown.
	if (!Base.AvengerRoomsVisible)
	{
		return 0;
	}
	XComHQ = XComGameState_HeadquartersXCom(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_HeadquartersXCom', true));
	if (XComHQ == none)
	{
		return 0;
	}
	for (i = 0; i < XComHQ.Rooms.Length && i < Base.m_arrLvlStreaming.Length; i++)
	{
		Room = XComHQ.GetRoom(i);
		if (Room == none || Room.UpdateRoomMap || Base.m_arrLvlStreaming[i] == none)
		{
			continue;
		}
		Wanted = name(class'XGBase'.static.GetMapname(Room));
		if (RoomMapsSwappedTo.Length <= i)
		{
			RoomMapsSwappedTo.Length = i + 1;
		}
		if (Base.m_arrLvlStreaming[i].PackageName == Wanted)
		{
			RoomMapsSwappedTo[i] = '';
			continue;
		}
		if (RoomMapsSwappedTo[i] == Wanted)
		{
			continue;
		}
		RoomMapsSwappedTo[i] = Wanted;
		`log("Session: room " $ i $ " shows " $ Base.m_arrLvlStreaming[i].PackageName $ " but the campaign says "
			$ Wanted $ "; swapping it",, 'XComCoop');
		// XGBase.OnRoomLevelLoaded removes the old map once the new one is in.
		SwapInfo.RoomIndex = i;
		SwapInfo.RoomOffset = class'XGBase'.static.GetRoomLocation(Base, i);
		SwapInfo.RoomToRemove = string(Base.m_arrLvlStreaming[i].PackageName);
		SwapInfo.RoomBeingAdded = Wanted;
		Base.m_queuedRoomSwaps.AddItem(SwapInfo);
		Base.StreamInRoom(i, true);
		Swapped++;
	}
	if (Swapped > 0)
	{
		Base.UpdateFacilityProps();
	}
	return Swapped;
}

/// Host timer: sends the Geoscape clock and how fast it runs, when either changed.
function MirrorClock()
{
	local XGGeoscape Geoscape;
	local array<byte> Params;
	local int Second, Scale;

	if (!bIsHost || SessionState != eCoopState_InCampaign || bClientLoading || !class'XComCoop_Util'.static.IsConnected())
	{
		return;
	}
	// The screen redraw after a request of the client's, if it had to wait (RefreshHostView).
	if (bScreenRefreshPending)
	{
		RefreshOpenScreen();
	}
	EnsureHeartbeat();
	UpdateSoftLock();
	WatchGeoscapeWait();
	UpdateClientMissionButton();
	WatchStoryFilms();
	Geoscape = GetGeoscape();
	if (Geoscape == none)
	{
		return;
	}
	Second = int(Geoscape.m_kDateTime.m_fTime);
	Scale = int(Geoscape.m_fTimeScale);
	if (Geoscape.m_kDateTime.m_iYear == ClockYear && Geoscape.m_kDateTime.m_iMonth == ClockMonth
		&& Geoscape.m_kDateTime.m_iDay == ClockDay && Second == ClockSecond && Scale == ClockScale)
	{
		return;
	}
	ClockYear = Geoscape.m_kDateTime.m_iYear;
	ClockMonth = Geoscape.m_kDateTime.m_iMonth;
	ClockDay = Geoscape.m_kDateTime.m_iDay;
	ClockSecond = Second;
	ClockScale = Scale;
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(ClockYear, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(ClockMonth, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(ClockDay, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(ClockSecond, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(ClockScale, Params);
	SendCommand(CMD_CLOCK, Params);
}

// --- The campaign's story films on the Avenger -----------------------------------------------------
//
// The game plays its story films (the scene when a key research is done, and so on) from the
// campaign's objectives, when something happens in the host's game. Nothing happens by itself in the
// client's game, so the client never saw them: on 05.12.2026 the client's player missed the scene
// that follows the Alien Biotech research. The game queues every such moment in its narrative
// manager; the host looks there (MirrorClock, twice a second) and tells the client which film has
// started, and the client's game plays the same one (the game's own UINarrative, which writes nothing
// to the campaign). Only films: the modal scenes and the videos. Voices and comm-link lines are left
// alone; the client's game plays its own ambient ones.

/// Host: tells the client when a story film starts here.
function WatchStoryFilms()
{
	local XComPresentationLayerBase Pres;
	local UINarrativeMgr Mgr;
	local XComNarrativeMoment Moment;
	local array<byte> Params;
	local string Path;

	if (!bIsHost || !class'XComCoop_Config'.default.bClientGetsStoryFilms || !class'XComCoop_Util'.static.IsInStrategy())
	{
		return;
	}
	Pres = class'XComCoop_Util'.static.GetPres();
	Mgr = Pres != none ? Pres.m_kNarrativeUIMgr : none;
	if (Mgr == none)
	{
		return;
	}
	if (Mgr.m_arrConversations.Length > 0)
	{
		Moment = Mgr.m_arrConversations[0].NarrativeMoment;
	}
	else if (Mgr.PendingConversations.Length > 0)
	{
		Moment = Mgr.PendingConversations[0].NarrativeMoment;
	}
	if (Moment == none)
	{
		// Nothing plays: the same film may be told again when it next starts.
		LastFilmPath = "";
		return;
	}
	if (Moment.eType != eNarrMoment_Tentpole && Moment.eType != eNarrMoment_Bink && Moment.eType != eNarrMoment_MatineeModal)
	{
		return;
	}
	Path = PathName(Moment);
	if (Path == LastFilmPath)
	{
		return;
	}
	LastFilmPath = Path;
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(Path, Params);
	SendCommand(CMD_FILM, Params);
	Say("Session: the story film " $ Path $ " plays here; told " $ OtherName());
}

/// Client: a story film has started in the host's game. Played here too, on the Avenger; not in a
/// mission, and not while this game leads a mission of its own. Phase 5: in the host's mission, the films
/// that played there before this game came in (bMissed, SendMissedFilms).
function HandleFilm(array<byte> RawParams)
{
	local XComPresentationLayerBase Pres;
	local XComNarrativeMoment Moment;
	local string Path;
	local bool bMissed;

	if (bIsHost || RawParams.Length == 0 || !class'XComCoop_Config'.default.bClientGetsStoryFilms)
	{
		return;
	}
	Path = class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams);
	if (RawParams.Length > 0)
	{
		bMissed = class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	}
	Pres = class'XComCoop_Util'.static.GetPres();
	if (bMissed)
	{
		Moment = (bWatchingTactical && Pres != none && class'XComCoop_Util'.static.IsInTactical())
			? XComNarrativeMoment(DynamicLoadObject(Path, class'XComNarrativeMoment')) : none;
		if (Moment == none || Moment.eType != eNarrMoment_Bink)
		{
			Say("Session: " $ OtherName() $ " sent the film " $ Path $ " that played before this game came in; not shown here");
			return;
		}
		Say("Session: the film " $ Path $ " played in " $ OtherName() $ "'s game before this game came in; playing it now");
		Pres.UINarrative(Moment);
		return;
	}
	if (SessionState != eCoopState_InCampaign || bLocalMission || Pres == none || !IsStrategyRunning())
	{
		Say("Session: " $ OtherName() $ " plays the story film " $ Path $ "; not shown here (state " $ StateName() $ ")");
		return;
	}
	Moment = XComNarrativeMoment(DynamicLoadObject(Path, class'XComNarrativeMoment'));
	if (Moment == none)
	{
		Say("Session: " $ OtherName() $ " plays the story film " $ Path $ ", which was not found here");
		return;
	}
	Say("Session: " $ OtherName() $ " plays the story film " $ Path $ "; playing it here too");
	Pres.UINarrative(Moment);
}

// --- Phase 5: what is said in a mission --------------------------------------------------------------
//
// Most of what is said in a mission comes with the frames: the game builds it into what a frame shows
// (X2Action_PlayNarrative), and the client's game says it when it shows that frame. Not all of it: on
// 06.12.2026 the client's player did not hear what Central said after the mission's terminal was
// hacked, while other lines played at the same time in both games. Why that one did not come is not
// known (read from the code, not seen): the mission's own lines are found by name in the client's copy
// of the mission's script (XComGameStateContext_Kismet.FindSequenceOp), and the lines the game picks
// for an event are kept in a game state as references to the line and its template
// (XComGameState_NarrativeManager.PendingNarrativeMoments), which may not survive the trip.
//
// So the host tells the client every voice line that starts in its game (ForwardMissionVoices), and the
// client says it once it has shown as far as the host was then (PlayHostVoices), unless its own game
// said the same narrative moment meanwhile or shortly before (MissionVoiceDedupeSeconds). The same line
// as the host's when the game knows it. Only voices and comm-link lines: films and modal scenes come
// with the frames, and the soldiers' remarks are the game's own on each side.
//
// Not yet seen running (built 06.12.2026).

/// Host, a few times a second in a shared mission (TacticalFrame).
function ForwardMissionVoices()
{
	local XComPresentationLayerBase Pres;
	local UINarrativeMgr Mgr;
	local array<XComNarrativeMoment> Moments;
	local array<string> Keys, Lines;
	local array<byte> Params;
	local int i;

	if (!bIsHost || !bTacticalHosting || !class'XComCoop_Config'.default.bClientGetsMissionVoices)
	{
		return;
	}
	Pres = class'XComCoop_Util'.static.GetPres();
	Mgr = Pres != none ? Pres.m_kNarrativeUIMgr : none;
	if (Mgr == none)
	{
		return;
	}
	ReadVoices(Mgr, Moments, Lines, Keys);
	for (i = 0; i < Keys.Length; i++)
	{
		if (HostVoiceKeys.Find(Keys[i]) != INDEX_NONE || !IsPlainVoice(Moments[i]) || !ClientPresent())
		{
			continue;
		}
		Params.Length = 0;
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(PathName(Moments[i]), Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(Lines[i], Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(`XCOMHISTORY.GetNumGameStates() - 1, Params);
		SendCommand(CMD_VOICE, Params);
		`log("Session: the voice line " $ Keys[i] $ " started here; told " $ OtherName(),, 'XComCoop');
	}
	HostVoiceKeys = Keys;
}

/// Both: the voice lines in the game's narrative manager now (loading, playing or queued): their
/// narrative moments, their lines, and a key for each ("path:line").
static function ReadVoices(UINarrativeMgr Mgr, out array<XComNarrativeMoment> Moments, out array<string> Lines, out array<string> Keys)
{
	local int i;

	Moments.Length = 0;
	Lines.Length = 0;
	Keys.Length = 0;
	for (i = 0; i < Mgr.PendingConversations.Length; i++)
	{
		AddVoice(Mgr.PendingConversations[i].NarrativeMoment, Mgr.PendingConversations[i].CueName, Moments, Lines, Keys);
	}
	for (i = 0; i < Mgr.m_arrConversations.Length; i++)
	{
		AddVoice(Mgr.m_arrConversations[i].NarrativeMoment, Mgr.m_arrConversations[i].CueName, Moments, Lines, Keys);
	}
	for (i = 0; i < Mgr.m_arrVOOnlyConversations.Length; i++)
	{
		AddVoice(Mgr.m_arrVOOnlyConversations[i].NarrativeMoment, Mgr.m_arrVOOnlyConversations[i].CueName, Moments, Lines, Keys);
	}
}

static function AddVoice(XComNarrativeMoment Moment, name Cue, out array<XComNarrativeMoment> Moments, out array<string> Lines,
	out array<string> Keys)
{
	local string Line, Key;

	if (Moment == none)
	{
		return;
	}
	// string('') is "None" (CLAUDE.md).
	Line = Cue == '' ? "" : string(Cue);
	Key = PathName(Moment) $ ":" $ Line;
	if (Keys.Find(Key) != INDEX_NONE)
	{
		return;
	}
	Moments.AddItem(Moment);
	Lines.AddItem(Line);
	Keys.AddItem(Key);
}

/// A voice or a comm-link line: not a film, a modal scene, a screen or a soldier's remark.
static function bool IsPlainVoice(XComNarrativeMoment Moment)
{
	return Moment != none && (Moment.eType == eNarrMoment_CommLink || Moment.eType == eNarrMoment_VoiceOnly
		|| Moment.eType == eNarrMoment_VoiceOnlyMissionStream);
}

/// Client: a voice line started in the host's game. It waits in HostVoices (PlayHostVoices).
function HandleVoice(array<byte> RawParams)
{
	local CoopVoice Voice;

	if (bIsHost || !bWatchingTactical || !class'XComCoop_Config'.default.bClientGetsMissionVoices)
	{
		return;
	}
	Voice.Path = class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams);
	Voice.Line = class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams);
	Voice.Index = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	Voice.ReceivedAt = class'XComCoop_Util'.static.Now();
	if (Voice.Line == "None")
	{
		Voice.Line = "";
	}
	if (Voice.Path == "")
	{
		return;
	}
	if (HostVoices.Length >= MAX_POPUPS)
	{
		HostVoices.Remove(0, 1);
	}
	HostVoices.AddItem(Voice);
}

/// Client, a few times a second in a mission: notes what its own game says, and says the host's lines
/// that it has not said itself, once it has shown as far as the host was when they started there and
/// nothing is being shown (at most MissionVoiceMaxWaitSeconds after they came).
function PlayHostVoices()
{
	local XComPresentationLayerBase Pres;
	local UINarrativeMgr Mgr;
	local XComCoop_WatchReplayMgr ReplayMgr;
	local array<XComNarrativeMoment> Moments;
	local array<string> Keys, Lines;
	local float Time, Since;
	local int i, j;
	local bool bSaid;

	if (bIsHost || !bWatchingTactical)
	{
		HostVoices.Length = 0;
		return;
	}
	Pres = class'XComCoop_Util'.static.GetPres();
	Mgr = Pres != none ? Pres.m_kNarrativeUIMgr : none;
	if (Mgr == none)
	{
		return;
	}
	Time = class'XComCoop_Util'.static.Now();
	ReadVoices(Mgr, Moments, Lines, Keys);
	for (i = 0; i < Keys.Length; i++)
	{
		if (OwnVoiceKeys.Find(Keys[i]) == INDEX_NONE)
		{
			OwnVoicePaths.AddItem(PathName(Moments[i]));
			OwnVoiceTimes.AddItem(Time);
		}
	}
	OwnVoiceKeys = Keys;
	for (i = OwnVoiceTimes.Length - 1; i >= 0; i--)
	{
		// Long ago, or from before Now() started again (it does on every map).
		if (Time - OwnVoiceTimes[i] > 2 * class'XComCoop_Config'.default.MissionVoiceDedupeSeconds || Time < OwnVoiceTimes[i])
		{
			OwnVoicePaths.Remove(i, 1);
			OwnVoiceTimes.Remove(i, 1);
		}
	}
	ReplayMgr = GetWatchReplayMgr();
	i = 0;
	while (i < HostVoices.Length)
	{
		Since = Time - HostVoices[i].ReceivedAt;
		bSaid = false;
		for (j = 0; j < OwnVoicePaths.Length; j++)
		{
			if (OwnVoicePaths[j] == HostVoices[i].Path
				&& OwnVoiceTimes[j] >= HostVoices[i].ReceivedAt - class'XComCoop_Config'.default.MissionVoiceDedupeSeconds)
			{
				bSaid = true;
				break;
			}
		}
		if (bSaid || Since < 0)
		{
			`log("Session: " $ OtherName() $ "'s voice line " $ HostVoices[i].Path $ (bSaid ? " was said here too" : " is from another map"),, 'XComCoop');
			HostVoices.Remove(i, 1);
			continue;
		}
		if (Since < class'XComCoop_Config'.default.MissionVoiceMaxWaitSeconds
			&& (Since < class'XComCoop_Config'.default.MissionVoiceGraceSeconds || ReplayMgr == none
				|| ReplayMgr.CurrentHistoryFrame < HostVoices[i].Index || class'XComGameStateVisualizationMgr'.static.VisualizerBusy()))
		{
			i++;
			continue;
		}
		SayHostVoice(Pres, Mgr, HostVoices[i]);
		HostVoices.Remove(i, 1);
	}
}

/// Client (PlayHostVoices): says a line of the host's here, with the game's own narrative manager.
function SayHostVoice(XComPresentationLayerBase Pres, UINarrativeMgr Mgr, CoopVoice Voice)
{
	local XComNarrativeMoment Moment;

	Moment = XComNarrativeMoment(DynamicLoadObject(Voice.Path, class'XComNarrativeMoment'));
	if (Moment == none)
	{
		Say("Session: " $ OtherName() $ "'s voice line " $ Voice.Path $ " was not found here");
		return;
	}
	Say("Session: " $ OtherName() $ "'s game said " $ Voice.Path $ (Voice.Line != "" ? " (" $ Voice.Line $ ")" : "")
		$ ", and this one did not; saying it here");
	if (Voice.Line != "")
	{
		Mgr.AddConversation(name(Voice.Line), none, none, Moment, none, vect(0, 0, 0), false, 0.5);
		Pres.CheckNarrative();
	}
	else
	{
		Pres.UINarrative(Moment);
	}
}

/// Client: the host's clock moved, or runs at another speed.
function HandleClock(array<byte> RawParams)
{
	if (bIsHost || SessionState != eCoopState_InCampaign)
	{
		return;
	}
	ClockYear = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	ClockMonth = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	ClockDay = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	ClockSecond = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	ClockScale = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	ClockReceivedAt = class'XComCoop_Util'.static.Now();
	bHaveHostClock = true;
	ApplyHostClock();
}

/// Client: shows the host's clock (Geoscape, strategy rules, day and night on the globe).
/// Only what is on screen changes; the history is left alone.
///
/// The host sends its clock every MirrorClockSeconds while time runs. In between, the clock
/// here runs on at the host's speed (FrameTick), at most ClientClockLeadSeconds past the last
/// one, so countdowns tick smoothly instead of in steps. While time runs the shown time never
/// steps back: a clock from the host that is a little behind waits for it. When the host
/// stops time, the shown time takes the host's exact time.
function ApplyHostClock()
{
	local XComHeadquartersGame HQGame;
	local XGGeoscape Geoscape;
	local X2StrategyGameRulesetDataStructures.TDateTime Target;
	local float Elapsed;

	HQGame = XComHeadquartersGame(class'WorldInfo'.static.GetWorldInfo().Game);
	Geoscape = GetGeoscape();
	if (HQGame == none || Geoscape == none)
	{
		return;
	}
	Target.m_iYear = ClockYear;
	Target.m_iMonth = ClockMonth;
	Target.m_iDay = ClockDay;
	Target.m_fTime = ClockSecond;
	if (ClockScale > 0)
	{
		Elapsed = FClamp(class'XComCoop_Util'.static.Now() - ClockReceivedAt, 0.0, class'XComCoop_Config'.default.ClientClockLeadSeconds);
		class'X2StrategyGameRulesetDataStructures'.static.AddTime(Target, Elapsed * ClockScale);
		if (ShownClock.m_iYear > 0
			&& class'X2StrategyGameRulesetDataStructures'.static.LessThan(Target, ShownClock)
			&& class'X2StrategyGameRulesetDataStructures'.static.DifferenceInHours(ShownClock, Target) < 24)
		{
			return;
		}
	}
	ShownClock = Target;
	Geoscape.m_kDateTime = ShownClock;
	`STRATEGYRULES.GameTime = ShownClock;
	if (HQGame.GetEarth() != none)
	{
		HQGame.GetEarth().SetTime(ShownClock);
	}
}

/// Client timer: time only runs on the host. The Geoscape's own tick is held still by
/// X2EventListener_XComCoop, whatever the speed says; this keeps the speed at PAUSED as well, so the
/// Geoscape's buttons and checks (IsPaused, IsScanning) say that time stands still. Except while the
/// host scans (phase 5, 06.12.2026): then the speed here is the scanning speed, so the game shows what
/// it shows during a scan (the radar in the scan button where the Avenger is, UIStrategyMapItem_*.
/// UpdateFromGeoscapeEntity; the button that stops it), and the scan's sound plays when it starts
/// (UIStrategyMap.ToggleScan). The client's player had neither. Time still only runs on the host.
function FreezeClientTime()
{
	local XComHQPresentationLayer HQPres;
	local XGGeoscape Geoscape;
	local CoopRequest Request;
	local float Shown;
	local bool bScanPressed, bStopPressed, bHostScans;

	if (bIsHost || (SessionState != eCoopState_InCampaign && SessionState != eCoopState_HostAway) || bLocalMission)
	{
		// Phase 4: while the client leads a mission, time runs here (the Skyranger's flight).
		bShowingHostScan = false;
		return;
	}
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	Geoscape = GetGeoscape();
	Shown = bShowingHostScan ? class'XGGeoscape'.const.TWELVE_HOURS : class'XGGeoscape'.const.PAUSED;
	if (Geoscape != none && Geoscape.m_fTimeScale != Shown)
	{
		if (bShowingHostScan)
		{
			// The button reads STOP here while the host scans. It, and the game's own stop for a popup or
			// the end of an interaction, sets the normal speed (UIStrategyMap.ToggleScan). A pause (a
			// screen over the map, XGGeoscape.Pause) is not a press.
			bStopPressed = Geoscape.m_fTimeScale == class'XGGeoscape'.const.ONE_MINUTE;
		}
		else
		{
			// Scanning is the one speed only the player's scan button sets here.
			bScanPressed = Geoscape.IsScanning();
		}
		Geoscape.m_fTimeScale = Shown;
		if (bScanPressed || bStopPressed)
		{
			`log("Session: the client pressed " $ (bStopPressed ? "stop scanning" : "scan") $ "; only the host runs time",, 'XComCoop');
			// The button's own sound for a scan has played; not again when the host's scan comes back.
			bScanSoundPlayed = bScanPressed;
			if (HQPres != none && HQPres.StrategyMap2D != none)
			{
				// The scan button shows the host's state again.
				HQPres.StrategyMap2D.UpdateButtonHelp();
			}
			// Phase 3: the host starts the scan if its Geoscape is open, and its clock comes back
			// here. A press while the host's clock runs at scanning speed is the press that stops it;
			// that does nothing when the host has stopped already (XComCoop_Requests.StopScan).
			if (bMirrorReady && SendsRequestsToHost() && class'XComCoop_Requests'.static.ScanRequest(SyncedIndex, Request))
			{
				Request.bFlag = bStopPressed || (bHaveHostClock && ClockScale == class'XGGeoscape'.const.TWELVE_HOURS);
				SendRequest(Request);
			}
			else
			{
				ShowUndoNotice();
			}
		}
	}
	bHostScans = class'XComCoop_Config'.default.bClientShowsHostScan && SessionState == eCoopState_InCampaign && bHaveHostClock
		&& ClockScale == class'XGGeoscape'.const.TWELVE_HOURS;
	if (Geoscape != none && bHostScans != bShowingHostScan)
	{
		bShowingHostScan = bHostScans;
		Geoscape.m_fTimeScale = bHostScans ? class'XGGeoscape'.const.TWELVE_HOURS : class'XGGeoscape'.const.PAUSED;
		if (bHostScans && !bScanSoundPlayed && HQPres != none && HQPres.StrategyMap2D != none
			&& HQPres.ScreenStack.GetCurrentScreen() == HQPres.StrategyMap2D)
		{
			`XSTRATEGYSOUNDMGR.PlaySoundEvent("Geoscape_TimeForwardScan");
		}
		bScanSoundPlayed = false;
		if (HQPres != none && HQPres.StrategyMap2D != none)
		{
			HQPres.StrategyMap2D.UpdateButtonHelp();
		}
		`log("Session: " $ OtherName() $ (bHostScans ? " scans; the Geoscape here shows it" : " stopped scanning"),, 'XComCoop');
	}
	// Entering the Geoscape updates the game board a moment later, outside the Geoscape's tick
	// (XComStrategyMap.EnterStrategyMap), which could start reveals and popups here. Only the
	// host does that.
	if (HQPres != none && HQPres.m_kXComStrategyMap != none && HQPres.m_kXComStrategyMap.IsTimerActive('UpdateStrategyMap'))
	{
		HQPres.m_kXComStrategyMap.ClearTimer('UpdateStrategyMap');
		`log("Session: skipped the client's own game board update on entering the Geoscape",, 'XComCoop');
	}
	// The same fast timer shows the host's popups as soon as the game allows.
	ShowPendingPopups();
}

/// Every frame (XComCoop_Timers.Tick). Client, watching: the clock and the airships move on
/// smoothly between the host's updates.
function FrameTick(float DeltaTime)
{
	GuardNetworkErrors();
	HoldBackgroundScan();
	HoldBackgroundFlight(DeltaTime);
	WatchMapWait();
	// Phase 5: in a mission, on both sides (the shared turn, the host's queue of orders, the panel).
	TacticalFrame(DeltaTime);
	// Phase 4: while the client leads a mission its own clock and airships run; the host's last
	// clock and positions would pull them back.
	if (bIsHost || (SessionState != eCoopState_InCampaign && SessionState != eCoopState_HostAway) || bLocalMission
		|| !class'XComCoop_Util'.static.IsInStrategy())
	{
		return;
	}
	if (bHaveHostClock && ClockScale > 0)
	{
		ApplyHostClock();
	}
	UpdateMovers(DeltaTime);
}

/// The game sends the player to the main menu when a network connection fails or the other
/// side closes it (XComGameViewportClient.SetProgressMessage, then XComPlayerController.
/// NotifyConnectionError, which "returns to the MP main menu"). That is meant for the game's own
/// multiplayer. The co-op connection closes on purpose when the host goes on a mission, and the
/// session handles a lost connection itself (HandleConnectionClosed); the client was thrown out
/// of the campaign at the host's mission start (28.11.2026). So while the client loads or
/// watches the host's campaign, the local player ignores those messages
/// (PlayerController.bIgnoreNetworkMessages). Every map has a new player controller, so this runs
/// every frame. Connecting keeps the game's own handling: a failed attempt returns to the main
/// menu, where the lobby says why (OnShellLoaded).
function GuardNetworkErrors()
{
	local PlayerController PC;
	local bool bIgnore;

	// Phase 4: also while the client is on its own mission and while it hands the results over.
	// Its campaign then holds the mission's results; a failed attempt must not cost it the Avenger.
	bIgnore = !bIsHost && (SessionState == eCoopState_LoadingCampaign || SessionState == eCoopState_InCampaign
		|| SessionState == eCoopState_HostAway || SessionState == eCoopState_ClientAway || bReturningFromMission);
	if (!bIgnore && !bIgnoringNetworkErrors)
	{
		// Nothing of ours to undo: the game's own multiplayer keeps its setting.
		return;
	}
	PC = class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController();
	if (PC == none)
	{
		return;
	}
	if (PC.bIgnoreNetworkMessages != bIgnore)
	{
		PC.bIgnoreNetworkMessages = bIgnore;
		`log("Session: " $ (bIgnore ? "ignoring" : "no longer ignoring") $ " the game's network error messages",, 'XComCoop');
	}
	bIgnoringNetworkErrors = bIgnore;
}

/// Host timer: sends the position of everything that flies, and one last position for
/// whatever stopped flying since the last send.
function MirrorMovers()
{
	local XComGameState_Airship Ship;
	local array<int> NowInFlight;
	local int i;

	// Phase 5: not in a mission the client watches; the airships are the Geoscape's.
	if (!bIsHost || SessionState != eCoopState_InCampaign || bClientLoading || !class'XComCoop_Util'.static.IsConnected()
		|| !class'XComCoop_Util'.static.IsInStrategy())
	{
		return;
	}
	foreach `XCOMHISTORY.IterateByClassType(class'XComGameState_Airship', Ship)
	{
		if (Ship.IsCurrentlyInFlight())
		{
			NowInFlight.AddItem(Ship.ObjectID);
			SendMove(Ship);
		}
	}
	for (i = 0; i < MoversInFlight.Length; i++)
	{
		if (NowInFlight.Find(MoversInFlight[i]) == INDEX_NONE)
		{
			Ship = XComGameState_Airship(`XCOMHISTORY.GetGameStateForObjectID(MoversInFlight[i]));
			if (Ship != none)
			{
				SendMove(Ship);
			}
		}
	}
	MoversInFlight = NowInFlight;
}

function SendMove(XComGameState_Airship Ship)
{
	local array<byte> Params;

	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Ship.ObjectID, Params);
	// The host's own clock, so the client can space the positions as they were sent.
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(int(class'XComCoop_Util'.static.Now() * 1000.0), Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(int(Ship.Location.X * MOVE_SCALE), Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(int(Ship.Location.Y * MOVE_SCALE), Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(int(Ship.Location.Z * MOVE_SCALE), Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Ship.Rotation.Pitch, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Ship.Rotation.Yaw, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Ship.Rotation.Roll, Params);
	SendCommand(CMD_MOVE, Params);
}

/// Client: a new position for an airship. It joins the ship's track; UpdateMovers shows it.
function HandleMove(array<byte> RawParams)
{
	local CoopMoverSample Sample;
	local CoopMoverTrack Track;
	local int ObjectID, i;

	if (bIsHost || SessionState != eCoopState_InCampaign)
	{
		return;
	}
	ObjectID = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	Sample.HostTime = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams) / 1000.0;
	Sample.Location.X = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams) / MOVE_SCALE;
	Sample.Location.Y = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams) / MOVE_SCALE;
	Sample.Location.Z = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams) / MOVE_SCALE;
	Sample.Rotation.Pitch = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	Sample.Rotation.Yaw = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	Sample.Rotation.Roll = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);

	// The host's clock starts again on every map, so a time far behind means start over.
	if (bMoverPlayback && Sample.HostTime < MoverNewestHostTime - class'XComCoop_Config'.default.MoverIdleSeconds)
	{
		MoverTracks.Length = 0;
		bMoverPlayback = false;
		MoverNewestHostTime = 0;
	}

	for (i = 0; i < MoverTracks.Length; i++)
	{
		if (MoverTracks[i].ObjectID == ObjectID)
		{
			break;
		}
	}
	if (i == MoverTracks.Length)
	{
		Track.ObjectID = ObjectID;
		MoverTracks.AddItem(Track);
	}
	Track = MoverTracks[i];
	if (Track.Samples.Length > 0 && Sample.HostTime <= Track.Samples[Track.Samples.Length - 1].HostTime)
	{
		// Repeated or out of order.
		return;
	}
	Track.Samples.AddItem(Sample);
	if (Track.Samples.Length > MAX_MOVER_SAMPLES)
	{
		Track.Samples.Remove(0, Track.Samples.Length - MAX_MOVER_SAMPLES);
	}
	Track.LastReceivedAt = class'XComCoop_Util'.static.Now();
	MoverTracks[i] = Track;

	MoverNewestHostTime = FMax(MoverNewestHostTime, Sample.HostTime);
	if (!bMoverPlayback)
	{
		MoverPlaybackTime = Sample.HostTime - class'XComCoop_Config'.default.MoverInterpDelaySeconds;
		bMoverPlayback = true;
	}
}

/// Client, every frame: shows each airship where the host had it MoverInterpDelaySeconds
/// ago, between the two positions around that time. Positions arrive unevenly over the
/// network; this little delay hides it, so the ship and the camera glide instead of jerk.
/// The playback clock runs with real time and is steered gently to stay that far behind
/// the newest position (MoverCatchUpRate), or jumps when it is far off.
function UpdateMovers(float DeltaTime)
{
	local XComGameState_Airship Ship;
	local CoopMoverTrack Track;
	local float Target, Error, Alpha;
	local int i, j, Last;

	if (!bMoverPlayback)
	{
		return;
	}
	MoverPlaybackTime += DeltaTime;
	Target = MoverNewestHostTime - class'XComCoop_Config'.default.MoverInterpDelaySeconds;
	Error = Target - MoverPlaybackTime;
	if (Abs(Error) > class'XComCoop_Config'.default.MoverIdleSeconds)
	{
		MoverPlaybackTime = Target;
	}
	else
	{
		MoverPlaybackTime += Error * FMin(1.0, DeltaTime * class'XComCoop_Config'.default.MoverCatchUpRate);
	}

	for (i = MoverTracks.Length - 1; i >= 0; i--)
	{
		Track = MoverTracks[i];
		Ship = XComGameState_Airship(`XCOMHISTORY.GetGameStateForObjectID(Track.ObjectID));
		if (Ship == none || Track.Samples.Length == 0)
		{
			MoverTracks.Remove(i, 1);
			continue;
		}
		Last = Track.Samples.Length - 1;
		// The newest position at or before the playback time.
		j = Last;
		while (j > 0 && Track.Samples[j].HostTime > MoverPlaybackTime)
		{
			j--;
		}
		if (j < Last && Track.Samples[j].HostTime <= MoverPlaybackTime)
		{
			Alpha = (MoverPlaybackTime - Track.Samples[j].HostTime) / (Track.Samples[j + 1].HostTime - Track.Samples[j].HostTime);
			Ship.Location = VLerp(Track.Samples[j].Location, Track.Samples[j + 1].Location, Alpha);
			Ship.Rotation = RLerp(Track.Samples[j].Rotation, Track.Samples[j + 1].Rotation, Alpha, true);
			if (j > 0)
			{
				// Older positions are not needed any more.
				Track.Samples.Remove(0, j);
				MoverTracks[i] = Track;
			}
			continue;
		}
		if (Track.Samples[j].HostTime > MoverPlaybackTime)
		{
			// Before the first position: wait there.
			Ship.Location = Track.Samples[0].Location;
			Ship.Rotation = Track.Samples[0].Rotation;
			continue;
		}
		// Past the last position: stay there. Nothing new for a while means the flight is over.
		Ship.Location = Track.Samples[Last].Location;
		Ship.Rotation = Track.Samples[Last].Rotation;
		if (class'XComCoop_Util'.static.Now() - Track.LastReceivedAt > class'XComCoop_Config'.default.MoverIdleSeconds)
		{
			MoverTracks.Remove(i, 1);
		}
	}
	if (MoverTracks.Length == 0)
	{
		bMoverPlayback = false;
	}
	FollowFlyingShip();
}

/// Client: lets the camera follow a flying Avenger or Skyranger, as XGGeoscape.UpdateUI
/// does on the host.
function FollowFlyingShip()
{
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_Skyranger Skyranger;
	local XComHeadquartersGame HQGame;
	local Vector2D Delta, View;

	HQGame = XComHeadquartersGame(class'WorldInfo'.static.GetWorldInfo().Game);
	if (HQGame == none || HQGame.GetEarth() == none)
	{
		return;
	}
	XComHQ = XComGameState_HeadquartersXCom(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_HeadquartersXCom'));
	Skyranger = XComGameState_Skyranger(`XCOMHISTORY.GetGameStateForObjectID(XComHQ.SkyrangerRef.ObjectID));
	if (XComHQ.IsCurrentlyInFlight())
	{
		Delta = XComHQ.Get2DLocation();
	}
	else if (Skyranger != none && Skyranger.IsCurrentlyInFlight())
	{
		Delta = Skyranger.Get2DLocation();
	}
	else
	{
		return;
	}
	View = HQGame.GetEarth().GetViewLocation();
	Delta.X -= View.X;
	Delta.Y -= View.Y;
	HQGame.GetEarth().MoveViewLocation(Delta);
}

static function XGGeoscape GetGeoscape()
{
	local XComHeadquartersGame HQGame;

	HQGame = XComHeadquartersGame(class'WorldInfo'.static.GetWorldInfo().Game);
	if (HQGame == none || HQGame.GetGameCore() == none)
	{
		return none;
	}
	return HQGame.GetGameCore().GetGeoscape();
}

// --- Phase 3: the client's requests ------------------------------------------------------------
//
// The client's game does an action as usual; the client recognizes it and asks the host to do
// the same (XComCoop_Requests). The host does it in its own campaign, which mirroring sends
// back. The game's own merge of finished game states crashed the host on new objects
// (28.11.2026), so only the host creates them.

/// Host: something the client's player did. Checked against this campaign as it is now and
/// done like the game's screens do it, or refused with a reason. Either way the client gets an
/// answer; the change itself comes with the next update.
function HandleRequest(array<byte> RawParams)
{
	local CoopRequest Request;

	if (!bIsHost || !class'XComCoop_Requests'.static.Read(RawParams, Request))
	{
		return;
	}
	DoRequest(Request);
}

/// Host: does one request of the client's and answers it (HandleRequest, and WatchGeoscapeWait
/// for a flight or scan that waited for the Geoscape here).
function DoRequest(CoopRequest Request)
{
	local array<string> QueuedBefore;
	local name Reason;
	local string Label;
	local int IndexBefore, IndexAfter;

	IndexBefore = `XCOMHISTORY.GetCurrentHistoryIndex();
	// Phase 4: also what a client back after the host's mission did meanwhile, before the
	// campaign goes out to it (bWaitingForQueuedRequests).
	if ((SessionState != eCoopState_InCampaign && !(SessionState == eCoopState_Ready && bWaitingForQueuedRequests))
		|| (bClientLoading && !bWaitingForQueuedRequests) || !IsStrategyRunning())
	{
		Reason = 'HostNotReady';
		Label = class'XComCoop_Requests'.static.Describe(Request);
	}
	else
	{
		// Popups the request sets off here, the client's own game showed already when the player
		// did it (OnPopupShown). The ones shown at once come during Execute; the queued ones are
		// those added to the queue meanwhile.
		QueuedBefore = QueuedPopupSignatures();
		// How the host's open soldier looks before the client's change (RefreshOpenScreen).
		NoteDrawnSoldier();
		bExecutingRequest = true;
		Reason = class'XComCoop_Requests'.static.Execute(Request, Label);
		bExecutingRequest = false;
		NoteClientRequestPopups(QueuedBefore);
		if (ShouldWaitForGeoscape(Request, Reason))
		{
			// Not refused: it goes once this player is on the Geoscape (WatchGeoscapeWait).
			WaitForGeoscape(Request, Label);
			Reason = 'WaitsForGeoscape';
		}
	}
	IndexAfter = `XCOMHISTORY.GetCurrentHistoryIndex();
	Say("Session: request " $ Request.Id $ " from " $ OtherName() $ ": " $ Request.Kind $ " " $ Label
		$ ", built on index " $ Request.BaseIndex $ ", here " $ IndexBefore $ " -> " $ IndexAfter
		$ (Reason == '' ? ", done" : (Reason == 'WaitsForGeoscape' ? ", waits for the Geoscape here" : ", REFUSED: " $ Reason)));
	SendRequestResult(Request.Id, Reason);

	if (Reason == '')
	{
		RequestsDone++;
		if (class'XComCoop_Requests'.static.DoneText(Request.Kind, Label) != "")
		{
			ShowClientActionNotice(Repl(class'XComCoop_Requests'.static.DoneText(Request.Kind, Label), "%PLAYER", OtherName()));
		}
		RefreshHostView();
		// Step 6: squad select here shows the other player's soldier or its new equipment.
		RefreshSquadSelectAfterRequest(Request);
	}
	NotifyChanged();
}

/// Client: the host's answer to a request. Refused: the client's own version goes, with the
/// reason. Done: the host's version comes with its next update, which replaces the client's;
/// if the host had nothing to change (it was already so there), no update will, so the
/// client's version goes now.
function HandleRequestResult(array<byte> RawParams)
{
	local int Id, HostIndex;
	local bool bDone;
	local name Reason;

	if (bIsHost || RawParams.Length == 0)
	{
		return;
	}
	if (SessionState != eCoopState_InCampaign)
	{
		// Phase 4: an answer to a change kept while the host was away. The host's campaign follows
		// and replaces this one; the reasons are shown once it is on screen (ShowPendingRefusals).
		Id = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
		bDone = class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
		Reason = name(class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams));
		Say("Session: " $ OtherName() $ (bDone ? " did kept request " $ Id : " REFUSED kept request " $ Id $ ": " $ Reason));
		if (!bDone && (SessionState == eCoopState_Ready || SessionState == eCoopState_LoadingCampaign))
		{
			PendingRefusals.AddItem(FlushedLabel(Id) $ ": " $ Repl(class'XComCoop_Requests'.static.ReasonText(Reason), "%PLAYER", OtherName()));
		}
		return;
	}
	Id = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	bDone = class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	Reason = name(class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams));
	HostIndex = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	if (!bDone && Reason == 'WaitsForGeoscape')
	{
		// A flight or scan that goes once the host is on the Geoscape: this game's own version goes
		// now, and the host's flight comes with mirroring later. A second answer follows.
		Say("Session: request " $ Id $ " waits until " $ OtherName() $ " is on the Geoscape");
		UndoKeptChanges();
		StartClientGeoscapeWait(Id);
		NotifyChanged();
		return;
	}
	Say("Session: " $ OtherName() $ (bDone ? " did request " $ Id $ "; its campaign is at index " $ HostIndex $ ", here " $ SyncedIndex
		: " REFUSED request " $ Id $ ": " $ Reason));
	if (bLocalMission || bMissionAsked)
	{
		// Phase 5, step 4: the answer to a change sent along with a mission to start together
		// (SendForkRequests). This game's own copy of the campaign stays as it is until the host has
		// said whether it starts the mission.
		NotifyChanged();
		return;
	}
	if (Id != 0 && Id == ClientWaitingRequestId)
	{
		// The one that waited for the host's Geoscape. This game's version of it went when it started
		// waiting; a change made since (kept until the host's version comes) is another request's.
		ForgetGeoscapeWait();
		if (!bDone)
		{
			ShowRequestRefused(Reason);
		}
	}
	else if (!bDone)
	{
		UndoKeptChanges();
		ShowRequestRefused(Reason);
	}
	else if (HostIndex <= SyncedIndex && PendingUntil > SyncedIndex)
	{
		UndoKeptChanges();
	}
	NotifyChanged();
}

/// Host: after doing a request, what the game only redraws when asked: resources, the Avenger
/// overview, the room props and the open screen. Not RefreshStrategyView: on the host the
/// clock in the history is behind the running one.
function RefreshHostView()
{
	local XComHQPresentationLayer HQPres;
	local XGGeoscape Geoscape;

	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres == none)
	{
		return;
	}
	if (HQPres.m_kAvengerHUD != none)
	{
		HQPres.m_kAvengerHUD.UpdateResources();
	}
	if (HQPres.m_kFacilityGrid != none)
	{
		HQPres.m_kFacilityGrid.UpdateData();
	}
	Geoscape = GetGeoscape();
	if (Geoscape != none && Geoscape.m_kBase != none)
	{
		Geoscape.m_kBase.UpdateFacilityProps();
	}
	// MirrorClock catches up if the last redraw was too recent.
	bScreenRefreshPending = true;
	RefreshOpenScreen();
}

/// Host: a banner (bottom left) with what the other player did: one per request.
function ShowClientActionNotice(string Text)
{
	local XComPresentationLayerBase Pres;

	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres == none || Pres.m_kEventNotices == none)
	{
		return;
	}
	Pres.NotifyBanner(Repl(strClientActionTitle, "%PLAYER", OtherName()), class'UIUtilities_Image'.const.EventQueue_Resistance,
		Text, "", eUIState_Good);
}

/// Host: the answer to a request (CMD_REQUEST_RESULT): done when Reason is '', with the history
/// index after it.
function SendRequestResult(int Id, name Reason)
{
	local array<byte> Params;

	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Id, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(Reason == '', Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Reason), Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(`XCOMHISTORY.GetCurrentHistoryIndex(), Params);
	SendCommand(CMD_REQUEST_RESULT, Params);
}

// --- Phase 3: flights and scans that wait for the host's Geoscape ------------------------------
//
// Time and flights only run on the host's Geoscape (XGGeoscape.Tick), and the game moves the camera
// there when the Avenger takes off (XComGameState_HeadquartersXCom.OnTakeOff), so no flight can run
// while the host is inside the Avenger. A flight, scan, contact or relay the client chooses then
// waits, and goes once the host is on the Geoscape with nothing open. Both see a line at the top
// meanwhile. Before 02.12.2026 it was refused with the reason.

/// Host: the request could not start only because this player is not on the Geoscape, or has
/// something open on it.
function bool ShouldWaitForGeoscape(const out CoopRequest Request, name Reason)
{
	return class'XComCoop_Config'.default.bGeoscapeRequestsWait
		&& class'XComCoop_Requests'.static.IsGeoscapeRequest(Request.Kind)
		&& (Reason == 'NotOnGeoscape' || Reason == 'HostBusy');
}

/// Host: keeps the request until the Geoscape here is free (WatchGeoscapeWait). A new one of the
/// client's takes its place.
function WaitForGeoscape(const out CoopRequest Request, string Label)
{
	local string Text;
	local bool bNew;

	Text = class'XComCoop_Requests'.static.DoneText(Request.Kind, Label);
	// The banner only for something new, not for the same place chosen twice.
	bNew = !bGeoscapeRequestWaiting || Text != WaitingGeoscapeText;
	if (bGeoscapeRequestWaiting && WaitingGeoscapeRequest.Id != Request.Id)
	{
		Say("Session: request " $ WaitingGeoscapeRequest.Id $ " no longer waits; request " $ Request.Id $ " takes its place");
	}
	WaitingGeoscapeRequest = Request;
	WaitingGeoscapeText = Text;
	bGeoscapeRequestWaiting = true;
	GeoscapeFreeSince = 0;
	UpdateGeoscapeWaitLine();
	if (bNew)
	{
		ShowBanner(Repl(strGeoscapeWaitTitleHost, "%PLAYER", OtherName()),
			Repl(Repl(strGeoscapeWaitHost, "%WHAT", WaitingGeoscapeText), "%PLAYER", OtherName()), eUIState_Normal);
	}
}

/// Host (MirrorClock): the waiting request goes once the Geoscape here has been open and free, with
/// its time running, for GeoscapeWaitSettleSeconds. Coming from the Avenger, the map is open before
/// the camera is down, and time only starts after that, with the Geoscape's own popups
/// (XComHQPresentationLayer.StrategyMap_TriggerGeoscapeEntryEvent). If this player flies somewhere
/// first, it is off: it would take the Avenger away again right after landing.
function WatchGeoscapeWait()
{
	local CoopRequest Request;
	local XGGeoscape Geoscape;
	local float NowTime;
	local name Ready;

	if (!bGeoscapeRequestWaiting)
	{
		return;
	}
	UpdateGeoscapeWaitLine();
	if (bClientMission || !IsStrategyRunning())
	{
		GeoscapeFreeSince = 0;
		return;
	}
	Ready = class'XComCoop_Requests'.static.GeoscapeReady();
	if (Ready == 'InFlight')
	{
		Request = WaitingGeoscapeRequest;
		ForgetGeoscapeWait();
		Say("Session: we flew first; request " $ Request.Id $ " of " $ OtherName() $ "'s that waited for the Geoscape is off");
		SendRequestResult(Request.Id, 'HostFlewFirst');
		return;
	}
	if (Ready == 'NotOnGeoscape' && GoesInBackground(WaitingGeoscapeRequest.Kind))
	{
		// Phase 5: it waited for something here (a popup); inside the Avenger it can go now.
		Request = WaitingGeoscapeRequest;
		ForgetGeoscapeWait();
		Say("Session: request " $ Request.Id $ " of " $ OtherName() $ "'s goes in the background now");
		DoRequest(Request);
		return;
	}
	Geoscape = GetGeoscape();
	if (Ready != '' || Geoscape == none || Geoscape.IsPaused())
	{
		GeoscapeFreeSince = 0;
		return;
	}
	NowTime = class'XComCoop_Util'.static.Now();
	if (GeoscapeFreeSince <= 0 || NowTime < GeoscapeFreeSince)
	{
		GeoscapeFreeSince = NowTime;
		return;
	}
	if (NowTime - GeoscapeFreeSince < class'XComCoop_Config'.default.GeoscapeWaitSettleSeconds)
	{
		return;
	}
	Request = WaitingGeoscapeRequest;
	ForgetGeoscapeWait();
	Say("Session: on the Geoscape now; doing request " $ Request.Id $ " that waited for it");
	DoRequest(Request);
}

/// Client: the host keeps the flight or scan until it is on the Geoscape. The banner once per
/// request; the line while it waits.
function StartClientGeoscapeWait(int Id)
{
	local string Text;
	local bool bNew;

	if (Id == ClientWaitingRequestId)
	{
		// Waits again: the host left the Geoscape just as it was to go.
		return;
	}
	Text = (Id == LastGeoscapeRequestId && LastGeoscapeRequestText != "") ? LastGeoscapeRequestText : strGeoscapeWaitSomething;
	// The banner only for something new, not for the same place chosen twice.
	bNew = ClientWaitingRequestId == 0 || Text != ClientWaitingText;
	ClientWaitingRequestId = Id;
	ClientWaitingText = Text;
	UpdateGeoscapeWaitLine();
	if (bNew)
	{
		ShowBanner(Repl(strGeoscapeWaitTitleClient, "%PLAYER", OtherName()),
			Repl(Repl(strGeoscapeWaitClient, "%WHAT", ClientWaitingText), "%PLAYER", OtherName()), eUIState_Normal);
	}
}

/// Both: nothing waits for the host's Geoscape any more (it went, a mission came first, or the
/// session moved on).
function ForgetGeoscapeWait()
{
	bGeoscapeRequestWaiting = false;
	GeoscapeFreeSince = 0;
	WaitingGeoscapeText = "";
	ClientWaitingRequestId = 0;
	ClientWaitingText = "";
	UpdateGeoscapeWaitLine();
}

/// Both: the line at the top while a flight or scan waits for the host's Geoscape.
function UpdateGeoscapeWaitLine()
{
	local string Text;

	if (bIsHost && bGeoscapeRequestWaiting)
	{
		Text = Repl(Repl(strGeoscapeWaitLineHost, "%WHAT", WaitingGeoscapeText), "%PLAYER", OtherName());
	}
	else if (!bIsHost && ClientWaitingRequestId != 0)
	{
		Text = Repl(Repl(strGeoscapeWaitLineClient, "%WHAT", ClientWaitingText), "%PLAYER", OtherName());
	}
	else if (bIsHost && MapWaitKind != '')
	{
		Text = Repl(strMapWaitLineHost, "%WHAT", MapWaitText(MapWaitKind, MapWaitObjectID));
	}
	else if (!bIsHost && ClientMapWaitKind != '')
	{
		Text = Repl(Repl(strMapWaitLineClient, "%WHAT", MapWaitText(ClientMapWaitKind, ClientMapWaitObjectID)), "%PLAYER", OtherName());
	}
	SetHudLine(GEOSCAPE_WAIT_LINE_NAME, GEOSCAPE_WAIT_LINE_Y, Text, eUIState_Warning);
}

// --- Phase 5: the client's scan while the host is inside the Avenger ----------------------------------
//
// Time only runs while a player is on the Geoscape, so a scan of the client's waited until the host went
// there (WaitForGeoscape). On 06.12.2026 the players wanted the client to use the Geoscape while the host
// is inside the Avenger, and the host's player said that what comes of it may come up there, in the
// middle of the Armory, as it does for the other player when they play together. The Geoscape's clock runs
// whatever the screen (XGGeoscape.Tick: the speed alone decides), so the host's game scans in the
// background: the scanning speed and the site scanning, as the scan button does (UIStrategyMap.ToggleScan),
// without the map. What the scan brings comes up as the game shows it.
//
// The game stops a scan when something comes up, through the map's scan button
// (XComHQPresentationLayer: "if IsScanning, StrategyMap2D.ToggleScan"), which is not there inside the
// Avenger. So the session stops it itself (HoldBackgroundScan): when a popup, a mission, a UFO's attack or
// the monthly report is up here, when the game changed the speed, when this player comes to the Geoscape
// (its own map takes the scan over, and shows that it scans), and when the client stops it. Then time
// stands still again, as it does inside the Avenger (XGGeoscape.Pause).
//
// Seen running the same evening: the scan never ended. Its time ran out, the client's map counted on below
// zero days, and when the host's player came to the Geoscape 22 days had gone by and the end of the month
// came at once. The game finishes a scan, and does most of what happens on the map, only while the map is
// the screen on top: Highlander's CHHelpers.GeoscapeReadyForUpdate (issue #1417), which the scan sites, the
// mission calendar, the end of the month, covert actions, UFOs, the Chosen and the alien facilities ask
// before they do anything. Inside the Avenger time ran, and nothing on the map happened.
//
// So time only runs here up to the first of those things: the end of the scan (the site's hours left), or
// the first date on the map that the game would act on (MapEvents: the end of the month, a new mission, the
// end of a covert action, a UFO's attack, an alien facility's project, a rumor that goes, a region's time).
// Then time stands still, and the game does it when this player opens the Geoscape, as it would have done
// on the map at that moment: a scan that ran out finishes there (XComGameState_ScanningSite.IsScanComplete:
// no hours left). Both players see what waits, as a banner and a line at the top (SetMapWait). Something
// that is due already keeps the scan from starting in the background; it waits for the Geoscape as before.
//
// Flights: see the next part (FlyInBackground).

/// Host (XComCoop_Requests.StartScan): the client's player scans the site while this player is inside the
/// Avenger. '' when the scan runs; 'NotOnGeoscape' when it cannot, and the request waits for the Geoscape
/// as before.
function name StartBackgroundScan(XComGameState_ScanningSite Site)
{
	local XComGameState_HeadquartersXCom XComHQ;
	local XGGeoscape Geoscape;

	local name Due;

	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	Geoscape = GetGeoscape();
	if (XComHQ != none && (XComHQ.IsCurrentlyInFlight() || bBackgroundFlight))
	{
		return 'InFlight';
	}
	if (!bIsHost || !class'XComCoop_Config'.default.bHostScansInBackground || Geoscape == none || XComHQ == none
		|| BackgroundScanBlocked() != "")
	{
		return 'NotOnGeoscape';
	}
	if (Geoscape.IsScanning())
	{
		return '';
	}
	Due = MapEventDue();
	if (Due != '')
	{
		// The game would do it the moment this player looks at the map; time may not run past it.
		Say("Session: " $ OtherName() $ "'s scan waits for our Geoscape: " $ MapWaitText(Due, 0) $ " is due there");
		SetMapWait(Due, 0);
		return 'NotOnGeoscape';
	}
	XComHQ.ToggleSiteScanning(true);
	Geoscape.m_fTimeScale = class'XGGeoscape'.const.TWELVE_HOURS;
	bBackgroundScan = true;
	BackgroundScanSiteID = Site.ObjectID;
	NoteNextMapEvent();
	Say("Session: " $ OtherName() $ " scans " $ Site.GetDisplayName() $ " while we are inside the Avenger; time runs here in the background, "
		$ Site.GetNumScanHoursRemaining() $ " hours left" $ (BackgroundScanStopKind != '' ? ", until " $ MapWaitText(BackgroundScanStopKind, 0)
		$ " at the latest (" $ class'X2StrategyGameRulesetDataStructures'.static.GetDateString(BackgroundScanStopAt) $ ")" : ""));
	ShowBanner(strBackgroundScanTitle, Repl(strBackgroundScanHost, "%PLAYER", OtherName()), eUIState_Normal);
	return '';
}

/// Host: notes the first thing ahead on the Geoscape's map that time may not run past (MapEvents), and the
/// history index it looked at.
function NoteNextMapEvent()
{
	local name Pending;

	BackgroundScanStopKind = '';
	if (!MapEvents(Pending, BackgroundScanStopAt, BackgroundScanStopKind))
	{
		BackgroundScanStopKind = '';
	}
	BackgroundScanCheckedIndex = `XCOMHISTORY.GetCurrentHistoryIndex();
}

/// Host: what on the Geoscape's map is due already, which the game does as soon as this player looks at
/// the map; '' when nothing is.
function name MapEventDue()
{
	local name Pending, NextKind;
	local X2StrategyGameRulesetDataStructures.TDateTime NextAt;

	MapEvents(Pending, NextAt, NextKind);
	return Pending;
}

/// Host: what the game does on the Geoscape's map only while the map is the screen on top (Highlander's
/// CHHelpers.GeoscapeReadyForUpdate, issue #1417), read from the same objects and dates the game reads
/// there. Pending: the first thing that is due already, or that waits for a popup on the map ('' = none).
/// NextAt and NextKind: the first date ahead; false when there is none. The kinds are the ones MapWaitText
/// names. Scans are not among them: only one site is scanned at a time, and HoldBackgroundScan watches it.
function bool MapEvents(out name Pending, out X2StrategyGameRulesetDataStructures.TDateTime NextAt, out name NextKind)
{
	local XComGameStateHistory History;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_HeadquartersResistance ResHQ;
	local XComGameState_MissionCalendar Calendar;
	local XComGameState_CovertAction Action;
	local XComGameState_PointOfInterest POI;
	local XComGameState_UFO UFO;
	local XComGameState_AlienNetworkComponent Facility;
	local XComGameState_WorldRegion Region;
	local XComGameState_AdventChosen Chosen;
	local XComGameState_ResistanceFaction Faction;
	local X2StrategyGameRulesetDataStructures.TDateTime Now;
	local int HasNext, i;

	History = `XCOMHISTORY;
	Now = `STRATEGYRULES.GameTime;
	Pending = '';
	NextKind = '';
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	// XComGameState_HeadquartersResistance.Update: the end of the month, and the end of a covert action's safeguard.
	ResHQ = XComGameState_HeadquartersResistance(History.GetSingleGameStateObjectForClass(class'XComGameState_HeadquartersResistance', true));
	if (ResHQ != none && !ResHQ.bInactive)
	{
		ConsiderMapEvent(ResHQ.MonthIntervalEndTime, 'MonthEnd', Now, Pending, NextAt, NextKind, HasNext);
		if (ResHQ.bCovertActionSafeguardActive)
		{
			ConsiderMapEvent(ResHQ.NextCovertActionAmbushTime, 'CovertAction', Now, Pending, NextAt, NextKind, HasNext);
		}
	}
	// XComGameState_MissionCalendar.Update and XGGeoscape.UpdateMissionCalendar: new missions, and their popups.
	Calendar = XComGameState_MissionCalendar(History.GetSingleGameStateObjectForClass(class'XComGameState_MissionCalendar', true));
	if (Calendar != none)
	{
		if (Calendar.MissionPopupSources.Length > 0 && Pending == '')
		{
			Pending = 'Mission';
		}
		for (i = 0; i < Calendar.CurrentMissionMonth.Length; i++)
		{
			ConsiderMapEvent(Calendar.CurrentMissionMonth[i].SpawnDate, 'Mission', Now, Pending, NextAt, NextKind, HasNext);
		}
		ConsiderMapEvent(Calendar.MonthEndTime, 'MonthEnd', Now, Pending, NextAt, NextKind, HasNext);
	}
	// XComGameState_CovertAction.ShouldUpdate: the end of an action under way, and an ambush that waits.
	foreach History.IterateByClassType(class'XComGameState_CovertAction', Action)
	{
		if (!Action.bCompleted)
		{
			if (Action.bStarted)
			{
				ConsiderMapEvent(Action.EndDateTime, 'CovertAction', Now, Pending, NextAt, NextKind, HasNext);
			}
		}
		else if (Action.bAmbushed && XComHQ != none && !XComHQ.bWaitingForChosenAmbush && Pending == '')
		{
			Pending = 'CovertAction';
		}
	}
	// XComGameState_PointOfInterest.ShouldUpdate: a new rumor's popup, and a rumor that goes unscanned.
	foreach History.IterateByClassType(class'XComGameState_PointOfInterest', POI)
	{
		if (!POI.bAvailable)
		{
			continue;
		}
		if (POI.bTriggerAppearedPopup && Pending == '')
		{
			Pending = 'Rumor';
		}
		if (XComHQ != none && XComHQ.CurrentLocation.ObjectID != POI.ObjectID && POI.GetMyTemplate() != none && !POI.GetMyTemplate().bNeverExpires)
		{
			ConsiderMapEvent(POI.DespawnTime, 'Rumor', Now, Pending, NextAt, NextKind, HasNext);
		}
	}
	// XComGameState_UFO.Update: a UFO's attack on the Avenger.
	foreach History.IterateByClassType(class'XComGameState_UFO', UFO)
	{
		if (!UFO.bChasingAvenger && !UFO.bChaseActivated)
		{
			ConsiderMapEvent(UFO.InterceptionTime, 'UFO', Now, Pending, NextAt, NextKind, HasNext);
		}
	}
	// XComGameState_AlienNetworkComponent.Update: an alien facility's project (doom). Paused ones are in the year 9999.
	foreach History.IterateByClassType(class'XComGameState_AlienNetworkComponent', Facility)
	{
		ConsiderMapEvent(Facility.DoomProjectIntervalEndTime, 'Doom', Now, Pending, NextAt, NextKind, HasNext);
	}
	// XComGameState_WorldRegion.ShouldUpdate: the end of a region's time as unlocked.
	foreach History.IterateByClassType(class'XComGameState_WorldRegion', Region)
	{
		if (Region.ResistanceLevel == eResLevel_Unlocked && Region.bTemporarilyUnlocked)
		{
			ConsiderMapEvent(Region.TempUnlockedEndTime, 'Other', Now, Pending, NextAt, NextKind, HasNext);
		}
	}
	// XComGameState_AdventChosen and XComGameState_ResistanceFaction: their reveals on the map.
	foreach History.IterateByClassType(class'XComGameState_AdventChosen', Chosen)
	{
		if (Chosen.bMetXCom && !Chosen.bSeenLocationReveal && Pending == '')
		{
			Pending = 'Other';
		}
	}
	foreach History.IterateByClassType(class'XComGameState_ResistanceFaction', Faction)
	{
		if (Faction.bMetXCom && !Faction.bSeenFactionHQReveal && Pending == '')
		{
			Pending = 'Other';
		}
	}
	return HasNext != 0;
}

/// Host (MapEvents): one date the game acts on. Due when it is before now, as the game compares it
/// (LessThan(date, now)); otherwise the earliest one ahead is kept.
static function ConsiderMapEvent(X2StrategyGameRulesetDataStructures.TDateTime When, name Kind, X2StrategyGameRulesetDataStructures.TDateTime Now,
	out name Pending, out X2StrategyGameRulesetDataStructures.TDateTime NextAt, out name NextKind, out int HasNext)
{
	if (class'X2StrategyGameRulesetDataStructures'.static.LessThan(When, Now))
	{
		if (Pending == '')
		{
			Pending = Kind;
		}
		return;
	}
	if (HasNext == 0 || class'X2StrategyGameRulesetDataStructures'.static.LessThan(When, NextAt))
	{
		NextAt = When;
		NextKind = Kind;
		HasNext = 1;
	}
}

/// Host: what is up here that a scan stops for, or "" when nothing is.
function string BackgroundScanBlocked()
{
	local XComHQPresentationLayer HQPres;

	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres == none || HQPres.ScreenStack == none)
	{
		return "no screens";
	}
	if (HQPres.ScreenStack.HasInstanceOf(class'UIAlert'))
	{
		return "a popup came up here";
	}
	if (HQPres.ScreenStack.HasInstanceOf(class'UIMission') || HQPres.ScreenStack.HasInstanceOf(class'UIUFOAttack')
		|| HQPres.ScreenStack.HasInstanceOf(class'UISquadSelect') || HQPres.ScreenStack.HasInstanceOf(class'UIAfterAction'))
	{
		return "a mission";
	}
	if (HQPres.ScreenStack.HasInstanceOf(class'UIResistanceReport') || HQPres.ScreenStack.HasInstanceOf(class'UIResistanceReport_ChosenEvents')
		|| HQPres.ScreenStack.HasInstanceOf(class'UIResistanceReport_FactionEvents') || HQPres.ScreenStack.HasInstanceOf(class'UIAdventOperations')
		|| HQPres.ScreenStack.HasInstanceOf(class'UIRewardsRecap') || HQPres.ScreenStack.HasInstanceOf(class'UIResistanceGifts')
		|| HQPres.ScreenStack.HasInstanceOf(class'UIStrategyPolicy'))
	{
		return "the monthly report";
	}
	return "";
}

/// Host, every frame (FrameTick): the client's scan in the background goes on until one of the things
/// above happens.
function HoldBackgroundScan()
{
	local XComHQPresentationLayer HQPres;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_ScanningSite Site;
	local XGGeoscape Geoscape;
	local string Why;
	local name Kind;

	if (!bBackgroundScan)
	{
		return;
	}
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	Geoscape = GetGeoscape();
	if (HQPres == none || HQPres.ScreenStack == none || Geoscape == none || !class'XComCoop_Util'.static.IsInStrategy())
	{
		// The Avenger's map is gone (a mission): nothing of it is left to stop.
		bBackgroundScan = false;
		return;
	}
	if (HQPres.ScreenStack.IsInStack(class'UIStrategyMap'))
	{
		// This player came to the Geoscape: the map takes the scan over and shows it as its own.
		bBackgroundScan = false;
		if (HQPres.StrategyMap2D != none)
		{
			HQPres.StrategyMap2D.UpdateButtonHelp();
		}
		Say("Session: on the Geoscape now; " $ OtherName() $ "'s scan goes on here as our own");
		return;
	}
	if (Geoscape.m_fTimeScale != class'XGGeoscape'.const.TWELVE_HOURS)
	{
		Why = "the game stopped it";
	}
	else if (SessionState != eCoopState_InCampaign || !class'XComCoop_Util'.static.IsConnected())
	{
		Why = OtherName() $ " is not in the campaign";
	}
	else
	{
		Why = BackgroundScanBlocked();
		if (Why == "")
		{
			XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
			Site = XComHQ != none ? XComHQ.GetCurrentScanningSite() : none;
			if (Site == none || Site.ObjectID != BackgroundScanSiteID || !Site.CanBeScanned() || XComHQ.IsCurrentlyInFlight())
			{
				Why = "the site cannot be scanned any more";
			}
			else if (Site.GetNumScanHoursRemaining() <= 0)
			{
				// Its time has run out: the game finishes it on the map (IsScanComplete), not here.
				Kind = 'ScanDone';
			}
			else
			{
				if (`XCOMHISTORY.GetCurrentHistoryIndex() != BackgroundScanCheckedIndex)
				{
					// Something changed here (a covert action started, a mission came): look again.
					Kind = MapEventDue();
					if (Kind == '')
					{
						NoteNextMapEvent();
					}
				}
				if (Kind == '' && BackgroundScanStopKind != ''
					&& !class'X2StrategyGameRulesetDataStructures'.static.LessThan(`STRATEGYRULES.GameTime, BackgroundScanStopAt))
				{
					Kind = BackgroundScanStopKind;
				}
			}
		}
	}
	if (Kind != '')
	{
		StopBackgroundScan("", Kind);
	}
	else if (Why != "")
	{
		StopBackgroundScan(Why);
	}
}

/// Host: ends the client's scan in the background, and time stands still again as it does inside the
/// Avenger. False when none runs. With MapKind, it stopped for something that waits for this player's
/// Geoscape (SetMapWait says what); Why is then not used.
function bool StopBackgroundScan(string Why, optional name MapKind)
{
	local XComGameState_HeadquartersXCom XComHQ;
	local XGGeoscape Geoscape;

	if (!bBackgroundScan)
	{
		return false;
	}
	bBackgroundScan = false;
	Geoscape = GetGeoscape();
	if (Geoscape != none)
	{
		if (Geoscape.IsScanning())
		{
			// The game's own: the site stops scanning, and the time is kept in the campaign.
			Geoscape.Pause();
		}
		else if (Geoscape.m_fTimeScale != class'XGGeoscape'.const.PAUSED)
		{
			XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
			if (XComHQ != none)
			{
				XComHQ.ToggleSiteScanning(false);
			}
			Geoscape.Pause();
		}
	}
	if (MapKind != '')
	{
		Say("Session: " $ OtherName() $ "'s scan in the background stopped at " $ class'X2StrategyGameRulesetDataStructures'.static.GetDateString(`STRATEGYRULES.GameTime)
			$ ": " $ MapWaitText(MapKind, BackgroundScanSiteID) $ "; it comes when we open the Geoscape");
		SetMapWait(MapKind, MapKind == 'ScanDone' ? BackgroundScanSiteID : 0);
		return true;
	}
	Say("Session: " $ OtherName() $ "'s scan in the background stopped: " $ Why);
	ShowBanner(strBackgroundScanTitle, Repl(Repl(strBackgroundScanStopped, "%PLAYER", OtherName()), "%WHY", Why), eUIState_Normal);
	return true;
}

/// Host: something waits for this player's Geoscape after time ran here in the background (the scan's end,
/// or something on the map that is due). Both players are told, with a banner and a line at the top, until
/// this player opens the Geoscape (WatchMapWait), where the game does it.
function SetMapWait(name Kind, int ObjectID)
{
	local bool bNew;

	bNew = Kind != MapWaitKind || ObjectID != MapWaitObjectID;
	MapWaitKind = Kind;
	MapWaitObjectID = ObjectID;
	SendMapWait();
	UpdateGeoscapeWaitLine();
	if (bNew)
	{
		ShowBanner(strMapWaitTitle, Repl(strMapWaitHost, "%WHAT", MapWaitText(Kind, ObjectID)), eUIState_Warning);
	}
}

/// Host, every frame: once this player is on the Geoscape, what waited for it comes up there by itself.
function WatchMapWait()
{
	local XComHQPresentationLayer HQPres;

	if (!bIsHost || MapWaitKind == '')
	{
		return;
	}
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (!class'XComCoop_Util'.static.IsInStrategy() || (HQPres != none && HQPres.ScreenStack != none && HQPres.ScreenStack.IsInStack(class'UIStrategyMap')))
	{
		Say("Session: on the Geoscape now (or the Avenger is gone); what waited for it comes up there: " $ MapWaitText(MapWaitKind, MapWaitObjectID));
		MapWaitKind = '';
		MapWaitObjectID = 0;
		SendMapWait();
		UpdateGeoscapeWaitLine();
	}
}

function SendMapWait()
{
	local array<byte> Params;

	if (!class'XComCoop_Util'.static.IsConnected() || SessionState != eCoopState_InCampaign)
	{
		return;
	}
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(MapWaitKind == '' ? "" : string(MapWaitKind), Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(MapWaitObjectID, Params);
	SendCommand(CMD_MAP_WAIT, Params);
}

/// Client: what waits for the host's Geoscape (SetMapWait), or nothing any more.
function HandleMapWait(array<byte> RawParams)
{
	local string Kind;
	local int ObjectID;

	if (bIsHost || RawParams.Length == 0)
	{
		return;
	}
	Kind = class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams);
	ObjectID = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	// An empty name sent as text arrives as "None" (CLAUDE.md); the host sends "" for none.
	if (Kind == "" || Kind == "None")
	{
		ClientMapWaitKind = '';
		ClientMapWaitObjectID = 0;
		Say("Session: nothing waits for " $ OtherName() $ "'s Geoscape any more");
	}
	else
	{
		ClientMapWaitKind = name(Kind);
		ClientMapWaitObjectID = ObjectID;
		Say("Session: waits for " $ OtherName() $ "'s Geoscape: " $ MapWaitText(ClientMapWaitKind, ObjectID));
		ShowBanner(strMapWaitTitle, Repl(Repl(strMapWaitClient, "%WHAT", MapWaitText(ClientMapWaitKind, ObjectID)), "%PLAYER", OtherName()), eUIState_Warning);
	}
	UpdateGeoscapeWaitLine();
}

/// Both: what waits for the host's Geoscape, in words. The site's name is read from the campaign here.
function string MapWaitText(name Kind, int ObjectID)
{
	local XComGameState_ScanningSite Site;

	switch (Kind)
	{
	case 'ScanDone':
		Site = XComGameState_ScanningSite(`XCOMHISTORY.GetGameStateForObjectID(ObjectID));
		return Repl(strMapWaitScanDone, "%SITE", Site != none ? Site.GetDisplayName() : "?");
	case 'MonthEnd':
		return strMapWaitMonthEnd;
	case 'Mission':
		return strMapWaitMission;
	case 'CovertAction':
		return strMapWaitCovertAction;
	case 'UFO':
		return strMapWaitUFO;
	case 'Doom':
		return strMapWaitDoom;
	case 'Rumor':
		return strMapWaitRumor;
	default:
		return strMapWaitOther;
	}
}

// --- Phase 5: the client's flight while the host is inside the Avenger --------------------------------
//
// Asked for by the players on 06.12.2026, after the scan (above). Three things kept a flight on the host's
// Geoscape, all read from the game's code:
// - The camera. Taking off turns it to the globe (XComGameState_HeadquartersXCom.OnTakeOff,
//   XComGameState_Skyranger.OnTakeOff: UIFocusOnEntity), and so does the Avenger's landing
//   (OnFlightCompleted). The camera keeps its view as an object and only swaps it for a new one
//   (XComBaseCamera.SetCameraState). So the old one is noted before the game's own call and put back right
//   after it, in the same frame (KeepHostCamera, PutBackHostCamera): this player's view stays inside the
//   Avenger. The globe that the earth view shows is hidden again.
// - The Avenger's take-off and landing. They are the animations of its figure on the Geoscape's map; when
//   one is over, the figure moves the flight on (UIStrategyMapItem_Airship: ProcessFlightBegin,
//   ProcessFlightComplete). Inside the Avenger there is no map and no figure, so the session moves the
//   flight on itself after BackgroundTakeoffSeconds and BackgroundLandingSeconds.
// - Time. The flight moves while time runs (XGGeoscape.UpdateUI: XComStrategyMap.UpdateMovers), and the
//   flight sets its own speed while it flies. Inside the Avenger time stands still, so it runs at the
//   Geoscape's normal speed until the flight's own speed takes over, and stands still again after the
//   landing. While a popup, a mission or the monthly report is up here, the flight waits, as on the
//   Geoscape, where such a screen stops time.
// The flight itself is the game's own (the destination's ConfirmSelection, a region's contact or relay
// callback), and what the landing brings comes up here as the game shows it. Should this player go to
// the Geoscape meanwhile, the map's own figure takes the flight over.
//
// Read from the game's code; not yet seen running (built 06.12.2026).

/// Host: '' when a flight of the client's can go in the background now. 'InFlight' when something flies
/// already (refused); 'NotOnGeoscape' when it cannot be done here, and the request waits for the
/// Geoscape as before.
function name BackgroundFlightBlocked()
{
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_Skyranger Skyranger;
	local XComHeadquartersCamera Camera;

	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	if (!bIsHost || XComHQ == none)
	{
		return 'NotOnGeoscape';
	}
	Skyranger = XComGameState_Skyranger(`XCOMHISTORY.GetGameStateForObjectID(XComHQ.SkyrangerRef.ObjectID));
	if (bBackgroundFlight || XComHQ.IsCurrentlyInFlight() || (Skyranger != none && Skyranger.IsCurrentlyInFlight()))
	{
		return 'InFlight';
	}
	Camera = GetHostCamera();
	// The Skyranger away (it would come back first, and the Avenger take off later, with the camera
	// unguarded), a UFO's chase, a film, or something up here.
	if (!class'XComCoop_Config'.default.bHostFliesInBackground || GetGeoscape() == none || Camera == none
		|| Camera.CameraState == none || Camera.IsInState('CinematicView') || !XComHQ.IsSkyrangerDocked()
		|| XComHQ.bUFOChaseInProgress || BackgroundScanBlocked() != "")
	{
		return 'NotOnGeoscape';
	}
	return '';
}

/// Host (WatchGeoscapeWait): would a request of this kind go in the background now?
function bool GoesInBackground(name Kind)
{
	local XComGameState_HeadquartersXCom XComHQ;

	if (Kind == 'Scan')
	{
		XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
		return class'XComCoop_Config'.default.bHostScansInBackground && XComHQ != none && !XComHQ.IsCurrentlyInFlight()
			&& !bBackgroundFlight && BackgroundScanBlocked() == "" && MapEventDue() == '';
	}
	if (Kind == 'FlyTo' || Kind == 'MakeContact' || Kind == 'BuildOutpost')
	{
		return BackgroundFlightBlocked() == '';
	}
	return false;
}

static function XComHeadquartersCamera GetHostCamera()
{
	local XComHeadquartersController Controller;

	Controller = XComHeadquartersController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	return Controller != none ? XComHeadquartersCamera(Controller.PlayerCamera) : none;
}

/// Host: notes the camera's view before a call of the game's that turns it to the globe (see above).
function KeepHostCamera()
{
	local XComHeadquartersCamera Camera;

	Camera = GetHostCamera();
	bCameraKept = Camera != none && Camera.CameraState != none;
	if (!bCameraKept)
	{
		return;
	}
	KeptCameraState = Camera.CameraState;
	bKeptCameraInterp = Camera.bHasOldCameraState;
	KeptCameraOld = Camera.OldCameraStateOrientation;
	KeptCameraAnimTime = Camera.AnimTime;
	KeptCameraTotalAnimTime = Camera.TotalAnimTime;
}

/// Host: puts the camera's view back after that call (KeepHostCamera), and lets go of it.
function PutBackHostCamera()
{
	local XComHeadquartersCamera Camera;
	local XComHeadquartersGame HQGame;

	if (!bCameraKept)
	{
		return;
	}
	bCameraKept = false;
	Camera = GetHostCamera();
	// Only the globe is undone: a screen the call opened with a view of its own (the Black Market on
	// arrival, XComGameState_BlackMarket.DestinationReached) keeps that view.
	if (Camera != none && KeptCameraState != none && Camera.CameraState != KeptCameraState
		&& XComCamState_Earth(Camera.CameraState) != none)
	{
		Camera.CameraState = KeptCameraState;
		Camera.bHasOldCameraState = bKeptCameraInterp;
		Camera.OldCameraStateOrientation = KeptCameraOld;
		Camera.AnimTime = KeptCameraAnimTime;
		Camera.TotalAnimTime = KeptCameraTotalAnimTime;
		// The globe the earth view showed (XComCamState_Earth.Init) is hidden again, as the camera's own end of a
		// move away from the globe does (XComHeadquartersCamera.OnCameraInterpolationComplete).
		HQGame = XComHeadquartersGame(class'WorldInfo'.static.GetWorldInfo().Game);
		if (HQGame != none && HQGame.GetEarth() != none)
		{
			HQGame.GetEarth().Show(false);
		}
		`log("Session: the flight turned the camera to the globe; put back inside the Avenger",, 'XComCoop');
	}
	KeptCameraState = none;
}

/// Host (XComCoop_Requests.FlyTo, ChangeRegion): the game's own call has sent the Avenger (or the
/// Skyranger) on its way; from here it flies in the background (HoldBackgroundFlight).
function FlyInBackground(string Where)
{
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_Skyranger Skyranger;
	local XGGeoscape Geoscape;

	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	if (XComHQ != none)
	{
		Skyranger = XComGameState_Skyranger(`XCOMHISTORY.GetGameStateForObjectID(XComHQ.SkyrangerRef.ObjectID));
	}
	if (XComHQ == none || (!XComHQ.IsCurrentlyInFlight() && (Skyranger == none || !Skyranger.IsCurrentlyInFlight())))
	{
		// There already, or the game asked something first (a popup here).
		Say("Session: " $ OtherName() $ "'s choice of " $ Where $ " sent nothing flying here");
		return;
	}
	bBackgroundFlight = true;
	BackgroundFlightPhase = '';
	BackgroundFlightPhaseSeconds = 0;
	BackgroundFlightWhere = Where;
	Geoscape = GetGeoscape();
	if (Geoscape != none && Geoscape.m_fTimeScale == class'XGGeoscape'.const.PAUSED)
	{
		Geoscape.m_fTimeScale = class'XGGeoscape'.const.ONE_MINUTE;
	}
	Say("Session: " $ OtherName() $ " flies the Avenger to " $ Where $ " while we are inside it; it flies here in the background");
	ShowBanner(strBackgroundFlightTitle, Repl(Repl(strBackgroundFlightHost, "%PLAYER", OtherName()), "%WHERE", Where), eUIState_Normal);
}

/// Host, every frame (FrameTick): the flight in the background, as described above.
function HoldBackgroundFlight(float DeltaTime)
{
	local XComHQPresentationLayer HQPres;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_Skyranger Skyranger;
	local XGGeoscape Geoscape;
	local string Blocked;
	local name Phase;

	if (!bBackgroundFlight)
	{
		return;
	}
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	Geoscape = GetGeoscape();
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	if (HQPres == none || HQPres.ScreenStack == none || Geoscape == none || XComHQ == none || !class'XComCoop_Util'.static.IsInStrategy())
	{
		bBackgroundFlight = false;
		return;
	}
	Skyranger = XComGameState_Skyranger(`XCOMHISTORY.GetGameStateForObjectID(XComHQ.SkyrangerRef.ObjectID));
	if (HQPres.ScreenStack.IsInStack(class'UIStrategyMap'))
	{
		// This player came to the Geoscape: the map's own figure takes the flight over, and the map shows it
		// as a flight.
		bBackgroundFlight = false;
		if (HQPres.StrategyMap2D != none && (XComHQ.IsCurrentlyInFlight() || (Skyranger != none && Skyranger.IsCurrentlyInFlight())))
		{
			HQPres.StrategyMap2D.SetUIState(eSMS_Flight);
		}
		Say("Session: on the Geoscape now; the flight to " $ BackgroundFlightWhere $ " goes on there");
		return;
	}
	if (!XComHQ.IsCurrentlyInFlight() && (Skyranger == none || !Skyranger.IsCurrentlyInFlight()))
	{
		EndBackgroundFlight();
		return;
	}
	Blocked = BackgroundScanBlocked();
	if (Blocked != "")
	{
		if (Geoscape.m_fTimeScale != class'XGGeoscape'.const.PAUSED)
		{
			Geoscape.m_fTimeScale = class'XGGeoscape'.const.PAUSED;
			Say("Session: the flight to " $ BackgroundFlightWhere $ " waits: " $ Blocked);
		}
		return;
	}
	if (Geoscape.m_fTimeScale == class'XGGeoscape'.const.PAUSED)
	{
		Geoscape.m_fTimeScale = class'XGGeoscape'.const.ONE_MINUTE;
	}
	if (!XComHQ.IsCurrentlyInFlight())
	{
		// The Skyranger takes off and lands by itself (XComGameState_Skyranger.UpdateMovement).
		return;
	}
	Phase = XComHQ.LiftingOff ? 'LiftOff' : (XComHQ.Landing ? 'Land' : 'Fly');
	if (Phase != BackgroundFlightPhase)
	{
		BackgroundFlightPhase = Phase;
		BackgroundFlightPhaseSeconds = 0;
		return;
	}
	BackgroundFlightPhaseSeconds += DeltaTime;
	if (Phase == 'LiftOff' && BackgroundFlightPhaseSeconds >= class'XComCoop_Config'.default.BackgroundTakeoffSeconds)
	{
		XComHQ.ProcessFlightBegin();
	}
	else if (Phase == 'Land' && BackgroundFlightPhaseSeconds >= class'XComCoop_Config'.default.BackgroundLandingSeconds)
	{
		KeepHostCamera();
		XComHQ.ProcessFlightComplete();
		PutBackHostCamera();
	}
}

/// Host: the flight in the background has landed. Inside the Avenger time stands still again; the landing
/// set the Geoscape's normal speed (OnLanded).
function EndBackgroundFlight()
{
	local XComHQPresentationLayer HQPres;
	local XGGeoscape Geoscape;
	local name Due;

	bBackgroundFlight = false;
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	Geoscape = GetGeoscape();
	if (Geoscape != none && !bBackgroundScan && Geoscape.m_fTimeScale != class'XGGeoscape'.const.PAUSED
		&& (HQPres == none || HQPres.ScreenStack == none || !HQPres.ScreenStack.IsInStack(class'UIStrategyMap')))
	{
		Geoscape.Pause();
	}
	Say("Session: the Avenger has landed at " $ BackgroundFlightWhere $ "; time stands still again inside it");
	ShowBanner(strBackgroundFlightTitle, Repl(strBackgroundFlightLanded, "%WHERE", BackgroundFlightWhere), eUIState_Normal);
	// What became due on the map during the flight, the game does once this player looks at the map (see the
	// scan in the background).
	Due = MapEventDue();
	if (Due != '' && !bBackgroundScan)
	{
		Say("Session: during the flight " $ MapWaitText(Due, 0) $ " became due; it comes when we open the Geoscape");
		SetMapWait(Due, 0);
	}
}

// --- Phase 2: missions and loads on the host ---------------------------------------------------
//
// The co-op connection is closed while the host plays a mission. Mirroring is strategy only,
// so nothing has to go over it then, and on 27.11.2026 the host's mission never finished
// loading while the server ran and a client was connected. The client waits on the Avenger
// (HostAway); when the host is back, the client presses REJOIN and the host sends the whole
// campaign again, with the mission's results, by itself (bResendOnRejoin).
//
// The client has to reconnect: the host cannot call the client. A connection attempt that
// fails makes the game itself return to the main menu ("Failed; returning to Entry"), so the
// client does not retry on its own, and a host whose attempt failed would lose its Avenger.

/// Both (DLC hook OnPreMission). Host: tells the client which soldiers go (phase 4: they are
/// locked there), then closes the connection and the server for the mission. Client (phase 4):
/// its own mission starts; tells the host and closes the connection the same way. The state
/// changes first, so the closed-connection callback leaves it be.
function OnMissionStart()
{
	local XComGameState_HeadquartersXCom XComHQ;
	local array<byte> Params;
	local bool bShared;
	local int i;

	if (!bIsHost && bLocalMission && SessionState == eCoopState_InCampaign)
	{
		ClientMissionLaunched();
		return;
	}
	if (!bIsHost || !bHosting)
	{
		return;
	}
	// For the log: on 27.11.2026 the host's mission never finished loading while the server
	// ran. netmode 0 = standalone, 2 = listen server.
	Say("Session: the host went on a mission. netmode=" $ int(class'WorldInfo'.static.GetWorldInfo().NetMode)
		$ " server=" $ `XCOMNETMANAGER.HasServerConnection() $ " connections=" $ `XCOMNETMANAGER.HasConnections());
	// Phase 5, step 4: together when the other player is in the campaign and squad select said so (or the
	// mission needs both, or it is the client's own mission started here: LaunchTogetherMission).
	bShared = (SessionState == eCoopState_InCampaign || SessionState == eCoopState_SendingCampaign)
		&& class'XComCoop_Util'.static.IsConnected() && class'XComCoop_Config'.default.bHostListensDuringMission;
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	bTogetherMission = bShared && (bLaunchingForClient || (XComHQ != none && MissionNeedsBothPlayers(XComHQ.MissionRef.ObjectID))
		|| (bTogetherChoiceSet ? bTogetherChoice : class'XComCoop_Config'.default.bMissionsTogetherByDefault));
	bClientStartedMission = bTogetherMission && bLaunchingForClient;
	bTogetherChoiceSet = false;
	bTogetherPending = false;
	bClientArrivedInMission = false;
	bResendOnRejoin = bResendOnRejoin || SessionState == eCoopState_InCampaign || SessionState == eCoopState_SendingCampaign;
	StopMirroring();
	bClientLoading = true;
	bHostInMission = true;
	// Phase 5: listening again comes once the mission is under way (StartMissionServer).
	bTacticalHosting = false;
	bMissionOverSent = false;
	bMissionEnded = false;
	bFrameSyncFailed = false;
	ClientUnitIDs.Length = 0;
	BorrowedUnitIDs.Length = 0;
	LentToClientIDs.Length = 0;
	HostVoiceKeys.Length = 0;
	LentToHostIDs.Length = 0;
	bHostHadOwnOnMap = false;
	QuietPendingFrom = 0;
	bHackChoiceWaiting = false;
	bClientUnitsAssigned = false;
	OrderQueue.Length = 0;
	ClearTurnVotes();
	ReadSquad(MissionSquad);
	// Step 6: the soldiers in the client's places on squad select are the client's in this mission, if
	// squad select was shared for it. A mission without a flight starts while that screen is still up.
	if (bSquadSelectShared)
	{
		SnapshotClientSquad();
	}
	if (!bTogetherMission || bClientStartedMission || !bClientUnitsPreset || XComHQ == none || SharedSquadMissionID == 0
		|| XComHQ.MissionRef.ObjectID != SharedSquadMissionID)
	{
		bClientUnitsPreset = false;
		PresetClientUnitIDs.Length = 0;
	}
	if (bTogetherMission && !bClientStartedMission && !bClientUnitsPreset && XComHQ != none && XComHQ.AllSquads.Length == 2)
	{
		// A mission the game itself takes two squads on (the Chosen's assault on the Avenger: two squads
		// of five). The host chose both; the first is the host's to command, the second the client's.
		for (i = 0; i < XComHQ.AllSquads[1].SquadMembers.Length; i++)
		{
			if (XComHQ.AllSquads[1].SquadMembers[i].ObjectID != 0)
			{
				PresetClientUnitIDs.AddItem(XComHQ.AllSquads[1].SquadMembers[i].ObjectID);
			}
		}
		bClientUnitsPreset = PresetClientUnitIDs.Length > 0;
	}
	bSquadSelectShared = false;
	SharedSquadMissionID = 0;
	ClientSquadSlots.Length = 0;
	bClientSquadReady = false;
	if (class'XComCoop_Util'.static.IsConnected())
	{
		Params.Length = 0;
		WriteSquad(MissionSquad, Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(bTogetherMission, Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(bClientStartedMission, Params);
		// The host's settings count for both players, so one ini switches these off (RideSkyranger,
		// TryShowAfterAction).
		class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(class'XComCoop_Config'.default.bClientRidesSkyranger, Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(class'XComCoop_Config'.default.bClientGetsAfterAction, Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(class'XComCoop_Config'.default.bClientGetsDropIn, Params);
		SendCommand(CMD_HOST_MISSION, Params);
	}
	Say("Session: the mission is " $ (bTogetherMission ? "for both players" $ (bClientStartedMission ? " (" $ OtherName() $ " chose it)" : "") : "ours alone")
		$ (bClientUnitsPreset ? "; " $ OtherName() $ " chose " $ PresetClientUnitIDs.Length $ " of the soldiers on squad select: " $ UnitNames(PresetClientUnitIDs) : ""));
	SetState(eCoopState_HostAway);
	bHosting = false;
	`XCOMNETMANAGER.Disconnect();
	Say("Session: connection closed for the mission; it opens again on the Avenger. netmode="
		$ int(class'WorldInfo'.static.GetWorldInfo().NetMode));
}

/// Both (DLC hook OnExitPostMissionSequence): back on the Avenger after a mission. Host: listens
/// again. Client (phase 4): brings the campaign with its mission's results to the host.
function OnBackFromMission()
{
	if (!bIsHost && SessionState == eCoopState_ClientAway)
	{
		ReturnFromMission();
		return;
	}
	if (bIsHost && bTacticalHosting)
	{
		// Phase 5: the mission summary never showed (EndMissionServer), so the connection of the
		// mission is still open. Closed now, late.
		Say("Session: WARNING the connection of the mission was still open back on the Avenger");
		EndMissionServer();
	}
	if (!bIsHost || SessionState != eCoopState_HostAway)
	{
		return;
	}
	ResumeAfterMission();
}

/// Host: listens again, the same way as before the mission. When the client is back and the
/// check passes, the campaign goes out by itself (CheckCompat).
function ResumeAfterMission()
{
	bHostInMission = false;
	bClientLoading = false;
	MissionSquad.Length = 0;
	if (!StartServer())
	{
		Fail(strServerFailed);
		return;
	}
	bHosting = true;
	bCompatSent = false;
	Notices.AddItem(Repl(strHostBack, "%PLAYER", OtherName()));
	Say("Session: back on the Avenger, waiting for " $ OtherName() $ " to join again");
	SetState(eCoopState_WaitingForPlayer);
}

/// Host: send the whole campaign once the strategy game has finished loading.
function ResendWhenStrategyRuns()
{
	StopMirroring();
	bClientLoading = true;
	bResendWhenReady = true;
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.MirrorGuardSeconds, true, nameof(ResendWhenReady), self);
}

function ResendWhenReady()
{
	if (!bResendWhenReady || !IsStrategyRunning())
	{
		return;
	}
	class'XComCoop_Timers'.static.Cancel(nameof(ResendWhenReady), self);
	bResendWhenReady = false;
	if ((SessionState == eCoopState_InCampaign || SessionState == eCoopState_SendingCampaign) && class'XComCoop_Util'.static.IsConnected())
	{
		SendCampaign();
	}
}

/// Client: the host went on a mission. The client stays on the Avenger. Phase 4: what its player
/// does meanwhile stays and goes to the host when the client joins again (KeepQueuedChanges);
/// the soldiers on the mission are locked here. Otherwise the guard still drops it.
function HandleHostMission(array<byte> RawParams)
{
	if (bIsHost || SessionState != eCoopState_InCampaign)
	{
		return;
	}
	bHostInMission = true;
	bConnectionLost = false;
	bClosedConnectionCleared = false;
	ReadSquadParams(RawParams, MissionSquad);
	if (bSquadSelectShared)
	{
		// Step 6: a mission without a flight starts straight from squad select.
		CloseSquadSelectCopy(true);
	}
	// Phase 5, step 4: started together, and by whom.
	bTogetherMission = RawParams.Length > 0 && class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	bClientStartedMission = RawParams.Length > 0 && class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	// The host's settings for the Skyranger and the report; a host that does not say has nothing against them.
	bHostNoSkyranger = RawParams.Length > 0 && !class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	bHostNoAfterAction = RawParams.Length > 0 && !class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	bJoinHostMission = bTogetherMission;
	QueuedRequests.Length = 0;
	Notices.AddItem(Repl(strHostOnMission, "%PLAYER", OtherName()));
	Say("Session: " $ OtherName() $ " is on a mission with " $ MissionSquad.Length $ " soldiers"
		$ (bTogetherMission ? ", for both players; this game joins it once it has loaded there" : ""));
	SetState(eCoopState_HostAway);
	// The host closes the connection right after this message; at once, before the game hears it.
	GuardNetworkErrors();
	if (bTogetherMission)
	{
		ShowBanner(strMissionTitle, Repl(strTogetherHostMission, "%PLAYER", OtherName()), eUIState_Good);
	}
	else if (class'XComCoop_Config'.default.bClientActsWhileHostAway)
	{
		ShowBanner(strMissionTitle, Repl(strQueueNotice, "%PLAYER", OtherName()), eUIState_Normal);
	}
	// Back on the Avenger, the host listens again; the client finds it by itself.
	StartAutoRejoin();
	// The host's switch for the drop from the Skyranger (ClientWantsDropIn).
	bHostNoDropIn = RawParams.Length > 0 && !class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	bDropInShown = false;
	HostMissionImagePath = "";
	bSkyrangerFlightAwaited = false;
	if (bTogetherMission && !bHostNoSkyranger && class'XComCoop_Config'.default.bClientRidesSkyranger && IsStrategyRunning())
	{
		// Not at once: the host closes the connection right after this message, and that must be heard
		// here on the Avenger (LeaveForSkyranger says why).
		class'XComCoop_Timers'.static.Schedule(FMax(0.05, class'XComCoop_Config'.default.SkyrangerLeaveSeconds), false, nameof(LeaveForSkyranger), self);
	}
}

/// Client (a timer from HandleHostMission): leaves for the Skyranger once the host's closed connection
/// is out of the way. On 06.12.2026 this game left in the same moment the message came, and the
/// host's closing of the connection was only heard on the transition map, by a player controller that
/// was new there and did not yet ignore the game's network messages (GuardNetworkErrors runs from the
/// map's first tick, the network is read before that). The game's own multiplayer then told the
/// player "OPPONENT LEFT" (XComTacticalController, state PlayerWaiting, NotifyConnectionError) and
/// ended its online game; nothing else came of it. That this is how the message came about is read
/// from the game's code. So the closing is heard on the Avenger first, as before the Skyranger was
/// built, and what is left of the connection is taken down here before the map is opened.
function LeaveForSkyranger()
{
	if (bIsHost || SessionState != eCoopState_HostAway || !bTogetherMission || !bHostInMission || bHostMissionLink
		|| bWatchMapPending || bWatchingTactical || !IsStrategyRunning())
	{
		return;
	}
	ClearClosedConnection();
	RideSkyranger();
}

// --- Phase 5: the Skyranger and the report ------------------------------------------------------
//
// What the host's game shows around a mission, and this game did not: the Skyranger on the way there, and
// the Skyranger landing on the Avenger with the after action report.
//
// On the way there: the client used to wait on the Avenger until the host's mission listened, and then
// passed the transition map (the game's dropship map) in a few seconds with the loading film over it.
// Now it goes there as soon as the host starts a mission for both, and the scene the game shows on that
// map during its own loads is set up by hand: the squad in the seats and the mission on the screen in
// the cabin. From there on nothing changed: the game joins the host's mission by itself (AutoRejoin runs
// on that map too, LinkToHostMission asks for the mission, EnterCampaign opens it).
//
// The drop from the Skyranger at the start of the mission is not part of this: the game builds it into
// the mission's first frame only when the mission is new in that game, and this game loads it as a save.
//
// Back on the Avenger: see XComCoop_UIAfterAction.
//
// All of it is read from the game's code and has not been seen running with two players (built
// 05.12.2026).

/// Client (HandleHostMission): the host started a mission for both. Leaves the Avenger for the transition
/// map at once, as OpenWatchMap does later, but without asking for the mission: the host has closed the
/// connection for its load and is not listening yet.
function RideSkyranger()
{
	local PlayerController PC;
	local string MapName;

	MapName = `MAPS.GetTransitionMap();
	PC = class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController();
	if (MapName == "" || PC == none)
	{
		// Waits on the Avenger as before (LinkToHostMission).
		Say("Session: no transition map to ride the Skyranger on; waiting on the Avenger");
		return;
	}
	// The Avenger's guard and frozen clock end with its map.
	StopMirroring();
	bWatchMapPending = true;
	bJoinHostMission = false;
	bSkyrangerRide = true;
	bSkyrangerScenePending = true;
	Say("Session: riding the Skyranger while " $ OtherName() $ "'s game loads the mission: open " $ MapName $ WATCH_GAME_OPTION);
	NoteOwnTransition();
	PC.ConsoleCommand("open " $ MapName $ WATCH_GAME_OPTION);
}

/// Client (WatchOwnTransition, every frame on the transition map until done): sets up what the game
/// shows there during its own loads (XComPlayerController.NotifyLoadedWorld, which only a seamless travel
/// calls): the flight, the squad in the seats, and the mission on the screen in the cabin. Then takes the
/// loading film away. Waits for the game's UI first, as the game does (InitDropshipUI).
function TrySkyrangerScene()
{
	local WorldInfo WI;
	local XComPlayerController PC;
	local XComPresentationLayerBase Pres;
	local XComGameReplicationInfo GRI;
	local UIScreen Briefing;

	WI = class'WorldInfo'.static.GetWorldInfo();
	PC = XComPlayerController(WI.GetALocalPlayerController());
	GRI = XComGameReplicationInfo(WI.GRI);
	if (PC == none || GRI == none || WI.MyKismetVariableMgr == none || WI.GetGameSequence() == none
		|| OwnTransitionSeconds < class'XComCoop_Config'.default.SkyrangerSceneDelaySeconds)
	{
		return;
	}
	Pres = PC.Pres;
	if (Pres == none || Pres.ScreenStack == none || Pres.Get3DMovie() == none || !Pres.Get3DMovie().bIsInited
		|| Pres.Get2DMovie() == none || !Pres.Get2DMovie().bIsInited)
	{
		return;
	}
	bSkyrangerScenePending = false;

	// The map's Kismet has the seats.
	WI.MyKismetVariableMgr.RebuildVariableMap();
	WI.MyKismetVariableMgr.RebuildClassMap();

	if (class'XComCoop_Config'.default.bSkyrangerBriefing)
	{
		// On the way back, the screen with the mission's result and its numbers; it says the Skyranger's
		// line for the way back itself (UIDropShipBriefing_MissionEnd.PlayPostMissionNarrative).
		if (bSkyrangerReturn)
		{
			Briefing = PC.Spawn(class'XComCoop_UIDropShipBriefingEnd', PC);
		}
		else
		{
			Briefing = PC.Spawn(class'XComCoop_UIDropShipBriefing', PC);
		}
		PC.BriefingScreen = Briefing;
	}
	GRI.DoRemoteEvent('CIN_InFlight');
	if (Briefing != none)
	{
		Briefing.AllowShowDuringCinematic(true);
		Pres.ScreenStack.Push(Briefing, Pres.Get3DMovie());
	}

	if (bSkyrangerReturn)
	{
		// The game's own seating only knows the faces of the way back outside a mission's game
		// (SetupDropshipMatinee: "Neutral" while a tactical GRI is there, as on this map).
		SeatMissionSquad(PC, SkyrangerEmotion());
	}
	else
	{
		// The game's own: starts the flight and seats the squads of XComHQ.AllSquads. Squad select writes
		// that list as the mission is launched; should the host's last update not have brought it, the
		// soldiers the host named at the start are seated the same way.
		PC.SetupDropshipMatinee();
		if (PC.DropshipPawns.Length == 0)
		{
			SeatMissionSquad(PC);
		}
	}

	Pres.HideLoadingScreen();
	PC.ClientSetCameraFade(false);
	WI.MyLocalEnvMapManager.SetEnableCaptures(true);
	Say("Session: in the Skyranger " $ (bSkyrangerReturn ? "on the way back" : "on the way to the mission") $ " with "
		$ PC.DropshipPawns.Length $ " soldiers in the seats" $ (Briefing != none ? " and the mission on the screen" : ""));
	if (!bSkyrangerReturn)
	{
		PlaySkyrangerVoice(Pres);
	}
}

/// Client (XComCoop_UISquadSelect.GoToGeoscape): the host launched a mission for both, and the soldiers
/// here have walked to the Skyranger. The host's game goes to the Geoscape now and its camera follows the
/// Skyranger to the mission (UISquadSelect.GoToGeoscape, XComGameState_Skyranger.OnTakeOff); this game
/// goes there too, the way the CIC's button does it (X2StrategyElement_DefaultFacilities), and the flight
/// is shown with the host's positions (SyncFlightUI, FollowFlyingShip). On 06.12.2026 the client's player
/// stayed on the Avenger and saw no flight. Nothing of the campaign changes: the host's game flies.
///
/// Read from the game's code; not yet seen running (built 06.12.2026).
function FollowSkyrangerFlight()
{
	local XComHQPresentationLayer HQPres;

	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (bIsHost || HQPres == none || HQPres.ScreenStack == none || !class'XComCoop_Config'.default.bFollowSkyrangerFlight
		|| SessionState != eCoopState_InCampaign || !IsStrategyRunning())
	{
		return;
	}
	bSkyrangerFlightAwaited = true;
	if (HQPres.ScreenStack.IsInStack(class'UIStrategyMap'))
	{
		HQPres.ScreenStack.PopUntilClass(class'UIStrategyMap', false);
		Say("Session: back on the Geoscape for the Skyranger's flight");
		return;
	}
	HQPres.ClearToFacilityMainMenu();
	if (HQPres.m_kFacilityGrid != none)
	{
		HQPres.m_kFacilityGrid.Hide();
	}
	HQPres.UIEnterStrategyMap(true);
	Say("Session: to the Geoscape for the Skyranger's flight");
}

/// Client: the picture for the screen in the Skyranger's cabin (XComCoop_UIDropShipBriefing). The host's,
/// once it has come; before that the one the game has for the mission's area (its plot and biome), or the
/// game's own fallback picture (XComMapManager.SelectMapImage).
function string MissionImagePath()
{
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_MissionSite MissionState;

	if (HostMissionImagePath != "")
	{
		return HostMissionImagePath;
	}
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	if (XComHQ != none && XComHQ.MissionRef.ObjectID != 0)
	{
		MissionState = XComGameState_MissionSite(`XCOMHISTORY.GetGameStateForObjectID(XComHQ.MissionRef.ObjectID));
	}
	if (MissionState == none || `MAPS == none)
	{
		return "";
	}
	return `MAPS.SelectMapImage(MissionState.GeneratedMission.Plot.MapName, MissionState.GeneratedMission.Biome.strType);
}

/// Host (HandleWatchRequest): the picture of the mission that its game showed in the Skyranger
/// (XComPlayerController.MapImagePath), for the client's screen there.
function SendMissionImage()
{
	local XComPlayerController PC;
	local array<byte> Params;

	PC = XComPlayerController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	if (PC == none || PC.MapImagePath == "" || !class'XComCoop_Config'.default.bClientMissionImage)
	{
		return;
	}
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(PC.MapImagePath, Params);
	SendCommand(CMD_MISSION_IMAGE, Params);
}

/// Client: the host's picture of the mission. Shown at once if this game is still in the Skyranger.
function HandleMissionImage(array<byte> RawParams)
{
	local XComPlayerController PC;
	local XComCoop_UIDropShipBriefing Briefing;

	if (bIsHost || RawParams.Length == 0)
	{
		return;
	}
	HostMissionImagePath = class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams);
	PC = XComPlayerController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	Briefing = PC != none ? XComCoop_UIDropShipBriefing(PC.BriefingScreen) : none;
	`log("Session: " $ OtherName() $ "'s picture of the mission is " $ HostMissionImagePath
		$ (Briefing != none ? "; shown in the Skyranger" : ""),, 'XComCoop');
	if (Briefing != none)
	{
		Briefing.LoadMissionImage(HostMissionImagePath);
	}
}

/// Client (EndTacticalWatch): the host's mission is over and its game has left the summary for the
/// Skyranger. This game does the same: on the transition map it shows the way back (TrySkyrangerScene),
/// with the mission's history it still has, and waits there for the host's campaign, as it waited for the
/// mission (the host listens again as soon as its Avenger runs: ListenWhenAvengerRuns).
function RideHome()
{
	local PlayerController PC;
	local string MapName;

	MapName = `MAPS.GetTransitionMap();
	PC = class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController();
	if (MapName == "" || PC == none || IsOnTransitionMap())
	{
		return;
	}
	bSkyrangerRide = true;
	bSkyrangerReturn = true;
	bSkyrangerScenePending = true;
	Say("Session: riding the Skyranger back while " $ OtherName() $ "'s game goes to the Avenger: open " $ MapName $ WATCH_GAME_OPTION);
	NoteOwnTransition();
	PlayMissionMovie(false);
	PC.ConsoleCommand("open " $ MapName $ WATCH_GAME_OPTION);
}

/// Client: the mission's own film for the way in or out (CustomLoadingMovieName_Intro and _Outro of the
/// mission's source), played as the loading film of the map this game opens next, the way the host's game
/// plays it (XGStrategy and XComPlayerController for the way in, X2TacticalGameRuleset for the way out). On
/// 06.12.2026 the client's player never saw the film at the end of Lost and Abandoned (CIN_XP_28_LostEvac),
/// which the host's game plays on its way back to the Avenger. The way in once per mission map.
function PlayMissionMovie(bool bIntro)
{
	local XComGameStateHistory History;
	local XComGameState_BattleData BattleData;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_MissionSite MissionState;
	local X2MissionSourceTemplate Source;
	local string Movie, Sound;

	if (bIsHost || !class'XComCoop_Config'.default.bClientPlaysMissionMovies)
	{
		return;
	}
	History = `XCOMHISTORY;
	BattleData = XComGameState_BattleData(History.GetSingleGameStateObjectForClass(class'XComGameState_BattleData', true));
	if (BattleData != none && BattleData.m_iMissionID > 0)
	{
		MissionState = XComGameState_MissionSite(History.GetGameStateForObjectID(BattleData.m_iMissionID));
	}
	if (MissionState == none)
	{
		XComHQ = XComGameState_HeadquartersXCom(History.GetSingleGameStateObjectForClass(class'XComGameState_HeadquartersXCom', true));
		MissionState = XComHQ != none ? XComGameState_MissionSite(History.GetGameStateForObjectID(XComHQ.MissionRef.ObjectID)) : none;
	}
	Source = MissionState != none ? MissionState.GetMissionSource() : none;
	if (Source == none)
	{
		return;
	}
	if (bIntro)
	{
		if (BattleData == none || BattleData.MapData.PlotMapName == MovieMapName)
		{
			return;
		}
		MovieMapName = BattleData.MapData.PlotMapName;
		Movie = Source.CustomLoadingMovieName_Intro;
		Sound = Source.CustomLoadingMovieName_IntroSound;
	}
	else
	{
		Movie = Source.CustomLoadingMovieName_Outro;
		Sound = Source.CustomLoadingMovieName_OutroSound;
	}
	if (Movie == "")
	{
		return;
	}
	class'XComEngine'.static.PlaySpecificLoadingMovie(Movie, Sound);
	XComEngine(class'Engine'.static.GetEngine()).PlayLoadMapMovie(-1);
	Say("Session: the mission's own film for the way " $ (bIntro ? "in" : "out") $ " plays while this game loads: " $ Movie);
}

/// Client (OnWatchOver): the host's mission summary here too, when the frame that ended the battle has been
/// shown: the game's own screen, as the host sees it (XComCoop_UIMissionSummary). Its Continue only closes it.
function bool ShowClientSummary()
{
	local XComPresentationLayer TacticalPres;
	local UITacticalHUD HUD;

	if (!class'XComCoop_Config'.default.bClientGetsMissionSummary || !bEndFrameIn || bClientSummaryShown)
	{
		return false;
	}
	TacticalPres = XComPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (TacticalPres == none || TacticalPres.ScreenStack == none)
	{
		return false;
	}
	bClientSummaryShown = true;
	HUD = TacticalPres.GetTacticalHUD();
	if (HUD != none)
	{
		HUD.Hide();
	}
	TacticalPres.ScreenStack.Push(TacticalPres.Spawn(class'XComCoop_UIMissionSummary', TacticalPres));
	Say("Session: the mission's summary is on screen, as in " $ OtherName() $ "'s game");
	return true;
}

/// Client (XComCoop_UIMissionSummary): its player closed the summary. The HUD again, with the box that says
/// this game follows the host by itself.
function OnClientSummaryClosed()
{
	local XComPresentationLayer TacticalPres;

	TacticalPres = XComPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (TacticalPres != none && TacticalPres.GetTacticalHUD() != none)
	{
		TacticalPres.GetTacticalHUD().Show();
	}
	if (!ShowMissionResult())
	{
		ShowBanner(strWatchTitle, Repl(strWatchOver, "%PLAYER", OtherName()), eUIState_Normal);
	}
}

/// Client (TrySkyrangerScene): what is said in the Skyranger on the way to the mission: one of the
/// mission's lines for it, picked the way the game picks it (XComPlayerController.StartDropshipNarrative,
/// which the parcel manager calls while it builds the mission, so only in the host's game). The host's
/// game picks one at random, and this game picks its own; most missions have one or two.
function PlaySkyrangerVoice(XComPresentationLayerBase Pres)
{
	local XComGameStateHistory History;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_HeadquartersAlien AlienHQ;
	local XComGameState_MissionSite MissionState;
	local X2MissionTemplate MissionTemplate;
	local XComNarrativeMoment Moment;
	local name MissionName;
	local int Index;

	if (!class'XComCoop_Config'.default.bSkyrangerVoice || Pres == none)
	{
		return;
	}
	History = `XCOMHISTORY;
	XComHQ = XComGameState_HeadquartersXCom(History.GetSingleGameStateObjectForClass(class'XComGameState_HeadquartersXCom', true));
	if (XComHQ == none || XComHQ.MissionRef.ObjectID == 0)
	{
		return;
	}
	MissionState = XComGameState_MissionSite(History.GetGameStateForObjectID(XComHQ.MissionRef.ObjectID));
	if (MissionState == none)
	{
		return;
	}
	MissionName = MissionState.GeneratedMission.Mission.MissionName;
	MissionTemplate = class'X2MissionTemplateManager'.static.GetMissionTemplateManager().FindMissionTemplate(MissionName);
	if (MissionTemplate == none || MissionTemplate.PreMissionNarratives.Length == 0)
	{
		return;
	}
	if (MissionName == 'ChosenStrongholdShort' || MissionName == 'ChosenStrongholdLong')
	{
		// As in the game: the line that goes with how many Chosen have been beaten.
		AlienHQ = XComGameState_HeadquartersAlien(History.GetSingleGameStateObjectForClass(class'XComGameState_HeadquartersAlien', true));
		Index = AlienHQ != none ? Clamp(AlienHQ.NumAdventChosen - AlienHQ.GetNumLivingChosen(), 0, MissionTemplate.PreMissionNarratives.Length - 1) : 0;
	}
	else
	{
		Index = Rand(MissionTemplate.PreMissionNarratives.Length);
	}
	Moment = XComNarrativeMoment(`CONTENT.RequestGameArchetype(MissionTemplate.PreMissionNarratives[Index]));
	if (Moment == none)
	{
		return;
	}
	Pres.UINarrative(Moment);
	Say("Session: the Skyranger's line for the mission: " $ PathName(Moment));
}

/// Client (TrySkyrangerScene): the soldiers of MissionSquad into the Skyranger's seats, the way the game
/// seats XComHQ.AllSquads (XComPlayerController.SetupDropshipMatinee). The pawns are kept on the player
/// controller of that map, where the game keeps its own. Emotion: the faces the seats show ("Neutral" on
/// the way there; on the way back as the game picks it, SkyrangerEmotion).
function SeatMissionSquad(XComPlayerController PC, optional string Emotion = "Neutral")
{
	local XComGameStateHistory History;
	local XComGameReplicationInfo GRI;
	local XComGameState_Unit Unit;
	local XComUnitPawn UnitPawn;
	local SkeletalMeshActor IterateActor, CineDummy;
	local array<SequenceVariable> OutVariables;
	local SequenceVariable SeqVar;
	local SeqVar_Object SeqVarPawn;
	local Vector ZeroVector;
	local Rotator ZeroRotation;
	local string PawnVariable;
	local int i, Seat;

	GRI = XComGameReplicationInfo(PC.WorldInfo.GRI);
	foreach PC.AllActors(class'SkeletalMeshActor', IterateActor)
	{
		if (IterateActor.Tag == 'CineDummy')
		{
			CineDummy = IterateActor;
			break;
		}
	}
	History = `XCOMHISTORY;
	Seat = 1;
	for (i = 0; i < MissionSquad.Length; i++)
	{
		Unit = XComGameState_Unit(History.GetGameStateForObjectID(MissionSquad[i]));
		if (Unit == none || !Unit.IsSoldier() || !Unit.IsAlive() || Unit.bCaptured || Unit.IsBleedingOut())
		{
			continue;
		}
		UnitPawn = Unit.CreatePawn(PC, ZeroVector, ZeroRotation);
		if (UnitPawn == none)
		{
			continue;
		}
		UnitPawn.Mesh.bUpdateSkelWhenNotRendered = true;
		UnitPawn.SetBase(CineDummy);
		UnitPawn.RestoreAnimSetsToDefault();
		UnitPawn.SetupForMatinee(, true);
		UnitPawn.SetVisibleToTeams(eTeam_All);
		UnitPawn.CreateVisualInventoryAttachments(none, Unit, none, false, true, false, true);
		PC.DropshipPawns.AddItem(UnitPawn);

		PawnVariable = Unit.GetMyTemplate().strLoadingMatineeSlotPrefix $ string(Seat);
		OutVariables.Length = 0;
		PC.WorldInfo.MyKismetVariableMgr.GetVariable(name(PawnVariable), OutVariables);
		foreach OutVariables(SeqVar)
		{
			SeqVarPawn = SeqVar_Object(SeqVar);
			if (SeqVarPawn != none)
			{
				SeqVarPawn.SetObjectValue(UnitPawn);
			}
		}
		PC.DropshipPawnVariables.AddItem(PawnVariable);
		if (GRI != none)
		{
			GRI.DoRemoteEvent(name(PawnVariable $ "_" $ Emotion));
		}
		Seat++;
	}
}

/// Client: the soldiers' faces in the Skyranger on the way back, as the game picks them
/// (XComPlayerController.SetupDropshipMatinee): happy when everyone came back from a mission won, sad when
/// it was lost or more than half did not come back, neutral otherwise.
function string SkyrangerEmotion()
{
	local XComGameStateHistory History;
	local XComGameState_BattleData BattleData;
	local XComGameState_Unit Unit;
	local float Lost, Total;
	local int i;

	History = `XCOMHISTORY;
	BattleData = XComGameState_BattleData(History.GetSingleGameStateObjectForClass(class'XComGameState_BattleData', true));
	for (i = 0; i < MissionSquad.Length; i++)
	{
		Unit = XComGameState_Unit(History.GetGameStateForObjectID(MissionSquad[i]));
		if (Unit == none || !Unit.IsSoldier())
		{
			continue;
		}
		Total += 1.0;
		if (!Unit.IsAlive() || Unit.bCaptured || Unit.IsBleedingOut())
		{
			Lost += 1.0;
		}
	}
	if (BattleData == none || !BattleData.bLocalPlayerWon || (Total > 0 && Lost / Total > 0.5))
	{
		return "Sad";
	}
	return Lost == 0 ? "Happy" : "Neutral";
}

/// Client (XComCoop_WatchReplayMgr.StartWatching): does the mission the client has just loaded begin
/// with the drop from the Skyranger here too? While XCOM's first turn lasts, once per mission; later
/// the squad is long out of the Skyranger.
function bool ClientWantsDropIn()
{
	local XComGameState_Player PlayerState;

	if (bIsHost || bHostNoDropIn || bDropInShown || !class'XComCoop_Config'.default.bClientGetsDropIn)
	{
		return false;
	}
	foreach `XCOMHISTORY.IterateByClassType(class'XComGameState_Player', PlayerState)
	{
		if (PlayerState.GetTeam() == eTeam_XCom && PlayerState.PlayerTurnCount > 1)
		{
			return false;
		}
	}
	return true;
}

/// Client (XComCoop_WatchReplayMgr): the drop is on its way to the screen.
function NoteDropInStarted()
{
	bDropInShown = true;
	Say("Session: the drop from the Skyranger plays here before the mission goes on");
}

// --- Phase 5: the drop from the Skyranger for both ------------------------------------------------
//
// The user on 10.12.2026: the client sat in the Skyranger before the host did, and did not get the same
// scene of the squad roping down from it. The host's log of that evening: its game played the drop while it
// finished the map (X2TacticalGameRuleset, CreateTacticalGame: BuildVisualizationForStartState and the wait
// after it, 405-415 s), before the mission's start state was in the history. Only after that can the mission
// be sent, so the client's own drop (XComCoop_WatchReplayMgr, DropIn) came at least ten seconds after the
// host's. And the mission's intro (the script's SeqEvent_OnTacticalMissionStartBlocking) began in the host's
// game 0.2 s after it listened, ten seconds before the client had loaded the mission.
//
// Now, in a mission started together:
// - The host's game leaves its own drop out of the mission's first frame. While that frame is built, this
//   mod answers the Highlander's question for the mission's intro (UseAlternateMissionIntroDefinition, issue
//   #395) with one without the drop's film package (SkipsOwnDropIn); the game then only clears the black
//   screen (XComGameStateContext_TacticalGameRule.ContextBuildVisualization). The film's maps are streamed in
//   before that, as always (AddDropshipStreamingCinematicMaps).
// - When the mission is under way (OnTacticalBeginPlay) the host's game listens, as before, and the mission
//   waits (BeginDropHold): the intro's script events are switched off before the rules start them, and a
//   frame of this mod's holds what is shown (XComCoop_DropHold, XComCoop_Action_HoldForPlayer). The rules
//   wait for what is shown before the first turn (PostCreateTacticalGame). The host sees a black screen with
//   a dialog, and can go on without the client.
// - The client loads the mission as before, streams the drop's film in, and says so (CMD_DROP_READY).
// - Then the host puts the drop in (a frame of this mod's that shows it only in the host's game), tells the
//   client (CMD_DROP_GO), and starts the intro's events itself (ReleaseDropHold). Both drop together, and the
//   intro comes after the drop in both games: in the client's as new frames from the host.
// Limits: DropInHoldSeconds on the host, DropInGoWaitSeconds on the client.
//
// Read from the game's code; not yet seen running (built 10.12.2026). Films that a mission's script streams
// in for its intro (Lost and Abandoned: CIN_XP_LostAndAbandonedA_IntroStage) are not streamed in on the client.

/// Host (X2EventListener_XComCoop: PostAliensSpawned, while the game builds a new mission's start state and
/// before it shows the first frame): does the drop wait for the client in this mission?
function OnStartStateUnitsSpawned()
{
	bOwnDropSkipped = false;
	bDropSkipWindow = bIsHost && bHostInMission && bTogetherMission && !bClientArrivedInMission
		&& SessionState == eCoopState_HostAway && class'XComCoop_Config'.default.bSyncDropIn
		&& class'XComCoop_Config'.default.bClientGetsDropIn && class'XComCoop_Config'.default.bHostListensDuringMission;
	if (bDropSkipWindow)
	{
		Say("Session: the drop from the Skyranger waits for " $ OtherName() $ " in this mission");
	}
}

/// Host (X2DownloadableContentInfo_XComCoop.UseAlternateMissionIntroDefinition): is the game's own drop left
/// out of what is shown right now? From the start state's units (OnStartStateUnitsSpawned) until the mission
/// is under way (BeginDropHold): the mission's first frame is built in between.
function bool SkipsOwnDropIn()
{
	if (!bIsHost || !bDropSkipWindow)
	{
		return false;
	}
	if (!bOwnDropSkipped)
	{
		bOwnDropSkipped = true;
		Say("Session: the game's own drop from the Skyranger is left out; it plays when " $ OtherName() $ " is in the mission too");
	}
	return true;
}

/// Host (X2EventListener_XComCoop: OnTacticalBeginPlay, right after StartMissionServer): the mission's first
/// frame has been shown, and the rules are about to start the mission's intro and then wait for what it shows
/// before the first turn (X2TacticalGameRuleset, PostCreateTacticalGame). In a mission whose drop waits for
/// the client, the intro waits too.
function BeginDropHold()
{
	local XComGameStateVisualizationMgr VisMgr;
	local XComTacticalController TacticalController;
	local int Held;

	if (!bDropSkipWindow)
	{
		return;
	}
	bDropSkipWindow = false;
	DropHeldSince = class'XComCoop_Util'.static.Now();
	VisMgr = `XCOMVISUALIZATIONMGR;
	if (!bTacticalHosting || VisMgr == none)
	{
		Say("Session: the mission cannot wait for " $ OtherName() $ " (not listening)");
		ReleaseDropHold("it could not wait");
		return;
	}
	Held = HoldIntroEvents();
	if (!class'XComCoop_DropHold'.static.SubmitHold())
	{
		Say("Session: the mission's hold could not be put in");
		ReleaseDropHold("it could not wait");
		return;
	}
	bDropHeld = true;
	bDropReadyHeard = false;
	bDropHoldClientSeen = false;
	bDropHoldStopAsked = false;
	// The visualization manager takes new frames on its own next tick, and the rules ask whether anything
	// is shown in this one, right after they start the (held) intro.
	VisMgr.EvaluateVisualizationState();
	// Black until the drop; the game's own first frame cleared it, as its drop was left out.
	TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	if (TacticalController != none)
	{
		TacticalController.ClientSetCameraFade(true, MakeColor(0, 0, 0), vect2d(0, 1), 0.0);
	}
	Say("Session: the mission waits for " $ OtherName() $ " before the drop from the Skyranger (" $ Held
		$ " intro events held" $ (bOwnDropSkipped ? ", the game's own drop left out" : "") $ "), at most "
		$ class'XComCoop_Util'.static.FormatSeconds(class'XComCoop_Config'.default.DropInHoldSeconds) $ " s");
	ShowDropHoldDialog();
}

/// Host (XComCoop_Action_HoldForPlayer, every frame): does the mission still wait for the client?
function bool IsDropHeld()
{
	return bDropHeld;
}

/// Host (TacticalFrame, every frame): lets the mission go on once the client's game is ready for the drop,
/// its player asked to go on, the client is gone, or DropInHoldSeconds have passed.
function TickDropHold()
{
	local float Held;

	if (!bDropHeld)
	{
		return;
	}
	Held = class'XComCoop_Util'.static.Now() - DropHeldSince;
	if (class'XComCoop_Util'.static.IsConnected())
	{
		bDropHoldClientSeen = true;
	}
	if (bDropReadyHeard)
	{
		ReleaseDropHold(OtherName() $ "'s game is ready");
	}
	else if (bDropHoldStopAsked)
	{
		ReleaseDropHold("this player goes on without " $ OtherName());
	}
	else if (Held < 0 || Held >= class'XComCoop_Config'.default.DropInHoldSeconds)
	{
		ReleaseDropHold("waited the longest it may");
	}
	else if (bDropHoldClientSeen && !class'XComCoop_Util'.static.IsConnected())
	{
		ReleaseDropHold(OtherName() $ " is gone");
	}
	else if (!bTacticalHosting || bMissionEnded)
	{
		ReleaseDropHold("not listening any more");
	}
}

/// Host: the mission goes on. The drop first (if the game's own was left out), then the intro: what they
/// show goes in in that order, after the hold, and only then does the hold let go, so that the rules keep
/// waiting for all of it before the first turn.
function ReleaseDropHold(string Why)
{
	local XComGameStateVisualizationMgr VisMgr;
	local XComTacticalController TacticalController;
	local array<byte> Params;
	local bool bDrop;

	CloseDropHoldDialog();
	bDrop = bOwnDropSkipped && class'XComCoop_DropHold'.static.SubmitDrop();
	if (bTacticalHosting && class'XComCoop_Util'.static.IsConnected())
	{
		Params.Length = 0;
		SendCommand(CMD_DROP_GO, Params);
	}
	ReleaseIntroEvents();
	VisMgr = `XCOMVISUALIZATIONMGR;
	if (VisMgr != none)
	{
		VisMgr.EvaluateVisualizationState();
	}
	if (!bDrop)
	{
		// No drop of this mod's follows to take the black away.
		TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
		if (TacticalController != none)
		{
			TacticalController.ClientSetCameraFade(false);
		}
	}
	Say("Session: the mission goes on (" $ Why $ ") after "
		$ class'XComCoop_Util'.static.FormatSeconds(class'XComCoop_Util'.static.Now() - DropHeldSince) $ " s"
		$ (bDrop ? "; the drop from the Skyranger plays now" : ""));
	bOwnDropSkipped = false;
	bDropHeld = false;
}

/// Host: forgets a hold (a new map, the session's end). What was switched off belonged to the old map.
function ClearDropHold()
{
	bDropSkipWindow = false;
	bOwnDropSkipped = false;
	bDropHeld = false;
	bDropReadyHeard = false;
	bDropHoldStopAsked = false;
	bDropHoldDialogUp = false;
	HeldIntroEvents.Length = 0;
}

/// Host (CoopDropNow, the dialog's button): goes on without the client.
function StopDropHold()
{
	if (!bDropHeld)
	{
		Say("Session: no mission waits for " $ OtherName() $ " here");
		return;
	}
	bDropHoldStopAsked = true;
}

/// Host: the client's game is ready for the drop (CMD_DROP_READY).
function HandleDropReady()
{
	if (!bIsHost)
	{
		return;
	}
	if (!bDropHeld)
	{
		`log("Session: " $ OtherName() $ " is ready for the drop; no mission waits for it here",, 'XComCoop');
		return;
	}
	Say("Session: " $ OtherName() $ "'s game is ready for the drop from the Skyranger");
	bDropReadyHeard = true;
}

/// Host (BeginDropHold): switches the mission's intro events off before the rules start them
/// (PostCreateTacticalGame: TriggerGlobalEventClass), so that the intro begins when the drop does in both
/// games (ReleaseIntroEvents). They are found the way the game finds them (Actor.TriggerGlobalEventClass).
/// Only their paths are kept: no reference to the map's objects outlives the map.
function int HoldIntroEvents()
{
	local Sequence GameSeq;
	local array<SequenceObject> Found;
	local SequenceEvent IntroEvent;
	local int i;

	HeldIntroEvents.Length = 0;
	GameSeq = class'WorldInfo'.static.GetWorldInfo().GetGameSequence();
	if (GameSeq == none)
	{
		return 0;
	}
	GameSeq.FindSeqObjectsByClass(class'SeqEvent_OnTacticalMissionStartBlocking', true, Found);
	for (i = 0; i < Found.Length; i++)
	{
		IntroEvent = SequenceEvent(Found[i]);
		if (IntroEvent != none && IntroEvent.bEnabled)
		{
			IntroEvent.bEnabled = false;
			HeldIntroEvents.AddItem(PathName(IntroEvent));
		}
	}
	return HeldIntroEvents.Length;
}

/// Host (ReleaseDropHold): the intro's events on again, and started the way the rules start them.
function ReleaseIntroEvents()
{
	local WorldInfo World;
	local Sequence GameSeq;
	local array<SequenceObject> Found;
	local SequenceEvent IntroEvent;
	local int i;

	if (HeldIntroEvents.Length == 0)
	{
		return;
	}
	World = class'WorldInfo'.static.GetWorldInfo();
	GameSeq = World.GetGameSequence();
	if (GameSeq != none)
	{
		GameSeq.FindSeqObjectsByClass(class'SeqEvent_OnTacticalMissionStartBlocking', true, Found);
		for (i = 0; i < Found.Length; i++)
		{
			IntroEvent = SequenceEvent(Found[i]);
			if (IntroEvent != none && HeldIntroEvents.Find(PathName(IntroEvent)) != INDEX_NONE)
			{
				IntroEvent.bEnabled = true;
			}
		}
	}
	`log("Session: the mission's intro starts now (" $ HeldIntroEvents.Length $ " events)",, 'XComCoop');
	HeldIntroEvents.Length = 0;
	World.TriggerGlobalEventClass(class'SeqEvent_OnTacticalMissionStartBlocking', World);
}

/// Host: the dialog over the black screen while the mission waits, with a button that goes on without the
/// client. The game's own dialog for waiting (UIProgressDialogue); the screen calls back into this session.
function ShowDropHoldDialog()
{
	local XComPresentationLayerBase Pres;
	local UIProgressDialogue.TProgressDialogData Data;

	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres == none || bDropHoldDialogUp)
	{
		return;
	}
	Data.strTitle = Repl(strDropHoldTitle, "%PLAYER", OtherName());
	Data.strDescription = Repl(strDropHoldText, "%PLAYER", OtherName());
	Data.strAbortButtonText = Repl(strDropHoldButton, "%PLAYER", OtherName());
	Data.fnCallback = OnDropHoldDialogButton;
	Pres.UIProgressDialog(Data);
	bDropHoldDialogUp = true;
}

/// Host: the dialog's button (the screen has closed itself).
function OnDropHoldDialogButton()
{
	bDropHoldDialogUp = false;
	StopDropHold();
}

function CloseDropHoldDialog()
{
	local XComPresentationLayerBase Pres;

	if (!bDropHoldDialogUp)
	{
		return;
	}
	bDropHoldDialogUp = false;
	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres != none)
	{
		Pres.UICloseProgressDialog();
	}
}

/// Client: the host's mission waits for this game before the drop (CMD_DROP_HOLD, when it asked to watch).
function HandleDropHold()
{
	if (bIsHost)
	{
		return;
	}
	bHostHoldsDrop = true;
	Say("Session: " $ OtherName() $ "'s mission waits for this game before the drop from the Skyranger");
}

/// Client: the host says the drop begins (CMD_DROP_GO).
function HandleDropGo()
{
	if (bIsHost)
	{
		return;
	}
	bDropGoHeard = true;
	Say("Session: " $ OtherName() $ " says the drop from the Skyranger begins");
}

/// Client (XComCoop_WatchReplayMgr): the drop's film is in here, or this game shows no drop: the host's
/// mission need not wait any more. Once per mission; the host takes no notice when it does not wait.
function SendDropReady(string Why)
{
	local array<byte> Params;

	if (bIsHost || bDropReadySent || !class'XComCoop_Util'.static.IsConnected())
	{
		return;
	}
	bDropReadySent = true;
	Params.Length = 0;
	SendCommand(CMD_DROP_READY, Params);
	Say("Session: told " $ OtherName() $ " this game is ready for the drop (" $ Why $ ")");
}

/// Client (XComCoop_WatchReplayMgr.TickDropIn): does this game's drop wait for the host's word?
function bool DropWaitsForHost()
{
	return !bIsHost && bHostHoldsDrop && !bDropGoHeard;
}

/// Client (OnLoadedToStrategy): is the campaign that came lost? The host's game shows the loss as its
/// Avenger starts (XGGeoscape, with the aliens' victory: the film GP_Loss, then UIYouLose), a path this game
/// does not take: it loads the campaign as a save. So the same is shown here (TryShowLoss).
function NoteLossDue()
{
	local XComGameState_HeadquartersAlien AlienHQ;

	AlienHQ = XComGameState_HeadquartersAlien(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_HeadquartersAlien', true));
	bLossDue = !bIsHost && class'XComCoop_Config'.default.bClientGetsLoss && AlienHQ != none && AlienHQ.bAlienFullGameVictory;
	if (bLossDue)
	{
		Say("Session: the campaign from " $ OtherName() $ " is lost; the loss is shown here once the Avenger runs");
	}
}

/// Client (MirrorGuard): the game's loss, as the host's game shows it: the film, then the screen with the
/// campaign's numbers, from where the game goes back to the main menu.
function TryShowLoss()
{
	local XComHQPresentationLayer HQPres;
	local XComNarrativeMoment Moment;

	if (!bLossDue || !IsStrategyRunning())
	{
		return;
	}
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres == none || HQPres.m_kAvengerHUD == none || !HQPres.m_kAvengerHUD.bIsInited)
	{
		return;
	}
	bLossDue = false;
	Moment = XComNarrativeMoment(`CONTENT.RequestGameArchetype(LOSS_FILM));
	if (Moment == none)
	{
		Say("Session: the campaign is lost; the loss screen (the film was not found)");
		HQPres.UIYouLose();
		return;
	}
	Say("Session: the campaign is lost; the loss film, then the loss screen");
	HQPres.UINarrative(Moment, , OnLossFilmDone);
}

/// Client: the loss film is over (or was skipped).
function OnLossFilmDone()
{
	local XComHQPresentationLayer HQPres;

	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres != none)
	{
		HQPres.UIYouLose();
	}
}

/// Host (OnMapChanged, a timer on the Avenger after its own mission): listens again as soon as its Avenger
/// runs, before the screens after the mission (the Skyranger landing, the report), not after them
/// (OnBackFromMission). Then the client, which rode the Skyranger back (RideHome), loads the campaign and
/// sees its report while the host sees its own, not a minute later. On 06.12.2026 the client got its
/// report only when the host was back on the Avenger's overview.
function ListenWhenAvengerRuns()
{
	if (!bIsHost || SessionState != eCoopState_HostAway || !bHostInMission || bHosting || bTacticalHosting
		|| !class'XComCoop_Config'.default.bHostListensOnArrival || !class'XComCoop_Util'.static.IsInStrategy())
	{
		class'XComCoop_Timers'.static.Cancel(nameof(ListenWhenAvengerRuns), self);
		return;
	}
	if (!IsStrategyRunning())
	{
		return;
	}
	class'XComCoop_Timers'.static.Cancel(nameof(ListenWhenAvengerRuns), self);
	Say("Session: on the Avenger after the mission; listening for " $ OtherName() $ " before the screens after the mission");
	ResumeAfterMission();
}

/// Client (OnLoadedToStrategy): back on the Avenger from a mission in the host's game. The report comes
/// once the Avenger stands ready (TryShowAfterAction, from the guard).
function NoteAfterActionDue()
{
	bAfterActionPending = false;
	if (bIsHost || !bWatchingTactical || bHostNoAfterAction || !class'XComCoop_Config'.default.bClientGetsAfterAction)
	{
		return;
	}
	bAfterActionPending = true;
	AfterActionSince = class'XComCoop_Util'.static.Now();
	AfterActionSquad = MissionSquad;
}

/// Client (MirrorGuard, while a report is due): opens the game's after action report as a copy that
/// changes nothing (XComCoop_UIAfterAction), once the strategy game runs and no other screen is up.
/// The host's game has been through its own report by now, so the squad is read as it was before that
/// (FindAfterActionFrame). Nothing to show, or the Avenger busy for AfterActionWaitSeconds: no report.
function TryShowAfterAction()
{
	local XComHQPresentationLayer HQPres;
	local XComCoop_UIAfterAction Report;
	local float Waited;
	local int Frame;

	if (!bAfterActionPending)
	{
		return;
	}
	if (bIsHost || SessionState != eCoopState_InCampaign || bLocalMission)
	{
		bAfterActionPending = false;
		return;
	}
	Waited = class'XComCoop_Util'.static.Now() - AfterActionSince;
	if (Waited < 0 || Waited > class'XComCoop_Config'.default.AfterActionWaitSeconds)
	{
		// (Below zero: a new map since, and its clock started again.)
		bAfterActionPending = false;
		Say("Session: the Avenger did not stand ready for the after action report; left out");
		return;
	}
	if (!IsStrategyRunning())
	{
		return;
	}
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres == none || HQPres.ScreenStack == none || HQPres.m_kAvengerHUD == none || !HQPres.m_kAvengerHUD.bIsInited
		|| UIFacilityGrid(HQPres.ScreenStack.GetCurrentScreen()) == none)
	{
		return;
	}
	bAfterActionPending = false;
	Frame = FindAfterActionFrame();
	if (Frame <= 0)
	{
		Say("Session: the campaign from " $ OtherName() $ " does not have the squad as it came home; no after action report");
		return;
	}
	Say("Session: the after action report of the mission, with the squad as in the host's index " $ Frame);
	Report = HQPres.Spawn(class'XComCoop_UIAfterAction', HQPres);
	Report.PastFrame = Frame;
	HQPres.ScreenStack.Push(Report);
	`XSTRATEGYSOUNDMGR.PlayAfterActionMusic();
}

/// Client: the history index at which the headquarters still had the squad as it came home and the
/// mission it came from: the frame before the host's game took the dead and the wounded out of the squad
/// (XComGameStateContext_StrategyGameRule.RemoveInvalidSoldiersFromSquad, a change named "After Action"
/// that holds the headquarters; the game's report makes it when its player continues). The newest such
/// change within AfterActionSearchFrames; 0 when there is none, or when the squad before it is not this
/// mission's.
function int FindAfterActionFrame()
{
	local XComGameStateHistory History;
	local XComGameState GameState;
	local XComGameStateContext_ChangeContainer Change;
	local XComGameState_HeadquartersXCom XComHQ, Past;
	local int i, Oldest, Found;
	local bool bOurs;

	History = `XCOMHISTORY;
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	if (XComHQ == none)
	{
		return 0;
	}
	if (XComHQ.MissionRef.ObjectID != 0 && XComHQ.Squad.Length > 0)
	{
		// The host's game is still in its post-mission screens (it listens as soon as its Avenger runs:
		// ListenWhenAvengerRuns): the squad as it came home is the one there now.
		return History.GetCurrentHistoryIndex();
	}
	Oldest = Max(1, History.GetCurrentHistoryIndex() - class'XComCoop_Config'.default.AfterActionSearchFrames);
	for (i = History.GetCurrentHistoryIndex(); i >= Oldest && Found == 0; i--)
	{
		GameState = History.GetGameStateFromHistory(i);
		if (GameState == none)
		{
			// Archived: nothing older can be read.
			break;
		}
		Change = XComGameStateContext_ChangeContainer(GameState.GetContext());
		if (Change != none && Change.ChangeInfo == AFTER_ACTION_CHANGE && GameState.GetGameStateForObjectID(XComHQ.ObjectID) != none)
		{
			Found = i;
		}
	}
	if (Found <= 1)
	{
		return 0;
	}
	Past = XComGameState_HeadquartersXCom(History.GetGameStateForObjectID(XComHQ.ObjectID, , Found - 1));
	if (Past == none || Past.Squad.Length == 0)
	{
		return 0;
	}
	// An older mission's report, should this one's not be in the campaign that came.
	bOurs = AfterActionSquad.Length == 0;
	for (i = 0; i < Past.Squad.Length && !bOurs; i++)
	{
		bOurs = AfterActionSquad.Find(Past.Squad[i].ObjectID) != INDEX_NONE;
	}
	return bOurs ? Found - 1 : 0;
}

/// Client (XComCoop_UIAfterAction, when it closes): the loot screen that follows the report on the host,
/// as a copy that only lists what came home (XComCoop_UILootRecovered), with the headquarters as it was
/// before the host's report (PastFrame). False when the mission brought nothing home or it is turned off;
/// the report then puts the Avenger back itself.
function bool ShowClientLoot(int PastFrame)
{
	local XComHQPresentationLayer HQPres;
	local XComGameState_HeadquartersXCom XComHQ, Past;
	local XComCoop_UILootRecovered Loot;

	if (bIsHost || !class'XComCoop_Config'.default.bClientGetsLootScreen || PastFrame <= 0)
	{
		return false;
	}
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	if (HQPres == none || HQPres.ScreenStack == none || XComHQ == none)
	{
		return false;
	}
	Past = XComGameState_HeadquartersXCom(`XCOMHISTORY.GetGameStateForObjectID(XComHQ.ObjectID, , PastFrame));
	if (Past == none || Past.LootRecovered.Length == 0)
	{
		Say("Session: the mission brought no loot home (index " $ PastFrame $ "); no loot screen");
		return false;
	}
	Loot = HQPres.Spawn(class'XComCoop_UILootRecovered', HQPres);
	Loot.PastFrame = PastFrame;
	HQPres.ScreenStack.Push(Loot, HQPres.Get3DMovie());
	Say("Session: the loot screen of the mission, " $ Past.LootRecovered.Length $ " things, as in the host's index " $ PastFrame);
	return true;
}

/// Client: its own screens after a mission in the host's game are up or still to come (the report, the
/// loot). The host's popups wait for them, as on the host, where they come after its own (ShowPendingPopups).
function bool ClientPostMissionScreensUp()
{
	local XComHQPresentationLayer HQPres;

	if (bIsHost)
	{
		return false;
	}
	if (bAfterActionPending)
	{
		return true;
	}
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	return HQPres != none && HQPres.ScreenStack != none
		&& (HQPres.ScreenStack.HasInstanceOf(class'XComCoop_UIAfterAction') || HQPres.ScreenStack.HasInstanceOf(class'XComCoop_UILootRecovered'));
}

/// Client (XComCoop_UIAfterAction): its player pressed the promote button on a soldier in the report.
function NoteAfterActionPromote()
{
	ShowBanner(strAfterActionTitle, strAfterActionPromote, eUIState_Normal);
}

/// Client (XComCoop_UIAfterAction): the report closed and the Avenger is back.
function OnAfterActionClosed()
{
	Say("Session: the after action report closed");
	// What the Avenger shows was drawn before the report took the camera.
	bScreenRefreshPending = true;
}

/// Client, while the host is away: connects to the host again (same address or Steam ID).
/// When it gets through, the host sends the campaign with the mission's results. If the host
/// does not answer, the game returns to the main menu by itself, where JOIN works again.
/// Phase 4, back from its own mission (ClientAway): tries again to bring the results over.
function Rejoin()
{
	if (!bIsHost && SessionState == eCoopState_ClientAway)
	{
		ReturnFromMission();
		return;
	}
	if (bIsHost || SessionState != eCoopState_HostAway)
	{
		return;
	}
	Say("Session: joining " $ OtherName() $ " again");
	StopMirroring();
	Problems.Length = 0;
	Warnings.Length = 0;
	// bHostInMission and the mission's soldiers stay until the host answers (HandlePlayerJoined):
	// a REJOIN without an answer goes back to waiting for the mission (EnterLostConnection).
	bCompatSent = false;
	Connect();
}

/// The main menu has loaded (XComCoop_UIShellListener). A connection attempt that failed
/// brought the game back here by itself and took the retry timer with it, so the session would
/// still say "connecting". A client that watched and is now here has left the campaign.
function OnShellLoaded()
{
	if (bIsHost || class'XComCoop_Util'.static.IsConnected())
	{
		return;
	}
	if (bReturningFromMission || SessionState == eCoopState_ClientAway)
	{
		// Phase 4: the attempt to bring the mission's results back failed, and the game left the
		// campaign. The autosave (ReturnFromMission) has them, if the player has autosave on.
		Say("Session: back in the main menu before the mission's results reached " $ OtherName());
		Problems.AddItem(Repl(strMissionReturnMenu, "%PLAYER", OtherName()));
		Leave(true);
		class'XComCoop_UILobby'.static.Open();
		return;
	}
	if (SessionState == eCoopState_Connecting)
	{
		Say("Session: the connection attempt failed and the game returned to the main menu");
		Problems.AddItem(bOverIP ? Repl(strConnectFailedIP, "%ADDRESS", HostAddress) : strConnectFailed);
		Leave(true);
		class'XComCoop_UILobby'.static.Open();
	}
	else if (SessionState == eCoopState_InCampaign || SessionState == eCoopState_HostAway)
	{
		Say("Session: back in the main menu without a connection; the session ends");
		Problems.AddItem(strConnectionLost);
		Leave(true);
	}
}

// --- Phase 5, step 1: the client watches the host's mission ------------------------------------
//
// DESIGN.md, phase 5. The host plays its mission with the game's own rules. Once it is under way,
// the host listens again (StartMissionServer); the client on the Avenger finds it by itself
// (AutoRejoin), learns from the version check that the host is in a mission, and stays on the
// Avenger connected, keeping what its player does as before (LinkToHostMission). WATCH MISSION
// (RequestWatch) asks for the mission from the game's transition map (OpenWatchMap): the host
// sends its history, the mission so far, and the client opens its map (OpenTacticalWatch). The game
// builds the map from the history as for a tactical save, then this mod's replay manager takes over
// (OnTacticalLoaded) and plays the host's new game states as they arrive (XComCoop_WatchReplayMgr,
// mirroring as on the Avenger). The client runs no rules and gives no orders yet. When the host's summary shows, the host closes
// the connection before going back to the Avenger (EndMissionServer); the client stays in the
// mission until the host is back, then joins again and gets the campaign as after any host
// mission (EndTacticalWatch).

/// Host (X2EventListener_XComCoop: OnTacticalBeginPlay, PlayerTurnBegun): its mission is under
/// way. Listens there, so the client can connect and watch.
function StartMissionServer()
{
	if (!bIsHost || bHosting || bTacticalHosting || SessionState != eCoopState_HostAway || !bHostInMission
		|| !class'XComCoop_Config'.default.bHostListensDuringMission || !class'XComCoop_Util'.static.IsInTactical())
	{
		return;
	}
	if (!StartServer())
	{
		Say("Session: could not listen during the mission; " $ OtherName() $ " joins again after it");
		return;
	}
	bHosting = true;
	bTacticalHosting = true;
	bMissionOverSent = false;
	bMissionEnded = false;
	bCompatSent = false;
	MissionStartedAt = class'XComCoop_Util'.static.Now();
	// A new map: what the client missed on the one before is too late now.
	MissedFilms.Length = 0;
	ClearTurnVotes();
	Say("Session: listening during the mission; " $ OtherName() $ " can connect and " $ (bTogetherMission ? "play its soldiers" : "watch"));
	SetState(eCoopState_WaitingForPlayer);
	if (bTogetherMission)
	{
		// Step 4: the squad is shared from the first turn. The other player's soldiers wait for it
		// while its game loads the mission (ClientUnitsReserved).
		AssignClientUnits();
	}
}

/// Host (X2EventListener_XComCoop: TacticalGameEnd): the mission is over. A client that watches
/// gets the last of it; the connection closes when the summary shows (EndMissionServer).
function OnTacticalGameEnded()
{
	if (!bIsHost || !bTacticalHosting)
	{
		return;
	}
	Say("Session: our mission is over");
	bMissionEnded = true;
	SendMissionOver();
}

function SendMissionOver()
{
	local array<byte> Params;

	if (bMissionOverSent || !class'XComCoop_Util'.static.IsConnected())
	{
		return;
	}
	bMissionOverSent = true;
	Params.Length = 0;
	SendCommand(CMD_MISSION_OVER, Params);
}

/// Host (XComCoop_UIMissionSummaryListener, OnInit): the summary is on screen. The connection stays open
/// until it goes (EndMissionServer), so that what the mission did last reaches the client: its last
/// frames, with the one that ends the battle. On 06.12.2026 the connection closed as the summary showed,
/// 8.5 s after the last update had gone out; the frames since never came, and the client could not say
/// how the mission ended. With bHostKeepsMissionOpenOnSummary off it closes here, as before.
function OnMissionSummaryShown()
{
	if (!bIsHost || !bTacticalHosting)
	{
		return;
	}
	SendMissionOver();
	if (!class'XComCoop_Config'.default.bHostKeepsMissionOpenOnSummary)
	{
		EndMissionServer();
		return;
	}
	Say("Session: the mission's summary is on screen; the last of the mission goes to " $ OtherName() $ " before the connection closes");
	if (`XCOMHISTORY.GetCurrentHistoryIndex() > ClientHasIndex)
	{
		bMirrorDirty = true;
	}
	MirrorSendNow();
}

/// Host (XComCoop_UIMissionSummaryListener, OnRemoved): the summary goes, and the travel back to the
/// Avenger comes next. No connection may be open then, as at the start of a mission (27.11.2026).
/// Back to HostAway, so the Avenger listens again as in phase 4 (OnBackFromMission).
function EndMissionServer()
{
	if (!bIsHost || !bTacticalHosting)
	{
		return;
	}
	SendMissionOver();
	// The state first, so the closed callback that Disconnect sets off leaves it at that.
	bTacticalHosting = false;
	StopMirroring();
	bHosting = false;
	bClientLoading = true;
	SetState(eCoopState_HostAway);
	`XCOMNETMANAGER.Disconnect();
	Say("Session: connection closed before going back to the Avenger");
}

/// Host: the client wants to watch the mission. It gets the history with the mission so far
/// (SendCampaign sends it as a mission here), then the new game states as on the Avenger.
function HandleWatchRequest()
{
	local array<byte> Params;

	if (!bIsHost || !bTacticalHosting || SessionState != eCoopState_Ready)
	{
		Say("Session: " $ OtherName() $ " asked to watch, but not now (state " $ StateName() $ ")");
		return;
	}
	if (bMissionEnded)
	{
		// The travel back to the Avenger comes next, and the connection closes for it
		// (EndMissionServer). On 02.12.2026 the client was sent a mission that had ended 3 s before,
		// and was loading its map when the connection closed.
		Say("Session: " $ OtherName() $ " asked to watch, but our mission is over");
		Params.Length = 0;
		SendCommand(CMD_MISSION_OVER, Params);
		bMissionOverSent = true;
		return;
	}
	Say("Session: " $ OtherName() $ " wants to watch the mission");
	MirrorResyncs = 0;
	if (bDropHeld)
	{
		// Before the mission: the drop waits for the client's game (see "the drop from the Skyranger for both").
		Params.Length = 0;
		SendCommand(CMD_DROP_HOLD, Params);
	}
	// Before the mission: the client may still be in the Skyranger.
	SendMissionImage();
	SendCampaign();
}

/// Client (CheckCompat): the host answered from its mission. Waits on the Avenger as while the host
/// is away (what the player does is kept, HostAway), but connected; WATCH MISSION loads it here.
/// Back from watching after a lost connection, while the host is still in it: watches again.
function LinkToHostMission()
{
	// The host says it is in a mission. Should that one be over already, it says so again when it is
	// asked for the mission (HandleWatchRequest).
	bMissionOverHeard = false;
	if (bWatchingTactical || bWatchMapPending)
	{
		Say("Session: " $ OtherName() $ " is still in the mission; watching again");
		bHostMissionLink = true;
		bClosedConnectionCleared = false;
		SetState(eCoopState_HostAway);
		SendWatchRequest();
		return;
	}
	if (!class'XComCoop_Util'.static.IsInStrategy())
	{
		// From the main menu there is no Avenger to wait on (a later step).
		Say("Session: " $ OtherName() $ " is on a mission; joining comes when it is back on the Avenger");
		Problems.AddItem(Repl(strWatchFromMenu, "%PLAYER", OtherName()));
		Leave(true);
		return;
	}
	bHostMissionLink = true;
	bHostInMission = true;
	bConnectionLost = false;
	bClosedConnectionCleared = false;
	// The Avenger's guard as during a host mission (HandleHostMission, EnterLostConnection);
	// bMirrorReady first, or the guard's first run would tell the host this client arrived.
	bMirrorReady = true;
	SetState(eCoopState_HostAway);
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.MirrorGuardSeconds, true, nameof(MirrorGuard), self);
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.ClientTimeFreezeSeconds, true, nameof(FreezeClientTime), self);
	EnsureHeartbeat();
	Say("Session: " $ OtherName() $ " is on a mission and listens there; staying on the Avenger, connected");
	if (bJoinHostMission && IsStrategyRunning())
	{
		// Step 4: the mission was started together, so this game goes there by itself. What the player
		// did on the Avenger meanwhile is kept (QueuedRequests) and goes to the host after the mission.
		bJoinHostMission = false;
		Say("Session: the mission is for both players; loading it here");
		ShowBanner(strMissionTitle, Repl(strTogetherJoining, "%PLAYER", OtherName()), eUIState_Good);
		OpenWatchMap();
	}
	else if (bWatchRequested)
	{
		SendWatchRequest();
	}
	else
	{
		ShowBanner(strMissionTitle, Repl(strWatchOffer, "%PLAYER", OtherName()), eUIState_Normal);
	}
	NotifyChanged();
}

/// Client: WATCH MISSION on the co-op screen, or CoopWatchMission in the console.
function RequestWatch()
{
	if (bIsHost)
	{
		return;
	}
	if (bWatchingTactical || bTacticalWatch)
	{
		Say("Session: already watching " $ OtherName() $ "'s mission");
		return;
	}
	if (!class'XComCoop_Config'.default.bHostListensDuringMission || !bHostMissionLink || SessionState != eCoopState_HostAway
		|| !class'XComCoop_Util'.static.IsConnected() || bWatchMapPending)
	{
		Say("Session: WATCH needs " $ OtherName() $ " on a mission and this game connected to it (state " $ StateName()
			$ ", connected to the mission " $ bHostMissionLink $ ")");
		ShowBanner(strMissionTitle, Repl(strWatchNotPossible, "%PLAYER", OtherName()), eUIState_Warning);
		return;
	}
	OpenWatchMap();
}

/// Client: leaves the Avenger before the host's mission comes. The host's history must not arrive
/// while the Avenger runs: on 02.12.2026 the strategy game crashed within a frame of it (a native
/// null read): the mission's start state is the newest one, so the campaign's objects are no longer
/// found. The main menu cannot wait for it either: it closes every connection when it opens
/// (UIShell.OnInit). So the client waits on the game's transition map, the dropship between the
/// Avenger and a mission, where the game starts no battle (XComTacticalGRI.StartMatch,
/// bDropshipLaunch). The request goes out in the same frame as the map change: the host's history
/// takes several frames to arrive, and the map changes at the start of the next one.
function OpenWatchMap()
{
	local PlayerController PC;
	local string MapName;

	MapName = `MAPS.GetTransitionMap();
	PC = class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController();
	if (MapName == "" || PC == none)
	{
		Say("Session: cannot watch: no transition map to wait on");
		ShowBanner(strMissionTitle, Repl(strWatchFailed, "%PLAYER", OtherName()), eUIState_Warning);
		return;
	}
	// The Avenger's guard and frozen clock end with its map; the connection stays.
	StopMirroring();
	bWatchMapPending = true;
	SendWatchRequest();
	Say("Session: waiting for " $ OtherName() $ "'s mission on the transition map: open " $ MapName $ WATCH_GAME_OPTION);
	NoteOwnTransition();
	PC.ConsoleCommand("open " $ MapName $ WATCH_GAME_OPTION);
}

/// Client: this game is about to open the transition map as a waiting room. From here GlobalTick
/// watches the wait (WatchOwnTransition).
function NoteOwnTransition()
{
	bOwnTransition = true;
	bOwnTransitionSeen = false;
	OwnTransitionSeconds = 0;
}

/// Client (GlobalTick, every frame while this game is on its way to the transition map or waits on
/// it): the transition map has no HUD and no pause menu, so a wait there that never ends is a loading
/// screen the player can only get out of by closing the game. On 02.12.2026 a client's game stood for
/// two minutes at the end of the host's mission and then was gone; what its screen showed is not
/// known, but nothing here may end that way.
/// - The session ended while this game stood there, or on its way there (the connection was lost
///   in the frame the map was opened): back to the main menu, where the co-op screen says why.
/// - No word from the host for TransitionMapWaitSeconds (NoteHeard starts the count again): the
///   same. The waits that end well are short (a mission or a campaign on its way, some seconds),
///   except one: a request to watch that came as the mission ended waits there, without a connection,
///   until the host is back on the Avenger.
function WatchOwnTransition(float DeltaTime)
{
	local float Limit;

	OwnTransitionSeconds += DeltaTime;
	if (!IsOnTransitionMap())
	{
		if (bOwnTransitionSeen || OwnTransitionSeconds >= class'XComCoop_Config'.default.TransitionMapArriveSeconds)
		{
			// Left it for the mission or the Avenger; or it never opened.
			bOwnTransition = false;
			bOwnTransitionSeen = false;
		}
		return;
	}
	if (!bOwnTransitionSeen)
	{
		bOwnTransitionSeen = true;
		OwnTransitionSeconds = 0;
	}
	if (!IsActive())
	{
		`log("Session: on the transition map without a session; back to the main menu",, 'XComCoop');
		LeaveTransitionMap();
		return;
	}
	if (bSkyrangerScenePending)
	{
		// Phase 5: here as the Skyranger on the way to the host's mission.
		TrySkyrangerScene();
	}
	// In the Skyranger the host is silent for as long as its game loads the mission, and that has its own limit.
	Limit = bSkyrangerRide ? class'XComCoop_Config'.default.SkyrangerWaitSeconds : class'XComCoop_Config'.default.TransitionMapWaitSeconds;
	if (Limit > 0 && OwnTransitionSeconds >= Limit)
	{
		Say("Session: waited " $ class'XComCoop_Util'.static.FormatSeconds(OwnTransitionSeconds) $ " s on the transition map (state "
			$ StateName() $ ") and nothing came; giving up");
		Problems.AddItem(strConnectionLost);
		Leave(true);
		LeaveTransitionMap();
	}
}

/// Client (X2DownloadableContentInfo_XComCoop.OnLoadedSavedGameToTactical, near the end of the
/// game's LoadTacticalGame): the host's mission is on screen as in its newest frame. This mod's
/// replay manager takes over and starts, so the game's own ruleset goes to PerformingReplay next
/// (X2TacticalGameRuleset.GetNextTurnPhase: LoadTacticalGame with a replay running), where it runs no
/// turns and no AI. The game type cannot be this mod's own: XComGameInfo.SetGameType ignores any
/// "game=" it does not know (02.12.2026, the battle started from the old campaign instead).
function OnTacticalLoaded()
{
	local XComTacticalGRI GRI;
	local XComCoop_WatchReplayMgr ReplayMgr;

	if (bIsHost || !bTacticalWatch)
	{
		return;
	}
	GRI = XComTacticalGRI(class'WorldInfo'.static.GetWorldInfo().GRI);
	if (GRI == none)
	{
		Say("Session: WARNING no tactical GRI after the mission loaded");
		return;
	}
	ReplayMgr = XComCoop_WatchReplayMgr(GRI.ReplayMgr);
	if (ReplayMgr == none)
	{
		// The game's own one stays as it is; nothing asks for it but through the GRI.
		ReplayMgr = GRI.Spawn(class'XComCoop_WatchReplayMgr', GRI);
		GRI.ReplayMgr = ReplayMgr;
	}
	if (ReplayMgr != none)
	{
		ReplayMgr.StartWatching();
	}
	OnWatchStarted(ReplayMgr != none);
}

function SendWatchRequest()
{
	local array<byte> Params;

	bWatchRequested = true;
	// The host says again whether its mission waits for this game before the drop (CMD_DROP_HOLD).
	bHostHoldsDrop = false;
	bDropGoHeard = false;
	bDropReadySent = false;
	Params.Length = 0;
	SendCommand(CMD_WATCH, Params);
	Say("Session: asked " $ OtherName() $ " to show the mission");
	ShowBanner(strWatchTitle, Repl(strWatchLoading, "%PLAYER", OtherName()), eUIState_Normal);
	NotifyChanged();
}

/// Client (EnterCampaign): the host's mission is in the history, on the transition map (OpenWatchMap)
/// or in the mission watched before (watching again after a lost connection). Opens its map, the way
/// the game loads a tactical save: no start state on top, so XComTacticalGRI.InitBattle goes to
/// LoadGame, and LoadTacticalGame builds the map from the battle data. Then OnTacticalLoaded.
/// Never from the Avenger: the mission's history must not be there while the strategy game runs.
function OpenTacticalWatch()
{
	local XComGameState_BattleData BattleData;
	local PlayerController PC;
	local string Command;

	// The Skyranger's scene, should it not be up yet, has nothing to show on the map that comes now.
	bSkyrangerScenePending = false;
	BattleData = XComGameState_BattleData(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_BattleData', true));
	PC = class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController();
	if (BattleData == none || BattleData.MapData.PlotMapName == "" || PC == none)
	{
		// The campaign here was replaced by the mission's history; this game cannot go on with it.
		Say("Session: the history from " $ OtherName() $ " has no mission map; cannot watch");
		Problems.AddItem(Repl(strWatchFailed, "%PLAYER", OtherName()));
		Leave(true);
		if (PC != none)
		{
			PC.ConsoleCommand("disconnect");
		}
		return;
	}
	if (class'XComCoop_Config'.default.bWatchAsStandardLoad && !class'XComCoop_Util'.static.PrepareStandardLoad())
	{
		Say("Session: cannot open the mission: this PC has no saves, and the game needs one to load from");
		Problems.AddItem(strNeedSave);
		Leave(true);
		PC.ConsoleCommand("disconnect");
		return;
	}
	Command = "open " $ BattleData.MapData.PlotMapName $ WATCH_GAME_OPTION
		$ (class'XComCoop_Config'.default.bWatchAsStandardLoad ? WATCH_LOAD_OPTION : "");
	Say("Session: opening " $ OtherName() $ "'s mission: " $ Command $ " (standard load " $ class'XComCoop_Config'.default.bWatchAsStandardLoad $ ")");
	PlayMissionMovie(true);
	PC.ConsoleCommand(Command);
}

/// Client (OnTacticalLoaded): the host's mission is on screen as in its newest frame and plays from
/// here. Tells the host, which starts sending changes.
function OnWatchStarted(bool bReplayReady)
{
	local array<byte> Params;
	local string Fp;

	if (bIsHost || !bTacticalWatch)
	{
		return;
	}
	bTacticalWatch = false;
	bWatchingTactical = true;
	bWatchRequested = false;
	bSkyrangerRide = false;
	bSkyrangerScenePending = false;
	bMissionOverHeard = false;
	bEndFrameIn = false;
	bWatchOverShown = false;
	bReceivingMirror = false;
	WatchOwnStates = 0;
	// Step 2: the host says which soldiers are this player's when it hears of the arrival.
	OwnedUnitIDs.Length = 0;
	LentToMeIDs.Length = 0;
	LentFromMeIDs.Length = 0;
	HostVoices.Length = 0;
	OwnVoiceKeys.Length = 0;
	OwnVoicePaths.Length = 0;
	OwnVoiceTimes.Length = 0;
	bOrderPending = false;
	OrderResultIndex = 0;
	OrderSourceID = 0;
	MoveResetUnitID = 0;
	TurnScanSize = 0;
	TurnScanCount = 0;
	PanelPickID = 0;
	bKeysLogged = false;
	// Step 3: the host says where the turn stands when it hears of the arrival (CMD_TURN_STATE).
	ClearTurnVotes();
	// The host's last frame, as it came (HandleReceiveHistory). Whatever the load added here after it
	// is this game's own and goes before the host's first update (DropOwnWatchStates).
	SyncedIndex = ReceivedHistoryIndex > 0 ? ReceivedHistoryIndex : `XCOMHISTORY.GetNumGameStates() - 1;
	// The game state that ends the battle is looked for among what comes from here on (MissionEndFrameIn);
	// the host does not send a mission that has ended (HandleWatchRequest).
	EndScanIndex = SyncedIndex;
	if (`XCOMHISTORY.GetNumGameStates() - 1 > SyncedIndex)
	{
		Say("Session: the load added " $ (`XCOMHISTORY.GetNumGameStates() - 1 - SyncedIndex) $ " game states of its own after the host's index " $ SyncedIndex);
	}
	ExaminedUntil = SyncedIndex;
	PendingUntil = 0;
	MirrorReceived = 0;
	bMirrorReady = true;
	SetState(eCoopState_InCampaign);
	Say("Session: " $ OtherName() $ "'s mission is on screen, index " $ SyncedIndex $ ", netmode "
		$ int(class'WorldInfo'.static.GetWorldInfo().NetMode) $ (bReplayReady ? "" : "; WARNING the replay manager is not this mod's"));
	if (!class'XComCoop_Util'.static.IsConnected())
	{
		// Lost while loading.
		EndTacticalWatch();
		return;
	}
	`XCOMHISTORY.UnRegisterOnNewGameStateDelegate(HandleWatchNewGameState);
	`XCOMHISTORY.RegisterOnNewGameStateDelegate(HandleWatchNewGameState);
	Fp = WatchFingerprint();
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(Fp, Params);
	SendCommand(CMD_ARRIVED, Params);
	EnsureHeartbeat();
	Say("Session: watching " $ OtherName() $ "'s mission, fingerprint " $ Fp);
	ShowBanner(strWatchTitle, Repl(strWatchStarted, "%PLAYER", OtherName()), eUIState_Good);
	NotifyChanged();
}

/// Client while watching: a game state added here. The host's come in its updates (between
/// CMD_MIRROR and the partial history); any other is this game's own. Logged, to learn what the
/// game does by itself while it only shows, and dropped before the next update (DropOwnWatchStates).
function HandleWatchNewGameState(XComGameState NewGameState)
{
	if (bIsHost || !bWatchingTactical || bReceivingMirror || NewGameState == none)
	{
		return;
	}
	WatchOwnStates++;
	`log("Session: own game state while watching, index " $ NewGameState.HistoryIndex $ ": "
		$ (NewGameState.GetContext() != none ? NewGameState.GetContext().SummaryString() : "?"),, 'XComCoop');
}

/// Client while watching: takes out game states of its own after the host's last frame, so the
/// host's update lands right after that frame. The replay goes on from there.
function DropOwnWatchStates()
{
	local XComGameStateHistory History;
	local XComCoop_WatchReplayMgr ReplayMgr;
	local int Count;

	History = `XCOMHISTORY;
	Count = History.GetNumGameStates() - 1 - SyncedIndex;
	if (Count <= 0)
	{
		return;
	}
	ReplayMgr = GetWatchReplayMgr();
	if (ReplayMgr != none)
	{
		ReplayMgr.RewindTo(SyncedIndex);
	}
	History.ObliterateGameStatesFromHistory(Count);
	MirrorRolledBack += Count;
	Say("Session: dropped " $ Count $ " own game states while watching, back at index " $ SyncedIndex);
}

/// Client while watching (the game's network layer hands over a single game state): one frame of the
/// host's trial (MirrorSend). The game's multiplayer lobby gets a player's loadout this way and leaves
/// the game state as it is handed over, so this mod adds it to the history itself; should the game
/// have added it already, the history has grown and it is left at that. Every frame must land on the
/// index the host has it at. The first one of each update is written to the log as it came.
function HandleReceiveGameState(XComGameState GameState)
{
	local XComGameStateHistory History;
	local int Before, After;

	NoteHeard();
	if (bIsHost || SessionState != eCoopState_InCampaign || !bWatchingTactical || !bReceivingMirror || FrameSyncCount <= 0 || bFrameSyncBroken)
	{
		`log("Session: a single game state came that no update here waits for; left alone",, 'XComCoop');
		return;
	}
	History = `XCOMHISTORY;
	Before = History.GetNumGameStates();
	if (FrameSyncGot == 0)
	{
		`log("Session: the first single frame of an update: " $ (GameState == none ? "none" : "index " $ GameState.HistoryIndex $ ", "
			$ GameState.GetNumGameStateObjects() $ " objects, " $ (GameState.GetContext() != none ? string(GameState.GetContext().Class.Name) : "no context"))
			$ "; the history has " $ Before $ " frames, the frame belongs at index " $ FrameSyncFirst,, 'XComCoop');
	}
	if (GameState == none)
	{
		bFrameSyncBroken = true;
	}
	else if (Before == FrameSyncFirst + FrameSyncGot)
	{
		History.AddGameStateToHistory(GameState);
	}
	After = History.GetNumGameStates();
	FrameSyncGot++;
	if (After != FrameSyncFirst + FrameSyncGot)
	{
		Say("Session: single frame " $ FrameSyncGot $ " of " $ FrameSyncCount $ " did not land where it belongs: the history went from "
			$ Before $ " to " $ After $ " frames");
		bFrameSyncBroken = true;
	}
	if (bFrameSyncBroken || FrameSyncGot >= FrameSyncCount)
	{
		HandleWatchUpdate();
	}
}

/// Client while watching (GlobalTick, every frame while an update is on its way): what the game's
/// network layer holds of it so far, to tell the time on the line from the time this game spends putting
/// the update in (HandleWatchUpdate tells the host).
function WatchIncomingUpdate()
{
	local XComGameStateNetworkManager NetMgr;
	local int Bytes, i;

	NetMgr = `XCOMNETMANAGER;
	for (i = 0; i < NetMgr.InGameData.Length; i++)
	{
		Bytes += NetMgr.InGameData[i].GameStateRaw.Length;
	}
	if (Bytes != MirrorInBytes)
	{
		MirrorInBytes = Bytes;
		MirrorInMaxBytes = Max(MirrorInMaxBytes, Bytes);
		MirrorInLastMs = DayMs();
	}
}

/// Client while watching: the host's update is in the history. The replay plays it; confirms it.
function HandleWatchUpdate()
{
	local array<byte> Params;
	local string Fp;
	local int Index, WaitMs, HitchMs, TransferMs, FrameResult;

	// -1 = the word that an update was on its way never came before it.
	WaitMs = (bReceivingMirror && MirrorWordMs >= 0) ? MsSince(MirrorWordMs) : -1;
	// How long this frame had run when the update was in (from the last GlobalTick, so at most one
	// frame too long), and when the network layer last got more of it, counted from the word.
	HitchMs = WatchTickMs > 0 ? MsSince(WatchTickMs) : -1;
	TransferMs = (WaitMs >= 0 && MirrorInLastMs >= 0) ? WaitMs - MsSince(MirrorInLastMs) : -1;
	FrameResult = FrameSyncCount <= 0 ? 0 : ((bFrameSyncBroken || FrameSyncGot < FrameSyncCount) ? -1 : 1);
	MirrorWordMs = -1;
	bReceivingMirror = false;
	UpdateArrived();
	if (SessionState != eCoopState_InCampaign)
	{
		Say("Session: ignored a mission update in state " $ StateName());
		return;
	}
	Index = `XCOMHISTORY.GetNumGameStates() - 1;
	`log("Session: mission update " $ (MirrorReceived + 1) $ " arrived, index " $ SyncedIndex $ " -> " $ Index
		$ ", " $ WaitMs $ " ms after the word that it was on its way (this frame had run " $ HitchMs $ " ms; "
		$ MirrorInMaxBytes $ " bytes seen on their way, the last " $ TransferMs $ " ms after the word)"
		$ (FrameResult == 0 ? "" : (FrameResult > 0 ? ", as " $ FrameSyncGot $ " single frames" : ", single frames FAILED after " $ FrameSyncGot))
		$ NetBaseInfo(`XCOMNETMANAGER),, 'XComCoop');
	SyncedIndex = Index;
	ExaminedUntil = Index;
	MirrorReceived++;
	// Only the number of frames in a mission (MirrorFingerprint says why).
	Fp = "frames=" $ (Index + 1);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Index, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(Fp, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(WaitMs, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(HitchMs, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(TransferMs, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(MirrorInMaxBytes, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(FrameResult, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(FrameSyncGot, Params);
	SendCommand(CMD_MIRROR_ACK, Params);
	FrameSyncCount = 0;
	NotifyChanged();
}

/// Client while watching: the fingerprint of the whole history. The replay keeps the history's
/// current index at the frame on screen, which can be behind what has arrived.
function string WatchFingerprint()
{
	local XComGameStateHistory History;
	local XComCoop_WatchReplayMgr ReplayMgr;
	local string Fp;

	History = `XCOMHISTORY;
	ReplayMgr = GetWatchReplayMgr();
	if (ReplayMgr == none || !ReplayMgr.bInReplay)
	{
		return class'XComCoop_Util'.static.HistoryFingerprint(History);
	}
	History.SetCurrentHistoryIndex(-1);
	Fp = class'XComCoop_Util'.static.HistoryFingerprint(History);
	History.SetCurrentHistoryIndex(ReplayMgr.GetFrame());
	return Fp;
}

/// Client: the host's mission is over; the connection closes when the host's summary shows. The host
/// says this while it builds the game state that ends the battle (X2EventListener_XComCoop, at
/// once), so the mission's last frames come after it, in the host's next update. The replay shows
/// them, and the player is told when it has (OnWatchOver).
function HandleMissionOver()
{
	if (bIsHost)
	{
		return;
	}
	bMissionOverHeard = true;
	// Also the answer to a request to watch that came too late; no mission follows then.
	bWatchRequested = false;
	Say("Session: " $ OtherName() $ "'s mission is over");
	if (bWatchingTactical)
	{
		StopWatchReplay(false);
	}
}

/// Client (the replay manager, while it waits for the end of the host's mission): is the game state
/// that ends the battle among the host's frames here? Only the host's frames that came since the last
/// look are read: up to SyncedIndex, the last frame of the host's newest update. By index and not by
/// the size of the history: game states of this game's own after that frame are taken out again
/// before the next update, and the host's frames then land on their indexes (DropOwnWatchStates).
function bool MissionEndFrameIn()
{
	local XComGameStateHistory History;
	local XComGameState GameState;
	local XComGameStateContext_TacticalGameRule Rule;
	local int i;

	if (bEndFrameIn)
	{
		return true;
	}
	History = `XCOMHISTORY;
	for (i = SyncedIndex; i > EndScanIndex && i >= 0; i--)
	{
		GameState = History.GetGameStateFromHistory(i);
		if (GameState == none)
		{
			continue;
		}
		Rule = XComGameStateContext_TacticalGameRule(GameState.GetContext());
		if (Rule != none && Rule.GameRuleType == eGameRule_TacticalGameEnd)
		{
			bEndFrameIn = true;
			break;
		}
	}
	EndScanIndex = SyncedIndex;
	return bEndFrameIn;
}

/// Client (the replay manager): the replay of the host's mission has ended. When that is because the
/// mission is over, the player is told here, after its last frames were shown; not when the campaign
/// is about to take the mission's place (StopWatchReplay with bNow).
function OnWatchOver()
{
	if (bIsHost || !bWatchingTactical || !bMissionOverHeard || bWatchOverShown || SessionState == eCoopState_LoadingCampaign)
	{
		return;
	}
	bWatchOverShown = true;
	Say("Session: the last of " $ OtherName() $ "'s mission has been shown (index " $ SyncedIndex
		$ ", the game state that ends the battle " $ (bEndFrameIn ? "came" : "did not come") $ ")");
	if (ShowClientSummary())
	{
		return;
	}
	if (!ShowMissionResult())
	{
		ShowBanner(strWatchTitle, Repl(strWatchOver, "%PLAYER", OtherName()), eUIState_Normal);
	}
}

/// Client (OnWatchOver): how the mission ended, in a box that stays on the tactical HUD until the map is
/// left (XComCoop_UIMissionResult). The result is the host's (the battle data in the frame that ended
/// the battle), in the game's own words. False = no HUD to put it on.
function bool ShowMissionResult()
{
	local XComPresentationLayer TacticalPres;
	local UITacticalHUD HUD;
	local XComGameState_BattleData BattleData;
	local XComCoop_UIMissionResult ResultBox;
	local string Title;
	local EUIState TitleState;

	TacticalPres = XComPresentationLayer(class'XComCoop_Util'.static.GetPres());
	HUD = TacticalPres != none ? TacticalPres.GetTacticalHUD() : none;
	if (HUD == none || !HUD.bIsInited)
	{
		return false;
	}
	if (HUD.GetChildByName(class'XComCoop_UIMissionResult'.const.PANEL_NAME, false) != none)
	{
		return true;
	}
	BattleData = XComGameState_BattleData(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_BattleData', true));
	if (!bEndFrameIn || BattleData == none)
	{
		// The frame that ended the battle never came (the connection closed first): no result to name.
		Title = strWatchTitle;
		TitleState = eUIState_Normal;
	}
	else if (BattleData.bMissionAborted)
	{
		Title = class'UIMissionSummary'.default.m_strMissionAbandoned;
		TitleState = eUIState_Bad;
	}
	else if (BattleData.bLocalPlayerWon)
	{
		Title = class'UIMissionSummary'.default.m_strMissionComplete;
		TitleState = eUIState_Good;
	}
	else
	{
		Title = class'UIMissionSummary'.default.m_strMissionFailed;
		TitleState = eUIState_Bad;
	}
	ResultBox = HUD.Spawn(class'XComCoop_UIMissionResult', HUD);
	ResultBox.InitMissionResult(Title, Repl(strWatchOver, "%PLAYER", OtherName()), TitleState);
	Say("Session: the mission's result is on screen: " $ Title);
	return true;
}

/// Client: the connection closed while watching: the host is on its way back to the Avenger, or it
/// was lost. Stays in the mission until the host is back; then joins again by itself (AutoRejoin,
/// also from here), sends what it kept on the Avenger before (FlushQueuedRequests) and loads the
/// campaign with the mission's results, as after any host mission.
function EndTacticalWatch()
{
	// Nothing more can come: what has arrived is the last of it.
	StopWatchReplay(false, true);
	Say("Session: " $ (bMissionOverHeard ? "the mission is over" : "lost the connection while watching")
		$ " (" $ MirrorReceived $ " updates, " $ WatchOwnStates $ " own game states); joining " $ OtherName()
		$ " again when it is back on the Avenger");
	bHostInMission = true;
	bHostMissionLink = false;
	bWatchRequested = false;
	bWatchMapPending = false;
	OwnedUnitIDs.Length = 0;
	LentToMeIDs.Length = 0;
	LentFromMeIDs.Length = 0;
	HostVoices.Length = 0;
	OwnVoiceKeys.Length = 0;
	OwnVoicePaths.Length = 0;
	OwnVoiceTimes.Length = 0;
	bOrderPending = false;
	bConnectionLost = !bMissionOverHeard;
	bClosedConnectionCleared = false;
	SetState(eCoopState_HostAway);
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.ServerRestartDelaySeconds, false, nameof(ClearClosedConnection), self);
	if (!bMissionOverHeard)
	{
		ShowBanner(strWatchTitle, Repl(strWatchLost, "%PLAYER", OtherName()), eUIState_Warning);
	}
	StartAutoRejoin();
	NotifyChanged();
	if (bMissionOverHeard && class'XComCoop_Config'.default.bClientRidesHome)
	{
		// The host's game has left the summary for the Skyranger; this one follows.
		RideHome();
	}
}

/// Client: the replay of the host's mission ends: at once (bNow), because the campaign is about to
/// replace that history, or after the rest of the mission has been shown. With bNoMoreFrames the
/// connection is closed and what has arrived is all there is; without it the mission's last frames
/// may still be on their way (HandleMissionOver), and game states of this game's own are still
/// looked for until they are here (HandleWatchNewGameState).
function StopWatchReplay(bool bNow, optional bool bNoMoreFrames)
{
	local XComCoop_WatchReplayMgr ReplayMgr;

	if (bNow || bNoMoreFrames)
	{
		`XCOMHISTORY.UnRegisterOnNewGameStateDelegate(HandleWatchNewGameState);
	}
	ReplayMgr = GetWatchReplayMgr();
	if (ReplayMgr == none)
	{
		return;
	}
	if (bNow)
	{
		ReplayMgr.StopNow();
	}
	else
	{
		ReplayMgr.StopWhenCaughtUp(bNoMoreFrames);
	}
}

/// The replay manager of the mission this client watches, or none. Looked up each time; the session
/// keeps no reference to an actor (CLAUDE.md).
static function XComCoop_WatchReplayMgr GetWatchReplayMgr()
{
	local XComTacticalGRI GRI;

	GRI = XComTacticalGRI(class'WorldInfo'.static.GetWorldInfo().GRI);
	return GRI != none ? XComCoop_WatchReplayMgr(GRI.ReplayMgr) : none;
}

// --- Phase 5, step 2: the client gives orders ---------------------------------------------------
//
// DESIGN.md, chapter 5: each player owns their soldiers, and the host works out everything. The
// client's game only shows the host's mission (step 1), so an action must never be done there, with
// its own dice. The client's HUD is the game's own: the replay manager catches what it submits
// (XComCoop_WatchReplayMgr, the game's tutorial hook) and hands it to SubmitOrder. The order names
// the soldier, the ability (its object ID, the same in both games), the target, further targets,
// locations and the path. The host checks it (the soldier is the client's, it is that soldier's
// turn, the ability is available) and does it the way its own HUD would (DoOrder). The hit is rolled
// when the host builds the action, so the host throws the dice. The result comes back with the
// host's next update, like everything else in the mission.
//
// The squad is split when a mission started together gets under way (step 4, StartMissionServer),
// half each, the odd soldier to the one who started it. A client that only comes to watch a mission
// the host started alone gets soldiers only with bWatcherGetsSoldiers (then when it arrives).
//
// The host's own game would let its player use every soldier. Each frame the host's selection is
// checked (GuardHostSelection): a soldier of the client's is swapped for one of the host's own, or
// for none. Orders the rules cannot take at once wait in a queue, oldest first (ProcessOrderQueue).

/// Host (StartMissionServer for a mission started together, HandleArrived otherwise): the client's
/// share of the squad, once per mission.
function AssignClientUnits()
{
	local XComGameStateHistory History;
	local XComGameState_Unit UnitState;
	local array<int> Squad, Alive;
	local int i, HostShare;

	if (!bIsHost || !class'XComCoop_Util'.static.IsInTactical())
	{
		return;
	}
	if (bClientUnitsAssigned || ClientUnitIDs.Length > 0)
	{
		// Already split in this mission; a client that comes back keeps its soldiers.
		return;
	}
	if (!bTogetherMission && !class'XComCoop_Config'.default.bWatcherGetsSoldiers)
	{
		// The host started it alone; a client that looks in only watches.
		return;
	}
	History = `XCOMHISTORY;
	ReadSquad(Squad);
	for (i = 0; i < Squad.Length; i++)
	{
		UnitState = XComGameState_Unit(History.GetGameStateForObjectID(Squad[i]));
		if (UnitState != none && UnitState.IsAlive() && !UnitState.bRemovedFromPlay && UnitState.GetTeam() == eTeam_XCom)
		{
			Alive.AddItem(Squad[i]);
		}
	}
	if (bClientUnitsPreset)
	{
		// Step 6: chosen together on squad select: the client commands the soldiers from its own places
		// (or the second of the game's own two squads, OnMissionStart). Not only those on the map now:
		// a soldier that arrives later is still the client's.
		for (i = 0; i < PresetClientUnitIDs.Length; i++)
		{
			if (XComGameState_Unit(History.GetGameStateForObjectID(PresetClientUnitIDs[i])) != none)
			{
				ClientUnitIDs.AddItem(PresetClientUnitIDs[i]);
			}
		}
		// Also when that is none: the client then only watches, and the squad is not split the old way.
		bClientUnitsAssigned = true;
		Say("Session: " $ OtherName() $ " controls " $ ClientUnitIDs.Length $ " of " $ Alive.Length $ " soldiers: " $ UnitNames(ClientUnitIDs)
			$ " (its own choice on squad select)");
		return;
	}
	// The one who started the mission keeps the odd soldier (chapter 5); the host has the first ones
	// in the squad's order, the client the rest.
	if (bClientStartedMission && class'XComCoop_Config'.default.bExtraSoldierToMissionStarter)
	{
		HostShare = Alive.Length / 2;
	}
	else
	{
		HostShare = (Alive.Length + 1) / 2;
	}
	for (i = HostShare; i < Alive.Length; i++)
	{
		ClientUnitIDs.AddItem(Alive[i]);
	}
	// A squad that is not on the map yet is split at the next call.
	bClientUnitsAssigned = Alive.Length > 0;
	Say("Session: " $ OtherName() $ " controls " $ ClientUnitIDs.Length $ " of " $ Alive.Length $ " soldiers: " $ UnitNames(ClientUnitIDs)
		$ (bTogetherMission ? (bClientStartedMission ? " (started together, by " $ OtherName() $ ")" : " (started together, by us)") : " (it came to watch)"));
}

/// Host: tells the client which soldiers are its own. bQuiet: the list changed during the mission
/// (UpdateBorrowedUnits); no banner here for that.
function SendOwners(optional bool bQuiet)
{
	local array<byte> Params;

	if (!bIsHost || !class'XComCoop_Util'.static.IsConnected())
	{
		return;
	}
	WriteSquad(ClientUnitIDs, Params);
	// Which of them are lent to the client, and which of the client's own the host commands now
	// (UpdateLentUnits).
	WriteSquad(LentToClientIDs, Params);
	WriteSquad(LentToHostIDs, Params);
	SendCommand(CMD_OWNERS, Params);
	if (ClientUnitIDs.Length > 0 && !bQuiet)
	{
		ShowBanner(strSquadTitle, Repl(Repl(strSquadTheirs, "%PLAYER", OtherName()), "%NAMES", ShortUnitNames(ClientUnitIDs)), eUIState_Normal);
	}
}

/// Client: the soldiers this player controls in the host's mission. The list comes again when it
/// changes: a unit this player's soldier took control of is on it for as long as that lasts
/// (UpdateBorrowedUnits), and so are soldiers lent while one of the players has none of its own in the
/// fight (UpdateLentUnits). Then come which of them are lent to this player, and which of its own the
/// host's player commands meanwhile.
function HandleOwners(array<byte> RawParams)
{
	local XComTacticalController TacticalController;
	local array<int> Before, Gained, ToMeBefore, FromMeBefore, Changed;
	local int i, ActiveID;

	if (bIsHost)
	{
		return;
	}
	Before = OwnedUnitIDs;
	ToMeBefore = LentToMeIDs;
	FromMeBefore = LentFromMeIDs;
	ReadSquadParams(RawParams, OwnedUnitIDs);
	LentToMeIDs.Length = 0;
	LentFromMeIDs.Length = 0;
	if (RawParams.Length > 0)
	{
		ReadSquadParams(RawParams, LentToMeIDs);
	}
	if (RawParams.Length > 0)
	{
		ReadSquadParams(RawParams, LentFromMeIDs);
	}
	Say("Session: this player controls " $ OwnedUnitIDs.Length $ " soldiers in " $ OtherName() $ "'s mission: " $ UnitNames(OwnedUnitIDs)
		$ (LentToMeIDs.Length > 0 ? "; lent by " $ OtherName() $ ": " $ UnitNames(LentToMeIDs) : "")
		$ (LentFromMeIDs.Length > 0 ? "; lent to " $ OtherName() $ ": " $ UnitNames(LentFromMeIDs) : ""));
	if (Before.Length == 0 && OwnedUnitIDs.Length > 0)
	{
		ShowBanner(strSquadTitle, Repl(Repl(strSquadYours, "%PLAYER", OtherName()), "%NAMES", ShortUnitNames(OwnedUnitIDs)), eUIState_Good);
	}
	ListNewIn(LentToMeIDs, ToMeBefore, Changed);
	ShowLendBanner(Changed, true, false);
	ListNewIn(ToMeBefore, LentToMeIDs, Changed);
	ShowLendBanner(Changed, true, true);
	ListNewIn(LentFromMeIDs, FromMeBefore, Changed);
	ShowLendBanner(Changed, false, false);
	ListNewIn(FromMeBefore, LentFromMeIDs, Changed);
	ShowLendBanner(Changed, false, true);
	if (Before.Length == 0)
	{
		return;
	}
	for (i = 0; i < OwnedUnitIDs.Length; i++)
	{
		// Lent soldiers, and this player's own back from the host, have their own banner.
		if (Before.Find(OwnedUnitIDs[i]) == INDEX_NONE && LentToMeIDs.Find(OwnedUnitIDs[i]) == INDEX_NONE
			&& FromMeBefore.Find(OwnedUnitIDs[i]) == INDEX_NONE)
		{
			Gained.AddItem(OwnedUnitIDs[i]);
		}
	}
	if (Gained.Length > 0)
	{
		ShowBanner(strSquadTitle, Repl(strSquadGained, "%NAMES", ShortUnitNames(Gained)), eUIState_Good);
	}
	// The soldier selected here is no longer this player's: on to one that is.
	TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	ActiveID = TacticalController != none ? TacticalController.GetActiveUnitStateRef().ObjectID : 0;
	if (ActiveID != 0 && Before.Find(ActiveID) != INDEX_NONE && OwnedUnitIDs.Find(ActiveID) == INDEX_NONE && OwnedUnitIDs.Length > 0)
	{
		SelectNextOwnedUnit();
	}
}

/// The IDs in List that are not in Other.
static function ListNewIn(const out array<int> List, const out array<int> Other, out array<int> NewIn)
{
	local int i;

	NewIn.Length = 0;
	for (i = 0; i < List.Length; i++)
	{
		if (Other.Find(List[i]) == INDEX_NONE)
		{
			NewIn.AddItem(List[i]);
		}
	}
}

/// Both: the banner for soldiers lent while one of the players has none of its own in the fight
/// (UpdateLentUnits). bToMe: lent to this player (else by it); bBack: they go back to their own player.
function ShowLendBanner(const out array<int> UnitIDs, bool bToMe, bool bBack)
{
	local string Text;

	if (UnitIDs.Length == 0)
	{
		return;
	}
	if (bToMe)
	{
		Text = bBack ? strSquadLentToYouBack : strSquadLentToYou;
	}
	else
	{
		Text = bBack ? strSquadLentByYouBack : strSquadLentByYou;
	}
	ShowBanner(strSquadTitle, Repl(Repl(Text, "%PLAYER", OtherName()), "%NAMES", ShortUnitNames(UnitIDs)), bBack ? eUIState_Normal : eUIState_Good);
}

/// Host, a few times a second in a shared mission (TacticalFrame): a player none of whose own soldiers
/// is in the fight gets half of the other player's for as long as that lasts. In Lost and Abandoned the
/// second squad (the client's) only comes in the second part (X2MissionSet.GetLostAndAbandonedSquad), and
/// on 06.12.2026 the client watched the whole first part with nothing to command. In the fight: what the
/// game lets a player command (XGPlayer.GetPlayableUnits: on the map, alive, not unconscious, bleeding
/// out or in stasis), without turrets and units under XCOM's mind control. So the same goes for a player
/// whose soldiers have all fallen or left. The lender keeps the bigger half, and the soldier its player
/// has selected. Lent soldiers go back as soon as one of the borrower's own is in the fight again.
/// Nothing is lent to a client that is not in the mission, and what was lent to it comes back then.
/// A client that took no soldiers of its own (squad select) gets none lent either.
///
/// Read from the game's code; not yet seen running (built 06.12.2026).
function UpdateLentUnits()
{
	local X2TacticalGameRuleset Rules;
	local XGPlayer PlayerVisualizer;
	local XComTacticalController TacticalController;
	local array<XComGameState_Unit> Units;
	local array<int> HostOwn, ClientOwn, Moved;
	local int i, ActiveID;
	local bool bChanged, bClientHasOwn, bLentToClientIn, bLentToHostIn;

	if (!bIsHost || !bTacticalHosting || bMissionEnded || !class'XComCoop_Config'.default.bLendSoldiers)
	{
		return;
	}
	if (!ClientHoldsTurn())
	{
		if (LentToClientIDs.Length > 0)
		{
			Moved = LentToClientIDs;
			for (i = 0; i < Moved.Length; i++)
			{
				ClientUnitIDs.RemoveItem(Moved[i]);
			}
			LentToClientIDs.Length = 0;
			Say("Session: " $ OtherName() $ " is not in the mission; the soldiers lent there are ours again: " $ UnitNames(Moved));
			ShowLendBanner(Moved, false, true);
		}
		return;
	}
	Rules = `TACTICALRULES;
	if (Rules == none)
	{
		return;
	}
	PlayerVisualizer = XGPlayer(`XCOMHISTORY.GetVisualizer(Rules.GetLocalClientPlayerObjectID()));
	if (PlayerVisualizer == none)
	{
		return;
	}
	PlayerVisualizer.GetPlayableUnits(Units, true);
	for (i = 0; i < Units.Length; i++)
	{
		if (Units[i].IsMindControlled())
		{
			continue;
		}
		if (LentToClientIDs.Find(Units[i].ObjectID) != INDEX_NONE)
		{
			bLentToClientIn = true;
		}
		else if (LentToHostIDs.Find(Units[i].ObjectID) != INDEX_NONE)
		{
			bLentToHostIn = true;
		}
		else if (ClientUnitIDs.Find(Units[i].ObjectID) != INDEX_NONE)
		{
			ClientOwn.AddItem(Units[i].ObjectID);
		}
		else
		{
			HostOwn.AddItem(Units[i].ObjectID);
		}
	}
	bHostHadOwnOnMap = bHostHadOwnOnMap || HostOwn.Length > 0;
	// Back to their own player first, once one of the borrower's own is in the fight again.
	if (LentToClientIDs.Length > 0 && ClientOwn.Length > 0)
	{
		Moved = LentToClientIDs;
		for (i = 0; i < Moved.Length; i++)
		{
			ClientUnitIDs.RemoveItem(Moved[i]);
		}
		LentToClientIDs.Length = 0;
		bLentToClientIn = false;
		bChanged = true;
		Say("Session: one of " $ OtherName() $ "'s own soldiers is in the fight again; ours again: " $ UnitNames(Moved));
		ShowLendBanner(Moved, false, true);
	}
	if (LentToHostIDs.Length > 0 && HostOwn.Length > 0)
	{
		Moved = LentToHostIDs;
		for (i = 0; i < Moved.Length; i++)
		{
			if (ClientUnitIDs.Find(Moved[i]) == INDEX_NONE)
			{
				ClientUnitIDs.AddItem(Moved[i]);
			}
		}
		LentToHostIDs.Length = 0;
		bLentToHostIn = false;
		bChanged = true;
		Say("Session: one of our own soldiers is in the fight again; " $ OtherName() $ "'s again: " $ UnitNames(Moved));
		ShowLendBanner(Moved, true, true);
	}
	// A player with nothing of its own in the fight, and nothing lent to it there either.
	bClientHasOwn = LentToHostIDs.Length > 0;
	for (i = 0; !bClientHasOwn && i < ClientUnitIDs.Length; i++)
	{
		bClientHasOwn = BorrowedUnitIDs.Find(ClientUnitIDs[i]) == INDEX_NONE && LentToClientIDs.Find(ClientUnitIDs[i]) == INDEX_NONE;
	}
	if (bClientHasOwn && ClientOwn.Length == 0 && !bLentToClientIn && HostOwn.Length >= 2)
	{
		TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
		ActiveID = TacticalController != none ? TacticalController.GetActiveUnitStateRef().ObjectID : 0;
		PickToLend(HostOwn, ActiveID, Moved);
		for (i = 0; i < Moved.Length; i++)
		{
			LentToClientIDs.AddItem(Moved[i]);
			ClientUnitIDs.AddItem(Moved[i]);
		}
		bChanged = true;
		Say("Session: none of " $ OtherName() $ "'s own soldiers is in the fight; lent there until one is: " $ UnitNames(Moved));
		ShowLendBanner(Moved, false, false);
	}
	else if (bHostHadOwnOnMap && HostOwn.Length == 0 && !bLentToHostIn && ClientOwn.Length >= 2)
	{
		PickToLend(ClientOwn, 0, Moved);
		for (i = 0; i < Moved.Length; i++)
		{
			LentToHostIDs.AddItem(Moved[i]);
			ClientUnitIDs.RemoveItem(Moved[i]);
		}
		bChanged = true;
		Say("Session: none of our own soldiers is in the fight; " $ OtherName() $ " lends us until one is: " $ UnitNames(Moved));
		ShowLendBanner(Moved, true, false);
	}
	if (bChanged && ClientPresent())
	{
		SendOwners(true);
	}
}

/// Host (UpdateLentUnits): the soldiers to lend out of a player's own in the fight, in the game's order:
/// the last half, rounded down, and not KeepID while another can go instead.
static function PickToLend(const out array<int> Own, int KeepID, out array<int> Picked)
{
	local int Count, i;

	Picked.Length = 0;
	Count = Own.Length / 2;
	for (i = Own.Length - 1; i >= 0 && Picked.Length < Count; i--)
	{
		if (Own[i] != KeepID)
		{
			Picked.AddItem(Own[i]);
		}
	}
}

/// Host, a few times a second in a shared mission: a unit XCOM has taken control of (a Psi
/// Operative's Domination, a hacked robot: X2Effect_MindControl) is commanded by the player whose
/// soldier took it, for as long as it lasts. Without this every such unit would be the host's, as
/// everything else XCOM controls that is not on the client's list.
function UpdateBorrowedUnits()
{
	local XComGameStateHistory History;
	local XComGameState_Unit UnitState;
	local XComGameState_Effect EffectState;
	local StateObjectReference EffectRef;
	local int i, SourceID;
	local bool bChanged;

	if (!bTacticalHosting || bMissionEnded || ClientUnitIDs.Length == 0)
	{
		return;
	}
	History = `XCOMHISTORY;
	for (i = BorrowedUnitIDs.Length - 1; i >= 0; i--)
	{
		UnitState = XComGameState_Unit(History.GetGameStateForObjectID(BorrowedUnitIDs[i]));
		if (!IsOnXComSide(UnitState))
		{
			// The control ended, or the unit is gone.
			ClientUnitIDs.RemoveItem(BorrowedUnitIDs[i]);
			BorrowedUnitIDs.Remove(i, 1);
			bChanged = true;
		}
	}
	foreach History.IterateByClassType(class'XComGameState_Unit', UnitState)
	{
		if (!IsOnXComSide(UnitState) || UnitState.AffectedByEffects.Length == 0 || ClientUnitIDs.Find(UnitState.ObjectID) != INDEX_NONE
			|| MissionSquad.Find(UnitState.ObjectID) != INDEX_NONE)
		{
			continue;
		}
		SourceID = 0;
		foreach UnitState.AffectedByEffects(EffectRef)
		{
			EffectState = XComGameState_Effect(History.GetGameStateForObjectID(EffectRef.ObjectID));
			if (EffectState != none && !EffectState.bRemoved && X2Effect_MindControl(EffectState.GetX2Effect()) != none)
			{
				SourceID = EffectState.ApplyEffectParameters.SourceStateObjectRef.ObjectID;
				break;
			}
		}
		// Only one of the client's own soldiers passes a unit on, not a unit borrowed itself.
		if (SourceID != 0 && ClientUnitIDs.Find(SourceID) != INDEX_NONE && BorrowedUnitIDs.Find(SourceID) == INDEX_NONE)
		{
			ClientUnitIDs.AddItem(UnitState.ObjectID);
			BorrowedUnitIDs.AddItem(UnitState.ObjectID);
			bChanged = true;
			Say("Session: " $ UnitState.GetName(eNameType_Full) $ " (" $ UnitState.ObjectID $ ") is under XCOM's control through "
				$ OtherName() $ "'s soldier " $ SourceID $ "; " $ OtherName() $ " commands it while that lasts");
		}
	}
	if (bChanged && ClientPresent())
	{
		SendOwners(true);
	}
}

static function string UnitNames(const out array<int> UnitIDs)
{
	local XComGameState_Unit UnitState;
	local string Names;
	local int i;

	for (i = 0; i < UnitIDs.Length; i++)
	{
		UnitState = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(UnitIDs[i]));
		Names $= (i > 0 ? ", " : "") $ (UnitState != none ? UnitState.GetName(eNameType_Full) : "?") $ " (" $ UnitIDs[i] $ ")";
	}
	return Names;
}

/// Client (the replay manager, every tick while nothing plays): may the player give an order now?
/// Its soldiers' turn, everything the host sent is on screen, the last order's result is here, and
/// one of its soldiers can still act.
function bool ClientMayGiveOrders()
{
	local XComCoop_WatchReplayMgr ReplayMgr;

	ResetRefusedMove();
	// An update on its way from the host holds the orders back only when they stop for everything the host
	// does, as in ClientMustStopOrders. Until 10.12.2026 it always did here: the orders that had stopped for
	// something of the host's could not begin again while the next update came, and in Lost and Abandoned
	// the host's updates were 39 to 414 KB, 172 KB as a rule (its log of that evening), one after the other
	// while its shot was shown.
	if (bIsHost || !bWatchingTactical || SessionState != eCoopState_InCampaign || bMissionOverHeard
		|| (bReceivingMirror && !KeepsOrdersWhileHostActs())
		|| OwnedUnitIDs.Length == 0 || !class'XComCoop_Util'.static.IsConnected())
	{
		return false;
	}
	if (bOrderPending)
	{
		if (class'XComCoop_Util'.static.Now() - OrderSentAt < class'XComCoop_Config'.default.OrderTimeoutSeconds
			&& class'XComCoop_Util'.static.Now() >= OrderSentAt)
		{
			return false;
		}
		Say("Session: no answer from " $ OtherName() $ " to order " $ OrdersSent $ "; giving orders again");
		bOrderPending = false;
		MoveResetUnitID = OrderSourceID;
		ReleaseRefusedAim(OrderSourceID);
	}
	if (OrderResultIndex > SyncedIndex)
	{
		// The host did the last order; its update with the result has not come yet.
		return false;
	}
	ReplayMgr = GetWatchReplayMgr();
	if (ReplayMgr == none || !ReplayMgr.IsShownForOrders() || !IsXComTurn())
	{
		return false;
	}
	// While something is still being shown, a soldier of this player's that is not part of it.
	if (NextOwnedUnitWithActions(0, 1, class'XComGameStateVisualizationMgr'.static.VisualizerBusy()) != 0)
	{
		return true;
	}
	if (NoActionsLoggedAt != SyncedIndex)
	{
		// Once per frame from the host, for the log: the turn is ours, but nobody can act.
		NoActionsLoggedAt = SyncedIndex;
		`log("Session: this side's turn, index " $ SyncedIndex $ ", but none of this player's soldiers can act: " $ UnitNames(OwnedUnitIDs),, 'XComCoop');
	}
	return false;
}

/// Client (the replay manager, every tick while the player may give an order): must that end
/// now? Frames from the host that this player must see and an order just given end it there; this is
/// the rest. An update on its way from the host ends it only when the orders stop for everything the
/// host does (KeepsOrdersWhileHostActs): an order built on the frames before it is one the host can
/// take (DoOrder finds the path again, and checks the rest).
function bool ClientMustStopOrders()
{
	ResetRefusedMove();
	return bIsHost || !bWatchingTactical || SessionState != eCoopState_InCampaign || bMissionOverHeard
		|| (bReceivingMirror && !KeepsOrdersWhileHostActs())
		|| OwnedUnitIDs.Length == 0 || !class'XComCoop_Util'.static.IsConnected();
}

/// Client, on the tick after a move that was not sent or not done: the game marked the soldier as
/// moving when the HUD submitted the move (XComTacticalController.PerformPath, after the call that
/// ends in SubmitOrder), and only a move that is shown clears that. Until then it takes no new move.
function ResetRefusedMove()
{
	local XGUnit Visualizer;

	if (MoveResetUnitID == 0)
	{
		return;
	}
	Visualizer = XGUnit(`XCOMHISTORY.GetVisualizer(MoveResetUnitID));
	if (Visualizer != none)
	{
		Visualizer.m_bIsMoving = false;
	}
	MoveResetUnitID = 0;
}

/// Client: is it XCOM's turn in the mission on screen? The newest turn begin or turn end among the
/// game states says so. Looked up again only when the history has grown.
function bool IsXComTurn()
{
	local XComGameStateHistory History;
	local XComGameState GameState;
	local XComGameStateContext_TacticalGameRule Rule;
	local XComGameState_Player PlayerState;
	local int i, Size;

	History = `XCOMHISTORY;
	Size = History.GetNumGameStates();
	if (Size == TurnScanSize)
	{
		return bTurnScanXCom;
	}
	TurnScanSize = Size;
	bTurnScanXCom = false;
	TurnScanCount = 0;
	for (i = Size - 1; i >= 0; i--)
	{
		GameState = History.GetGameStateFromHistory(i);
		if (GameState == none)
		{
			break;
		}
		Rule = XComGameStateContext_TacticalGameRule(GameState.GetContext());
		if (Rule == none)
		{
			continue;
		}
		if (Rule.GameRuleType == eGameRule_PlayerTurnEnd || Rule.GameRuleType == eGameRule_TacticalGameEnd)
		{
			break;
		}
		if (Rule.GameRuleType == eGameRule_PlayerTurnBegin)
		{
			// The player as that game state left it: its turn count went up there (step 3: the votes
			// to end the turn are for that count).
			PlayerState = XComGameState_Player(GameState.GetGameStateForObjectID(Rule.PlayerRef.ObjectID));
			if (PlayerState == none)
			{
				PlayerState = XComGameState_Player(History.GetGameStateForObjectID(Rule.PlayerRef.ObjectID));
			}
			bTurnScanXCom = PlayerState != none && PlayerState.TeamFlag == eTeam_XCom;
			if (bTurnScanXCom)
			{
				TurnScanCount = PlayerState.PlayerTurnCount;
			}
			break;
		}
	}
	return bTurnScanXCom;
}

/// Both: is this unit XCOM's to command right now? Not when it is dead, out of play or on another
/// side. A soldier under the aliens' mind control is theirs until that ends: on 03.12.2026 the client
/// could still select one, aim it at its own squad, and was refused by the host ("NotYourTurn"). The
/// game's own check for actions (X2TacticalGameRuleset.UnitHasActionsAvailable) does not ask whose
/// side the unit is on.
static function bool IsOnXComSide(XComGameState_Unit UnitState)
{
	local ETeam Team;

	if (UnitState == none || UnitState.bRemovedFromPlay || !UnitState.IsAlive())
	{
		return false;
	}
	// A unit on no side at all is not taken for the enemy's: only a side that is known to be another
	// one rules a soldier out, so a soldier can never be lost to this check by mistake.
	Team = UnitState.GetTeam();
	return Team == eTeam_XCom || Team == eTeam_None;
}

/// Client: the next of its soldiers after AfterID (0 = from the first) that can still act, or 0. With a
/// negative Direction the one before it (the game's "previous soldier"). AfterID itself comes last.
/// With bSkipShown not one whose action is still being shown (a soldier still on its way): selecting it
/// would take the camera that follows it (XComTacticalController.Visualizer_SelectUnit tells everything
/// being shown that a new soldier was selected).
function int NextOwnedUnitWithActions(int AfterID, optional int Direction = 1, optional bool bSkipShown)
{
	local X2TacticalGameRuleset Rules;
	local XComGameState_Unit UnitState;
	local int Current, Step, Count, i, Index;

	Rules = `TACTICALRULES;
	Count = OwnedUnitIDs.Length;
	if (Rules == none || Count == 0)
	{
		return 0;
	}
	Step = Direction < 0 ? -1 : 1;
	Current = OwnedUnitIDs.Find(AfterID);
	if (Current == INDEX_NONE)
	{
		// From the first one forwards, or from the last one backwards.
		Current = Step > 0 ? -1 : Count;
	}
	for (i = 1; i <= Count; i++)
	{
		Index = (Current + i * Step) % Count;
		if (Index < 0)
		{
			Index += Count;
		}
		UnitState = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(OwnedUnitIDs[Index]));
		if (IsOnXComSide(UnitState) && Rules.UnitHasActionsAvailable(UnitState) && !(bSkipShown && IsUnitBeingShown(OwnedUnitIDs[Index])))
		{
			return OwnedUnitIDs[Index];
		}
	}
	return 0;
}

/// Client: is an action of this unit still being shown, or waiting to be?
static function bool IsUnitBeingShown(int UnitID)
{
	local Actor Visualizer;

	Visualizer = `XCOMHISTORY.GetVisualizer(UnitID);
	return Visualizer != none && `XCOMVISUALIZATIONMGR.IsActorBeingVisualized(Visualizer, true);
}

/// Client (the replay manager): the player may give an order from now. The game's own ways to
/// change soldier are off here (the tutorial flag), so one is selected: the one that acted last if
/// it can go on, otherwise the next that can.
function OnOrderModeBegan()
{
	local XComTacticalController TacticalController;
	local XComPresentationLayer TacticalPres;
	local XComGameState_Unit UnitState;
	local int Current, Pick;
	local bool bBusy;

	TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	if (TacticalController == none)
	{
		return;
	}
	// The ability bar takes no keys for the soldier that used it last while anything is being shown
	// (UITacticalHUD_AbilityContainer.CanAcceptAbilityInput), so that its own action is seen first.
	// That has been seen when the orders begin; what may still play is the host's soldiers.
	TacticalPres = XComPresentationLayer(TacticalController.Pres);
	if (KeepsOrdersWhileHostActs() && TacticalPres != none && TacticalPres.GetTacticalHUD() != none
		&& TacticalPres.GetTacticalHUD().m_kAbilityHUD != none)
	{
		TacticalPres.GetTacticalHUD().m_kAbilityHUD.LastActiveUnitRef.ObjectID = 0;
	}
	Current = TacticalController.GetActiveUnitStateRef().ObjectID;
	if (PanelPickID != 0)
	{
		// The soldier the player clicked on the panel while the host's frames were playing.
		Current = PanelPickID;
		PanelPickID = 0;
	}
	if (OwnedUnitIDs.Find(Current) == INDEX_NONE)
	{
		Current = OrderSourceID;
	}
	UnitState = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(Current));
	bBusy = class'XComGameStateVisualizationMgr'.static.VisualizerBusy();
	DeferredSelectID = 0;
	if (OwnedUnitIDs.Find(Current) != INDEX_NONE && !IsOnXComSide(UnitState))
	{
		// The soldier selected last is not XCOM's now (under the enemy's mind control, or down): on to the
		// next one that can act at once. Until 06.12.2026 the orders waited for that soldier while it was
		// still being shown, which it is while it acts for the enemy, and passed over the next one while that
		// one was being shown; then no soldier was selected at all. A tester wrote that day: "while one of my
		// character is under mental control all my turn is passed I can't play the second one". That this
		// was the cause is read from the code, not seen.
		`log("Session: " $ (UnitState != none ? UnitState.GetName(eNameType_Full) : "?") $ " (" $ Current
			$ ") is not under XCOM's command now; the orders go to the next soldier",, 'XComCoop');
		Current = NextOwnedUnitWithActions(Current, 1, false);
		UnitState = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(Current));
	}
	if (bBusy && Current != 0 && OwnedUnitIDs.Find(Current) != INDEX_NONE && IsUnitBeingShown(Current))
	{
		// The player's soldier is still on its way. In the game it stays selected, with the camera on it,
		// until its player changes soldier (Tab). Selecting it again here would take that camera
		// (Visualizer_SelectUnit), and selecting another would move the camera off it; so neither until it
		// has arrived (TickOrderMode) or the player presses Tab.
		DeferredSelectID = Current;
		RefreshHudForOtherPlayer();
		return;
	}
	if (Current != 0 && OwnedUnitIDs.Find(Current) != INDEX_NONE && IsOnXComSide(UnitState) && `TACTICALRULES.UnitHasActionsAvailable(UnitState))
	{
		Pick = Current;
	}
	else
	{
		Pick = NextOwnedUnitWithActions(Current, 1, bBusy);
		if (Pick == 0 && bBusy)
		{
			// The ones that can act are all still being shown: the first of them once it has arrived.
			DeferredSelectID = NextOwnedUnitWithActions(Current, 1, false);
			if (DeferredSelectID != 0)
			{
				RefreshHudForOtherPlayer();
				return;
			}
		}
	}
	SelectOwnedUnit(Pick);
	// The ability bar as the campaign is now. The game draws it again when everything has been shown
	// (XComTacticalController.OnVisualizationIdle), but only where a turn runs, and not with the
	// tutorial flag up; in the client's game neither holds, so the bar stands as it was drawn last. On
	// 05.12.2026 the client's player saw Fire Weapon stay grey; whether this was why is not known (the
	// client's log has not been read).
	RefreshHudForOtherPlayer();
}

/// Client: the frames from the host play again; no order until they are shown.
function OnOrderModeEnded()
{
	DeferredSelectID = 0;
}

/// Client (the replay manager, every tick while orders can be given): the soldier that was still on its way
/// when the orders began (OnOrderModeBegan) has arrived: it is under control again, or the next one that
/// can act if it cannot.
function TickOrderMode()
{
	local XComGameState_Unit UnitState;
	local int Pick, Arrived;

	if (DeferredSelectID == 0 || IsUnitBeingShown(DeferredSelectID))
	{
		return;
	}
	Pick = DeferredSelectID;
	DeferredSelectID = 0;
	UnitState = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(Pick));
	if (!IsOnXComSide(UnitState) || !`TACTICALRULES.UnitHasActionsAvailable(UnitState))
	{
		Arrived = Pick;
		Pick = NextOwnedUnitWithActions(Arrived, 1, class'XComGameStateVisualizationMgr'.static.VisualizerBusy());
		if (Pick == 0)
		{
			// The ones that can act are still being shown: the first of them once it has arrived, as above.
			DeferredSelectID = NextOwnedUnitWithActions(Arrived, 1, false);
			return;
		}
	}
	if (Pick != 0)
	{
		SelectOwnedUnit(Pick);
		RefreshHudForOtherPlayer();
	}
}

function SelectOwnedUnit(int UnitID)
{
	local XComTacticalController TacticalController;
	local XComGameState_Unit UnitState;

	TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	UnitState = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(UnitID));
	if (TacticalController == none || UnitState == none || OwnedUnitIDs.Find(UnitID) == INDEX_NONE)
	{
		return;
	}
	if (!IsOnXComSide(UnitState))
	{
		// Mind-controlled (or down): not this player's to command until that ends.
		Say("Session: " $ UnitState.GetName(eNameType_Full) $ " (" $ UnitID $ ") is not under XCOM's command right now");
		return;
	}
	if (!TacticalController.Visualizer_SelectUnit(UnitState))
	{
		Say("Session: could not select " $ UnitState.GetName(eNameType_Full) $ " (" $ UnitID $ ")");
		return;
	}
	`log("Session: orders for " $ UnitState.GetName(eNameType_Full) $ " (" $ UnitID $ "), index " $ SyncedIndex,, 'XComCoop');
}

/// Client (the game's own keys for the next and the previous soldier, OnTacticalHudInput; console:
/// CoopSoldier): the next of this player's soldiers that can still act, or with a negative Direction
/// the one before. While the host's frames play, the soldier is selected when orders can be given again
/// (OnOrderModeBegan).
function SelectNextOwnedUnit(optional int Direction = 1)
{
	local XComTacticalController TacticalController;
	local XComCoop_WatchReplayMgr ReplayMgr;
	local int Pick;

	ReplayMgr = GetWatchReplayMgr();
	TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	if (bIsHost || ReplayMgr == none || TacticalController == none || OwnedUnitIDs.Length == 0)
	{
		Say("Session: no soldier of this player's to change to");
		return;
	}
	if (!ReplayMgr.IsCommanding())
	{
		Pick = NextOwnedUnitWithActions(PanelPickID != 0 ? PanelPickID : TacticalController.GetActiveUnitStateRef().ObjectID, Direction);
		if (Pick != 0)
		{
			PanelPickID = Pick;
		}
		return;
	}
	Pick = NextOwnedUnitWithActions(TacticalController.GetActiveUnitStateRef().ObjectID, Direction,
		class'XComGameStateVisualizationMgr'.static.VisualizerBusy());
	if (Pick != 0 && Pick != TacticalController.GetActiveUnitStateRef().ObjectID)
	{
		// The player chose; a soldier still on its way is not taken back when it arrives.
		DeferredSelectID = 0;
		SelectOwnedUnit(Pick);
	}
}

/// Client (the replay manager, from inside the HUD's own call): the player's HUD submitted an
/// action. It is not done here; it goes to the host. True = sent.
function bool SubmitOrder(XComGameStateContext Context)
{
	local XComGameStateContext_Ability Ability;
	local array<byte> Params;
	local array<TTile> PathTiles, WaypointTiles;
	local int SourceID, i;

	if (Context != none && Context.bNetworkAdded)
	{
		// An action of the host's own, as the game's own network code passes it on; never an order
		// of this player's.
		return false;
	}
	Ability = XComGameStateContext_Ability(Context);
	if (Ability == none)
	{
		// Only abilities are orders. The end of the turn is the panel's END TURN (RequestEndTurn); the
		// game's own does not get this far here, where the rules run no turn (XGPlayer.EndTurn).
		`log("Session: not an ability, so no order: " $ (Context != none ? Context.SummaryString() : "nothing"),, 'XComCoop');
		return false;
	}
	SourceID = Ability.InputContext.SourceObject.ObjectID;
	if (bIsHost || !bWatchingTactical || bOrderPending || !class'XComCoop_Util'.static.IsConnected())
	{
		MoveResetUnitID = SourceID;
		return false;
	}
	if (OwnedUnitIDs.Find(SourceID) == INDEX_NONE)
	{
		Say("Session: no order: soldier " $ SourceID $ " is " $ OtherName() $ "'s");
		MoveResetUnitID = SourceID;
		return false;
	}
	if (!IsOnXComSide(XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(SourceID))))
	{
		// Under the aliens' mind control: its targets would be this player's own squad.
		Say("Session: no order: soldier " $ SourceID $ " is not under XCOM's command right now");
		MoveResetUnitID = SourceID;
		ShowBanner(strSquadTitle, strSquadNotUnderCommand, eUIState_Warning);
		return false;
	}
	if (Ability.InputContext.MovementPaths.Length > 0)
	{
		PathTiles = Ability.InputContext.MovementPaths[0].MovementTiles;
		WaypointTiles = Ability.InputContext.MovementPaths[0].WaypointTiles;
	}
	OrdersSent++;
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(OrdersSent, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(SourceID, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Ability.InputContext.AbilityRef.ObjectID, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Ability.InputContext.AbilityTemplateName), Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Ability.InputContext.PrimaryTarget.ObjectID, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Ability.InputContext.MultiTargets.Length, Params);
	for (i = 0; i < Ability.InputContext.MultiTargets.Length; i++)
	{
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Ability.InputContext.MultiTargets[i].ObjectID, Params);
	}
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Ability.InputContext.TargetLocations.Length, Params);
	for (i = 0; i < Ability.InputContext.TargetLocations.Length; i++)
	{
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Ability.InputContext.TargetLocations[i].X), Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Ability.InputContext.TargetLocations[i].Y), Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Ability.InputContext.TargetLocations[i].Z), Params);
	}
	WriteTiles(PathTiles, Params);
	WriteTiles(WaypointTiles, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(SyncedIndex, Params);
	SendCommand(CMD_ORDER, Params);
	bOrderPending = true;
	OrderSentAt = class'XComCoop_Util'.static.Now();
	OrderSourceID = SourceID;
	Say("Session: order " $ OrdersSent $ " to " $ OtherName() $ ": " $ Ability.InputContext.AbilityTemplateName $ " (ability " $ Ability.InputContext.AbilityRef.ObjectID
		$ ") by soldier " $ SourceID $ ", target " $ Ability.InputContext.PrimaryTarget.ObjectID $ ", " $ Ability.InputContext.MultiTargets.Length $ " more targets, "
		$ Ability.InputContext.TargetLocations.Length $ " locations, " $ PathTiles.Length $ " path tiles, built on index " $ SyncedIndex);
	return true;
}

static function WriteTiles(const out array<TTile> Tiles, out array<byte> Params)
{
	local int i;

	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Tiles.Length, Params);
	for (i = 0; i < Tiles.Length; i++)
	{
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Tiles[i].X, Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Tiles[i].Y, Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Tiles[i].Z, Params);
	}
}

/// Reads what WriteTiles wrote. False if the data is cut short or the count makes no sense.
static function bool ReadTiles(out array<byte> Params, out array<TTile> Tiles)
{
	local TTile Tile;
	local int Count, i;

	Tiles.Length = 0;
	if (Params.Length == 0)
	{
		return false;
	}
	Count = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Params);
	if (Count < 0 || Count > MAX_ORDER_ITEMS)
	{
		return false;
	}
	for (i = 0; i < Count; i++)
	{
		if (Params.Length == 0) return false;
		Tile.X = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Params);
		if (Params.Length == 0) return false;
		Tile.Y = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Params);
		if (Params.Length == 0) return false;
		Tile.Z = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Params);
		Tiles.AddItem(Tile);
	}
	return true;
}

/// Host: an order from the client. It joins the queue, which does it as soon as the rules can take
/// it and says how it went (ProcessOrderQueue).
function HandleOrder(array<byte> RawParams)
{
	local CoopOrder Order;
	local array<int> MultiIDs;
	local array<vector> Locations;
	local array<TTile> PathTiles, WaypointTiles;
	local vector Location;
	local name TemplateName;
	local int Serial, SourceID, AbilityID, TargetID, Count, ClientIndex, i;
	local bool bRead;

	if (!bIsHost || RawParams.Length == 0)
	{
		return;
	}
	Serial = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	bRead = RawParams.Length > 0;
	if (bRead)
	{
		SourceID = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
		bRead = RawParams.Length > 0;
	}
	if (bRead)
	{
		AbilityID = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
		bRead = RawParams.Length > 0;
	}
	if (bRead)
	{
		TemplateName = name(class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams));
		bRead = RawParams.Length > 0;
	}
	if (bRead)
	{
		TargetID = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
		bRead = RawParams.Length > 0;
	}
	if (bRead)
	{
		Count = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
		bRead = Count >= 0 && Count <= MAX_ORDER_ITEMS;
		for (i = 0; bRead && i < Count; i++)
		{
			bRead = RawParams.Length > 0;
			if (bRead)
			{
				MultiIDs.AddItem(class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams));
			}
		}
		bRead = bRead && RawParams.Length > 0;
	}
	if (bRead)
	{
		Count = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
		bRead = Count >= 0 && Count <= MAX_ORDER_ITEMS;
		for (i = 0; bRead && i < Count; i++)
		{
			bRead = RawParams.Length > 0;
			if (bRead)
			{
				Location.X = float(class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams));
				bRead = RawParams.Length > 0;
			}
			if (bRead)
			{
				Location.Y = float(class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams));
				bRead = RawParams.Length > 0;
			}
			if (bRead)
			{
				Location.Z = float(class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams));
				Locations.AddItem(Location);
			}
		}
	}
	bRead = bRead && ReadTiles(RawParams, PathTiles) && ReadTiles(RawParams, WaypointTiles);
	if (bRead && RawParams.Length > 0)
	{
		ClientIndex = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	}

	Order.Serial = Serial;
	Order.SourceID = SourceID;
	Order.AbilityID = AbilityID;
	Order.TemplateName = TemplateName;
	Order.TargetID = TargetID;
	Order.MultiIDs = MultiIDs;
	Order.Locations = Locations;
	Order.PathTiles = PathTiles;
	Order.WaypointTiles = WaypointTiles;
	Order.ClientIndex = ClientIndex;
	Order.ReceivedAt = class'XComCoop_Util'.static.Now();
	if (!bRead)
	{
		AnswerOrder(Order, 'BadOrder');
		return;
	}
	OrderQueue.AddItem(Order);
	ProcessOrderQueue();
}

/// Host (HandleOrder, and every frame while an order waits: TacticalFrame): does the client's orders
/// in the order they came (chapter 5). While the rules are in the middle of something of the host's own
/// (a move being worked out, a soldier still on its way), the order waits, at most OrderQueueSeconds;
/// before 02.12.2026 it was refused at once.
function ProcessOrderQueue()
{
	local CoopOrder Order;
	local name Reason;
	local float Waited;
	local int IndexBefore;

	while (OrderQueue.Length > 0)
	{
		Order = OrderQueue[0];
		IndexBefore = `XCOMHISTORY.GetCurrentHistoryIndex();
		Reason = DoOrder(Order.SourceID, Order.AbilityID, Order.TemplateName, Order.TargetID, Order.MultiIDs, Order.Locations,
			Order.PathTiles, Order.WaypointTiles, Order.ClientIndex);
		if (Reason == 'HostBusy')
		{
			// Now() starts again on every map; an order from another map has waited long enough.
			Waited = class'XComCoop_Util'.static.Now() - Order.ReceivedAt;
			if (Waited >= 0 && Waited < class'XComCoop_Config'.default.OrderQueueSeconds)
			{
				return;
			}
		}
		OrderQueue.Remove(0, 1);
		if (Reason == '')
		{
			// The client's soldier acts on the map, but the host's camera stays where the host has it.
			ShowOrderQuietly(IndexBefore);
		}
		AnswerOrder(Order, Reason);
		if (Reason == '')
		{
			// The player who gave the order waits for this: it goes out now, not after the usual wait.
			MirrorSendNow();
		}
	}
}

/// Host: tells the client how its order went ('' = done); the result itself goes out with the next update.
function AnswerOrder(const out CoopOrder Order, name Reason)
{
	local array<byte> Params;

	Say("Session: order " $ Order.Serial $ " from " $ OtherName() $ ": " $ Order.TemplateName $ " (ability " $ Order.AbilityID $ ") by soldier "
		$ Order.SourceID $ ", target " $ Order.TargetID $ ", " $ Order.MultiIDs.Length $ " more targets, " $ Order.Locations.Length $ " locations, "
		$ Order.PathTiles.Length $ " path tiles: " $ (Reason == '' ? "done" : "REFUSED, " $ Reason)
		$ ", index " $ `XCOMHISTORY.GetCurrentHistoryIndex() $ " (the order was built on " $ Order.ClientIndex $ ", waited "
		$ class'XComCoop_Util'.static.FormatSeconds(FMax(0.0, class'XComCoop_Util'.static.Now() - Order.ReceivedAt)) $ " s)");
	if (!class'XComCoop_Util'.static.IsConnected())
	{
		return;
	}
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Order.Serial, Params);
	// "" for done. The empty name as text is "None", not "": until 06.12.2026 that went out for every
	// order that was done, and the client's game took each one for refused (HandleOrderResult).
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(Reason == '' ? "" : string(Reason), Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(`XCOMHISTORY.GetCurrentHistoryIndex(), Params);
	SendCommand(CMD_ORDER_RESULT, Params);
}

/// Host: does one order of the client's, the way the host's own HUD does an action
/// (UITacticalHUD_AbilityContainer.ConfirmAbility, XComTacticalController.PerformPath). Returns why
/// not, or '' when the action is in the history.
function name DoOrder(int SourceID, int AbilityID, name TemplateName, int TargetID, array<int> MultiIDs, array<vector> Locations,
	array<TTile> PathTiles, array<TTile> WaypointTiles, int ClientIndex)
{
	local XComGameStateHistory History;
	local X2TacticalGameRuleset Rules;
	local XComGameState_Unit UnitState;
	local XComGameState_Ability AbilityState;
	local X2GameRuleset.GameRulesCache_Unit UnitCache;
	local X2GameRuleset.AvailableAction Action;
	local X2GameRuleset.AvailableTarget Target;
	local StateObjectReference TargetRef;
	local int i, ActionIndex, TargetIndex, IndexBefore;

	if (SessionState != eCoopState_InCampaign || !class'XComCoop_Util'.static.IsInTactical())
	{
		return 'NotInMission';
	}
	if (ClientUnitIDs.Find(SourceID) == INDEX_NONE)
	{
		return 'NotYourSoldier';
	}
	History = `XCOMHISTORY;
	Rules = `TACTICALRULES;
	UnitState = XComGameState_Unit(History.GetGameStateForObjectID(SourceID));
	if (Rules == none || UnitState == none)
	{
		return 'NotInMission';
	}
	if (bMissionEnded)
	{
		return 'MissionOver';
	}
	if (!IsOnXComSide(UnitState))
	{
		// Mind-controlled, dead or carried off since the client drew its order.
		return 'NotUnderCommand';
	}
	if (Rules.GetCachedUnitActionPlayerRef().ObjectID != UnitState.ControllingPlayer.ObjectID)
	{
		return 'NotYourTurn';
	}
	// While the host's own move is being worked out in another thread, nothing else can go in.
	if (Rules.BuildingLatentGameState || !Rules.AddNewStatesAllowed())
	{
		return 'HostBusy';
	}
	if (!Rules.GetGameRulesCache_Unit(UnitState.GetReference(), UnitCache))
	{
		return 'NoActions';
	}
	ActionIndex = INDEX_NONE;
	for (i = 0; i < UnitCache.AvailableActions.Length; i++)
	{
		if (UnitCache.AvailableActions[i].AbilityObjectRef.ObjectID == AbilityID)
		{
			ActionIndex = i;
			break;
		}
	}
	AbilityState = XComGameState_Ability(History.GetGameStateForObjectID(AbilityID));
	if (ActionIndex == INDEX_NONE || AbilityState == none || AbilityState.GetMyTemplateName() != TemplateName)
	{
		return 'AbilityGone';
	}
	Action = UnitCache.AvailableActions[ActionIndex];
	if (Action.AvailableCode != 'AA_Success')
	{
		// The game's own reason (out of action points, no target, on cooldown).
		return Action.AvailableCode;
	}
	IndexBefore = History.GetCurrentHistoryIndex();
	if (TemplateName == 'StandardMove')
	{
		return DoMoveOrder(UnitState, PathTiles, WaypointTiles, ClientIndex != IndexBefore);
	}

	TargetIndex = INDEX_NONE;
	for (i = 0; i < Action.AvailableTargets.Length; i++)
	{
		if (Action.AvailableTargets[i].PrimaryTarget.ObjectID == TargetID)
		{
			TargetIndex = i;
			break;
		}
	}
	if (TargetIndex == INDEX_NONE)
	{
		if (TargetID > 0)
		{
			return 'TargetGone';
		}
		if (Action.AvailableTargets.Length > 0 || MultiIDs.Length > 0)
		{
			// An ability aimed at a place (a grenade): the rules list no target for it, and the HUD puts
			// what the aim found in the first place of the list all the same
			// (UITacticalHUD_AbilityContainer.ConfirmAbility; the list grows by itself there). Without a
			// place in the list the game takes no targets at all (XComGameStateContext_Ability.
			// ActivateAbility_Internal): on 05.12.2026 the client's grenades blew up and hurt nobody.
			TargetIndex = 0;
		}
	}
	if (TargetIndex != INDEX_NONE && MultiIDs.Length > 0)
	{
		// What the client's targeting found around its aim, as the HUD puts it in
		// (X2TargetingMethod.GetAdditionalTargets).
		if (TargetIndex < Action.AvailableTargets.Length)
		{
			Target = Action.AvailableTargets[TargetIndex];
		}
		Target.AdditionalTargets.Length = 0;
		for (i = 0; i < MultiIDs.Length; i++)
		{
			if (History.GetGameStateForObjectID(MultiIDs[i]) != none)
			{
				TargetRef.ObjectID = MultiIDs[i];
				Target.AdditionalTargets.AddItem(TargetRef);
			}
		}
		if (TargetIndex >= Action.AvailableTargets.Length)
		{
			Action.AvailableTargets.Length = TargetIndex + 1;
		}
		Action.AvailableTargets[TargetIndex] = Target;
	}
	if (!class'XComGameStateContext_Ability'.static.ActivateAbility(Action, TargetIndex, Locations, , PathTiles, WaypointTiles)
		|| History.GetCurrentHistoryIndex() == IndexBefore)
	{
		return 'NotDone';
	}
	return '';
}

/// Host: moves one of the client's soldiers along the client's path, as
/// XComTacticalController.GameStateMoveUnitSingle does for the host's own (without the host's
/// pathing cursor and its waypoints). bStale: the campaign changed since the client drew the
/// path, so the path to the same tile is found again here.
function name DoMoveOrder(XComGameState_Unit UnitState, array<TTile> PathTiles, array<TTile> WaypointTiles, bool bStale)
{
	local XComGameStateHistory History;
	local XComTacticalController TacticalController;
	local XGUnit Visualizer, CosmeticVisualizer;
	local X2TacticalGameRulesetDataStructures.PathingInputData PathData, EmptyPathData;
	local array<X2TacticalGameRulesetDataStructures.PathingInputData> PathInput;
	local array<XComGameState_Unit> AttachedUnits;
	local array<TTile> CosmeticPath;
	local TTile Destination;
	local int i, IndexBefore;

	History = `XCOMHISTORY;
	TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	Visualizer = XGUnit(UnitState.GetVisualizer());
	if (TacticalController == none || Visualizer == none)
	{
		return 'NotInMission';
	}
	if (PathTiles.Length < 2)
	{
		return 'NoPath';
	}
	if (Visualizer.m_bIsMoving)
	{
		return 'HostBusy';
	}
	Destination = PathTiles[PathTiles.Length - 1];
	if (!Visualizer.m_kReachableTilesCache.IsTileReachable(Destination))
	{
		return 'NoPath';
	}
	if (bStale || PathTiles[0] != UnitState.TileLocation)
	{
		PathTiles.Length = 0;
		WaypointTiles.Length = 0;
		Visualizer.m_kReachableTilesCache.BuildPathToTile(Destination, PathTiles);
		if (PathTiles.Length < 2)
		{
			return 'NoPath';
		}
	}
	PathData.MovingUnitRef = UnitState.GetReference();
	PathData.MovementTiles = PathTiles;
	PathData.WaypointTiles = WaypointTiles;
	PathInput.AddItem(PathData);

	// A gremlin follows its soldier.
	UnitState.GetAttachedUnits(AttachedUnits);
	for (i = 0; i < AttachedUnits.Length; i++)
	{
		if (AttachedUnits[i] == none)
		{
			continue;
		}
		CosmeticVisualizer = XGUnit(AttachedUnits[i].GetVisualizer());
		if (CosmeticVisualizer == none)
		{
			continue;
		}
		CosmeticVisualizer.bNextMoveIsFollow = true;
		Destination.Z += UnitState.GetDesiredZTileOffsetForAttachedCosmeticUnit();
		CosmeticPath.Length = 0;
		CosmeticVisualizer.m_kReachableTilesCache.BuildPathToTile(Destination, CosmeticPath);
		if (CosmeticPath.Length == 0)
		{
			class'X2PathSolver'.static.BuildPath(AttachedUnits[i], AttachedUnits[i].TileLocation, Destination, CosmeticPath);
		}
		PathData = EmptyPathData;
		PathData.MovingUnitRef.ObjectID = AttachedUnits[i].ObjectID;
		PathData.MovementTiles = CosmeticPath;
		PathInput.AddItem(PathData);
	}

	IndexBefore = History.GetCurrentHistoryIndex();
	TacticalController.GameStateMoveUnit(Visualizer, PathInput, false);
	if (History.GetCurrentHistoryIndex() == IndexBefore)
	{
		return 'NotDone';
	}
	return '';
}

/// Client: the host's answer to an order. Done: its result comes with the host's update up to
/// HostIndex, and no new order is given before that is on screen (ClientMayGiveOrders).
function HandleOrderResult(array<byte> RawParams)
{
	local string Reason;
	local int Serial, HostIndex;

	if (bIsHost || RawParams.Length == 0)
	{
		return;
	}
	Serial = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	if (RawParams.Length > 0)
	{
		Reason = class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams);
	}
	if (RawParams.Length > 0)
	{
		HostIndex = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	}
	if (Serial == OrdersSent)
	{
		bOrderPending = false;
	}
	// "None" is what a host of a build before 06.12.2026 sends for done (AnswerOrder says why). Until
	// then every order the host did was taken for refused here: the player was told the host's game
	// "did not do that: None" each time, the aim's camera and stance were taken down under the shot that
	// was about to be shown (ReleaseRefusedAim), and the next order did not wait for this one's result.
	if (Reason == "" || Reason ~= "None")
	{
		OrderResultIndex = Max(OrderResultIndex, HostIndex);
		`log("Session: " $ OtherName() $ " did order " $ Serial $ " after "
			$ class'XComCoop_Util'.static.FormatSeconds(class'XComCoop_Util'.static.Now() - OrderSentAt) $ " s; its campaign is at index " $ HostIndex
			$ ", here " $ SyncedIndex,, 'XComCoop');
		return;
	}
	Say("Session: " $ OtherName() $ " REFUSED order " $ Serial $ ": " $ Reason);
	MoveResetUnitID = OrderSourceID;
	ReleaseRefusedAim(OrderSourceID);
	ShowBanner(strSquadTitle, Repl(Repl(strSquadOrderRefused, "%PLAYER", OtherName()), "%REASON", OrderReasonText(name(Reason))), eUIState_Warning);
}

/// Client: an order that was aimed (a shot) was not done. When the HUD sent it, the aim handed its
/// over-the-shoulder camera and the soldier's aiming stance on to the shot that was to be shown
/// (X2TargetingMethod_OverTheShoulder.Committed), and only that shot takes them down again
/// (X2Action_RemoveTargetingCamera). No shot comes, so they are taken down here. On 05.12.2026 both
/// players fired at the same enemy at once; the client's shot was refused ("TargetGone"), and its
/// soldier or its camera (the player was not sure which) stayed stuck until the player aimed at
/// something else. That this is why is read from the game's code, not seen.
function ReleaseRefusedAim(int UnitID)
{
	local XGUnit Visualizer;

	Visualizer = XGUnit(`XCOMHISTORY.GetVisualizer(UnitID));
	if (Visualizer == none)
	{
		return;
	}
	if (class'X2Action_RemoveTargetingCamera'.static.RemoveTargetingCamera(Visualizer))
	{
		`log("Session: took down the aiming camera of soldier " $ UnitID $ ", whose order was not done",, 'XComCoop');
	}
	if (Visualizer.IdleStateMachine != none && Visualizer.IdleStateMachine.bTargeting)
	{
		Visualizer.IdleStateMachine.bTargeting = false;
		Visualizer.IdleStateMachine.CheckForStanceUpdate();
	}
}

/// Client (the replay manager, every frame while orders are given): the button that fires, in the HUD
/// of an open aim. With the tutorial flag up the game greys it out after every redraw unless the
/// tutorial asked for exactly this shot (UITacticalHUD_ShotHUD.Update ends in HideShine, which
/// disables it), and the flag is up whenever the client gives orders. It still fired, but looked dead:
/// "the shoot button is grey even when he aims at an enemy" (05.12.2026). The tutorial's own way to
/// light it (IsNextAbility and IsTarget) also puts its highlight on every icon, so the button is set
/// here instead, by the game's own rule for it: a free aim, or a target.
function KeepShotButtonEnabled()
{
	local XComPresentationLayer TacticalPres;
	local UITacticalHUD HUD;
	local X2GameRuleset.AvailableAction Action;

	TacticalPres = XComPresentationLayer(class'XComCoop_Util'.static.GetPres());
	HUD = TacticalPres != none ? TacticalPres.GetTacticalHUD() : none;
	if (HUD == none || HUD.m_kShotHUD == none || !HUD.IsMenuRaised())
	{
		return;
	}
	Action = HUD.GetSelectedAction();
	if (Action.AbilityObjectRef.ObjectID <= 0)
	{
		return;
	}
	HUD.m_kShotHUD.AS_SetShotButtonDisabled(!(Action.bFreeAim
		|| (Action.AvailableTargets.Length > 0 && Action.AvailableTargets[0].PrimaryTarget.ObjectID > 0)));
}

/// Host, every frame in a mission: the ability bar takes the keyboard again once only the other
/// player's soldiers are being shown. After its player has used an ability, the bar takes no key for
/// that soldier while anything at all is being shown (UITacticalHUD_AbilityContainer.
/// CanAcceptAbilityInput), so that the soldier's own action is seen first. With a client that gives
/// orders all through the turn something is shown nearly always. On 05.12.2026 the host's player said
/// Space did not fire (the mouse does not ask this question); this is the likely reason, read from the
/// game's code. The client's game does the same when its orders begin (OnOrderModeBegan).
function FreeHostAbilityKeys()
{
	local XComPresentationLayer TacticalPres;
	local UITacticalHUD HUD;

	if (!bTacticalHosting || bMissionEnded || !class'XComCoop_Config'.default.bQuietOtherPlayersActions || !ClientPresent())
	{
		return;
	}
	TacticalPres = XComPresentationLayer(class'XComCoop_Util'.static.GetPres());
	HUD = TacticalPres != none ? TacticalPres.GetTacticalHUD() : none;
	if (HUD == none || HUD.m_kAbilityHUD == none || HUD.m_kAbilityHUD.LastActiveUnitRef.ObjectID == 0)
	{
		return;
	}
	if (class'XComGameStateVisualizationMgr'.static.VisualizerBusy() && !AnythingLoudShown())
	{
		HUD.m_kAbilityHUD.LastActiveUnitRef.ObjectID = 0;
	}
}

/// Host, for the log (TacticalFrame, every TacticalTickSeconds in a mission with the other player in it):
/// what holds this player's controls back while the other player's soldiers act. The game takes no new
/// ability while an action that blocks is shown (XComGameStateVisualizationMgr.
/// VisualizerBlockingAbilityActivation, which the HUD asks); the other player's shot does not
/// (XComCoop_Action_Fire), the rest is the game's own. On 10.12.2026 the players said the shots still waited
/// for each other, and the host's log could not say what held its player. Only what is not the host's own:
/// that its own shot holds it is the game's way. Written when it changes.
function WatchHostControls()
{
	local WorldInfo World;
	local X2Action Action;
	local XComGameStateContext LastContext;
	local string Held;
	local int By, Count;
	local bool bOtherActs;

	World = class'WorldInfo'.static.GetWorldInfo();
	if (World != none && bTacticalHosting && !bMissionEnded && ClientPresent()
		&& class'XComGameStateVisualizationMgr'.static.VisualizerBusy())
	{
		foreach World.DynamicActors(class'X2Action', Action)
		{
			if (Action.bCompleted || Action.StateChangeContext == none)
			{
				continue;
			}
			if (Action.StateChangeContext != LastContext)
			{
				LastContext = Action.StateChangeContext;
				By = OrderedBy(LastContext);
				bOtherActs = bOtherActs || By == 2;
			}
			if (By == 1 || !Action.BlocksAbilityActivation())
			{
				continue;
			}
			Count++;
			if (Count <= 3)
			{
				Held $= (Held != "" ? "; " : "") $ DescribeShown(LastContext, Action) $ (By == 2 ? " (" $ OtherName() $ "'s)" : " (nobody's)");
			}
		}
		if (!bOtherActs)
		{
			Held = "";
		}
	}
	if (Held == HostControlsHeldBy)
	{
		return;
	}
	if (Held != "")
	{
		`log("Session: while " $ OtherName() $ "'s soldiers act, this player's abilities are held by " $ Count
			$ " actions: " $ Held,, 'XComCoop');
	}
	else
	{
		`log("Session: this player's abilities are no longer held by anything of " $ OtherName() $ "'s",, 'XComCoop');
	}
	HostControlsHeldBy = Held;
}

/// Client: why an order was not done, in words. The game's own codes (AA_...) and the rarer ones
/// are shown as they are.
function string OrderReasonText(name Reason)
{
	switch (Reason)
	{
	case 'NotUnderCommand':
		return strOrderNotUnderCommand;
	case 'NotYourTurn':
		return strOrderNotYourTurn;
	case 'HostBusy':
		return strOrderHostBusy;
	case 'AbilityGone':
	case 'TargetGone':
	case 'NoActions':
	case 'NoPath':
		return strOrderNoLongerPossible;
	default:
		return string(Reason);
	}
}

// --- Phase 5: a soldier's action takes only its own player's camera ---------------------------------
//
// DESIGN.md, chapter 5: what a soldier does is shown with its camera only to the player who commands
// it. The other player sees the soldier move and shoot on the map, but keeps the camera and the
// controls. On 03.12.2026 the host's camera went to every move and shot of the client's soldiers, and
// the client's to the host's.
//
// The game shows a game state with a tree of actions. The ones that take the camera (the camera that
// follows a move, the action camera of a shot, the look-at before an ability) leave it alone when they
// are marked the way the game marks every action once its player has selected another soldier
// (XComCoop_QuietAction). Here that mark is set on the actions that show what the other player ordered:
// - Host: right after it has done an order of the client's (ShowOrderQuietly).
// - Client: right after the host's frames are put in for showing (XComCoop_WatchReplayMgr.StepHostFrames).
// Both before any of those actions has run. What the enemy does, a pod that wakes, overwatch shots and
// the mission's own films are shown to both, as before.
//
// On the client that is half of it: the replay stopped the player's orders for everything the host
// did. Now the orders go on while the frames that arrive hold nothing but the host's own soldiers at
// work (FramesKeepOrders), and start again as soon as nothing of this player's own is being shown
// (XComCoop_WatchReplayMgr.IsShownForOrders).

/// Both: is this unit one the other player commands in this mission right now?
function bool IsOtherPlayersUnit(int UnitID)
{
	local XComGameState_Unit UnitState;

	if (UnitID <= 0)
	{
		return false;
	}
	if (bIsHost)
	{
		// Not while the client is away: then the host uses its soldiers, and sees them the usual way.
		return bTacticalHosting && ClientUnitIDs.Find(UnitID) != INDEX_NONE && ClientPresent();
	}
	// A client with no soldiers of its own only watches, and sees everything the usual way.
	if (!bWatchingTactical || OwnedUnitIDs.Length == 0 || OwnedUnitIDs.Find(UnitID) != INDEX_NONE)
	{
		return false;
	}
	// Everything else on XCOM's side is the host's. A soldier under the aliens' mind control is theirs.
	UnitState = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(UnitID));
	return UnitState != none && UnitState.GetTeam() == eTeam_XCom;
}

/// Both: does this frame show something the other player ordered one of its soldiers to do? An action
/// of such a soldier, in a chain of events that such an action started: the order itself and what the
/// soldier does because of it (the second shot of a double shot). Not reaction fire (overwatch): the
/// game shows that with a sequence of cameras and slow motion of its own (X2ReactionFireSequencer),
/// which the mark does not reach. And not what a soldier does because of the enemy or the turn.
function bool IsOtherPlayersAction(XComGameStateContext Context)
{
	local XComGameStateContext_Ability Ability, FirstAbility;
	local XComGameState First;
	local X2ReactionFireSequencer Sequencer;

	Ability = XComGameStateContext_Ability(Context);
	if (Ability == none || !IsOtherPlayersUnit(Ability.InputContext.SourceObject.ObjectID))
	{
		return false;
	}
	Sequencer = class'XComTacticalGRI'.static.GetReactionFireSequencer();
	if (Sequencer != none && Sequencer.IsReactionFire(Ability))
	{
		return false;
	}
	First = Context.GetFirstStateInEventChain();
	FirstAbility = First != none ? XComGameStateContext_Ability(First.GetContext()) : Ability;
	return FirstAbility != none && IsOtherPlayersUnit(FirstAbility.InputContext.SourceObject.ObjectID);
}

/// Both: every action that shows what the other player's soldiers were ordered to do, in frames after
/// AfterIndex, is told to leave the camera alone. Called when those frames have just been put in for
/// showing, before any of their actions has run. Returns how many actions were marked.
function int QuietOtherPlayersActions(int AfterIndex)
{
	local XComGameStateVisualizationMgr VisMgr;
	local WorldInfo World;
	local X2Action Action;
	local XComCoop_Action_Fire Shot;
	local X2Action_CameraFollowUnit Follow;
	local array<X2Action> Hacks;
	local XComGameStateContext Context, LastContext;
	local bool bLastQuiet;
	local int Count;

	if (!class'XComCoop_Config'.default.bQuietOtherPlayersActions || !class'XComCoop_Util'.static.IsInTactical())
	{
		return 0;
	}
	VisMgr = `XCOMVISUALIZATIONMGR;
	World = class'WorldInfo'.static.GetWorldInfo();
	if (VisMgr == none || World == none)
	{
		return 0;
	}
	foreach World.DynamicActors(class'X2Action', Action)
	{
		Context = Action.StateChangeContext;
		if (Context == none || Context.AssociatedState == none || Context.AssociatedState.HistoryIndex <= AfterIndex)
		{
			continue;
		}
		// A film is only moved on while it has its camera (XComCoop_WatchReplayMgr.GuardActions); the
		// few there are in a soldier's own action play for both players.
		if (X2Action_PlayMatinee(Action) != none)
		{
			continue;
		}
		if (Context != LastContext)
		{
			LastContext = Context;
			bLastQuiet = IsOtherPlayersAction(Context);
		}
		if (!bLastQuiet)
		{
			continue;
		}
		if (X2Action_Hack(Action) != none && class'XComCoop_Config'.default.bOwnerDecidesHacks)
		{
			// The hacking screen is the hacker's own player's; taken out after this loop (HideOtherPlayersHack).
			Hacks.AddItem(Action);
			continue;
		}
		// The camera that follows a move is put on the stack by the move's first action, which is done
		// at once for a player's soldier and leaves the camera there (X2Action_CameraFollowUnit). The
		// frames' first actions run as they are put in, before this mark can be set, so that action may
		// be done already with its camera up: it is taken off again, the way the game does when its
		// player selects another soldier.
		Follow = X2Action_CameraFollowUnit(Action);
		if (Follow != none && Follow.FollowCamera != none)
		{
			Follow.HandleNewUnitSelection();
			Count++;
		}
		if (class'XComCoop_QuietAction'.static.Quiet(Action))
		{
			Count++;
		}
		// The shot does not hold this player's controls either (XComCoop_Action_Fire).
		Shot = XComCoop_Action_Fire(Action);
		if (Shot != none)
		{
			Shot.bOtherPlayers = true;
		}
	}
	foreach Hacks(Action)
	{
		if (HideOtherPlayersHack(VisMgr, Action))
		{
			Count++;
		}
	}
	if (Count > 0)
	{
		// While something is being shown, the game lets its player move the camera only when the first
		// action of it all carries the mark (X2Camera_FollowMouseCursor.ShouldScrollCamera: "unless
		// quick selecting a new unit"). That action is a marker and takes no camera itself.
		if (X2Action_MarkerTreeInsertBegin(VisMgr.VisualizationTree) != none)
		{
			class'XComCoop_QuietAction'.static.Quiet(VisMgr.VisualizationTree, true);
		}
		`log("Session: " $ OtherName() $ "'s soldiers act after index " $ AfterIndex $ ": " $ Count
			$ " actions are shown without this player's camera",, 'XComCoop');
	}
	return Count;
}

/// Host (ProcessOrderQueue): an order of the client's is in the history. What it shows is put in now
/// and marked before any of it plays. The visualization manager would put the new frames in on its
/// next tick, and their first actions could run before this mod's own tick came round; so its tick's
/// work is done here, once more, the way the game's replay does after it has put frames in
/// (XComReplayMgr.StepReplayForward).
function ShowOrderQuietly(int IndexBefore)
{
	local XComGameStateVisualizationMgr VisMgr;

	if (!class'XComCoop_Config'.default.bQuietOtherPlayersActions || !ClientPresent())
	{
		return;
	}
	if (QuietPendingFrom <= 0 || IndexBefore < QuietPendingFrom)
	{
		QuietPendingFrom = IndexBefore;
	}
	VisMgr = `XCOMVISUALIZATIONMGR;
	if (VisMgr != none)
	{
		VisMgr.Tick(0.0);
	}
	QuietShownOrders();
}

/// Host (ShowOrderQuietly, and every frame while something waits: TacticalFrame): marks what the
/// client's orders show, once it is in for showing.
function QuietShownOrders()
{
	local XComGameStateVisualizationMgr VisMgr;
	local XComTacticalController TacticalController;

	if (QuietPendingFrom <= 0)
	{
		return;
	}
	VisMgr = `XCOMVISUALIZATIONMGR;
	if (VisMgr == none || !bTacticalHosting || bMissionEnded)
	{
		QuietPendingFrom = 0;
		return;
	}
	if (VisMgr.GetCurrenHistoryFrame() <= QuietPendingFrom)
	{
		// The manager could not take new frames this moment; it does on one of its own ticks.
		return;
	}
	if (QuietOtherPlayersActions(QuietPendingFrom) > 0)
	{
		// When all of it has been shown, the game selects the host's soldier again
		// (XComTacticalController.OnVisualizationIdle): the cursor and the camera go back to it, and an
		// aim the host has open is closed. The game skips that when its player picked a soldier while
		// something was being shown, and takes this flag down again itself. The host's own business
		// is the same case here.
		// Only while nothing of the host's own is being shown: with the flag up the game also leaves the
		// camera where the player last had it when a camera of an action hands back
		// (X2Camera_FollowMouseCursor.Activated), and skips going back to the host's own soldier when
		// that soldier's own action is over. On 05.12.2026 the host's player said its camera did not
		// follow its own soldiers, with a client that gave orders all through the turn; this is the
		// likely reason, read from the game's code and not seen in a log.
		TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
		if (TacticalController != none && !AnythingLoudShown())
		{
			TacticalController.bManuallySwitchedUnitsWhileVisualizerBusy = true;
		}
		// That selection also redrew the host's ability bar and the blue border around its soldier.
		RefreshHudForOtherPlayer();
	}
	QuietPendingFrom = 0;
}

/// Both: is anything being shown that may still take this player's camera? An action that is not done
/// and does not carry the mark: this player's own soldier, the enemy, the mission's script.
function bool AnythingLoudShown()
{
	local WorldInfo World;
	local X2Action Action;

	World = class'WorldInfo'.static.GetWorldInfo();
	if (World == none)
	{
		return false;
	}
	foreach World.DynamicActors(class'X2Action', Action)
	{
		if (!Action.bCompleted && !Action.bNewUnitSelected)
		{
			return true;
		}
	}
	return false;
}

/// Both: the other player's soldier has acted in the campaign, and this player's own soldier is still
/// under control. Its ability bar, its list of targets and the blue border around where it can go
/// are drawn again from the campaign as it is now: an enemy the other soldier killed is no target any
/// more, and a tile it took cannot be walked to. The game redraws these when everything has been
/// shown and when the border comes back after the soldier's own action (XComTacticalController.
/// OnVisualizationIdle; XComTacticalInput, ActiveUnit_Moving.Tick); the other player's actions do not
/// wait for that here. Not under an aim that is open (the redraw would pick its first target again),
/// not while the HUD is hidden (a film plays), and the border only while a soldier is being moved about.
function bool RefreshHudForOtherPlayer()
{
	local XComTacticalController TacticalController;
	local XComPresentationLayer TacticalPres;
	local UITacticalHUD HUD;
	local bool bDrawn;

	TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	if (TacticalController == none || TacticalController.GetActiveUnitStateRef().ObjectID <= 0)
	{
		return false;
	}
	TacticalPres = XComPresentationLayer(TacticalController.Pres);
	HUD = TacticalPres != none ? TacticalPres.GetTacticalHUD() : none;
	if (HUD != none && HUD.bIsVisible && !HUD.IsMenuRaised())
	{
		HUD.Update();
		bDrawn = true;
	}
	if (TacticalController.m_kPathingPawn != none && TacticalController.GetInputState() == 'ActiveUnit_Moving')
	{
		TacticalController.m_kPathingPawn.UpdateTileCacheVisuals();
	}
	// False = not now (an aim is open, or the HUD is hidden); the caller may ask again.
	return bDrawn;
}

/// Host (XComCoop_XGPlayer, which the game asks for the next soldier to put under control): is this
/// a soldier the host's own game must keep its hands off? The client's, while they are the client's
/// to use; and every soldier once the host has pressed End Turn and waits for the client. As
/// GuardHostSelection, which still takes away what the host selects by hand.
function bool HostKeepsOffUnit(int UnitID)
{
	if (!bIsHost || !bTacticalHosting || bMissionEnded || ClientUnitIDs.Length == 0
		|| !class'XComCoop_Config'.default.bHostKeepsOffClientSoldiers || !ClientUnitsReserved())
	{
		return false;
	}
	return bHostEndTurnVote || ClientUnitIDs.Find(UnitID) != INDEX_NONE;
}

// --- Phase 5: a hack belongs to the player who owns the hacker ---------------------------------------
//
// A hack is two abilities. The first (Hack, the GREMLIN's, Haywire, the SKULLJACK) costs nothing yet;
// what it shows is an action that opens the hacking screen and waits for the player (X2Action_Hack).
// On that screen the player picks the reward to go for and starts the hack; the screen then submits
// the second ability, which finalizes it. The rules read the reward and its chances straight off the
// open screen (X2Ability_DefaultAbilitySet.FinalizeHackAbility_BuildGameState), and the screen shows
// the roll the moment it has submitted. So on 03.12.2026 a hack by the client's soldier would have
// opened the screen in the host's game, for the host to decide.
//
// Now the screen opens only in the game of the player who owns the hacker:
// - The other player's game does not get the action with the screen at all (HideOtherPlayersHack,
//   from QuietOtherPlayersActions). The game's own multiplayer leaves it out the same way
//   (HackAbility_BuildVisualization: "only run the X2Action_Hack on the player that is performing the
//   hack"). What the finalized hack shows comes later and finds its own place (XComCoop_Templates).
// - Host, its own hacker: the game's own flow, untouched.
// - Client, its own hacker: the screen is the game's own, and takes input because the tutorial flag is
//   on while it is up (XComCoop_WatchReplayMgr.GuardActions). What it submits comes to the replay
//   manager like every action of the HUD's; SubmitHackChoice sends the reward and the roll to the
//   host (CMD_HACK), and the screen goes on to show that roll. The host finalizes the hack with that
//   reward and that roll (DoHackChoice), through a stand-in for the screen the rules look for.
//   The roll is the client's: the screen shows it before any answer could come. Everything else in a
//   mission the host rolls (DESIGN.md, chapter 1).
//   Backing out goes the same way: the game's screen has no cancel in a replay, so this mod's screen
//   class allows it for the player's own hack (XComCoop_UIHackingScreen); what the screen submits then
//   is the ability that cancels the hack, and the host does that one.

/// Both: the other player's soldier starts a hack. The action that would open the hacking screen here
/// and wait for it is taken out of what is shown; a marker stands in its place, so everything around
/// it keeps its order. False when the action runs already (the frames were marked late): its screen
/// is open, and taking it out now would leave that screen behind.
function bool HideOtherPlayersHack(XComGameStateVisualizationMgr VisMgr, X2Action HackAction)
{
	local X2Action_MarkerNamed Marker;
	local XComGameStateVisualizationMgr.VisualizationActionMetadata Metadata;

	if (VisMgr == none || HackAction == none || !HackAction.IsInState('WaitingToStart'))
	{
		Say("Session: WARNING " $ OtherName() $ "'s hack is being shown here already; its hacking screen may open in this game");
		return false;
	}
	Marker = X2Action_MarkerNamed(class'X2Action'.static.CreateVisualizationActionClass(class'X2Action_MarkerNamed', HackAction.StateChangeContext));
	if (Marker == none)
	{
		return false;
	}
	Marker.SetName("XComCoopOtherPlayersHack");
	Metadata = HackAction.Metadata;
	Marker.SetMetadata(Metadata);
	VisMgr.ReplaceNode(Marker, HackAction);
	`log("Session: " $ OtherName() $ "'s soldier hacks; the hacking screen opens only in that player's game",, 'XComCoop');
	return true;
}

/// Client (the replay manager): is this the hacking action of one of this player's own soldiers?
/// While it waits or runs, the game's hacking screen must take the player's input.
function bool IsOwnHack(X2Action Action)
{
	local XComGameStateContext_Ability Ability;

	if (bIsHost || !bWatchingTactical || !class'XComCoop_Config'.default.bOwnerDecidesHacks || X2Action_Hack(Action) == none)
	{
		return false;
	}
	Ability = XComGameStateContext_Ability(Action.StateChangeContext);
	return Ability != none && OwnedUnitIDs.Find(Ability.InputContext.SourceObject.ObjectID) != INDEX_NONE;
}

/// Client (XComCoop_UIHackingScreen): is this the hacking screen of one of this player's own soldiers?
/// There the player decides, so it may also back out (the game's screen has no cancel in a replay).
function bool OwnsHackScreen(UIHackingScreen HackScreen)
{
	return !bIsHost && bWatchingTactical && class'XComCoop_Config'.default.bOwnerDecidesHacks && HackScreen != none
		&& HackScreen.UnitState != none && OwnedUnitIDs.Find(HackScreen.UnitState.ObjectID) != INDEX_NONE;
}

/// Client (the replay manager, from inside the hacking screen's own call): the screen of this
/// player's soldier submitted the ability that finalizes the hack (the player started it) or the one
/// that cancels it (the player backed out). It is not done here; it goes to the host, a finalized
/// hack with the reward the player went for and the roll in the context. The screen reads that same
/// roll from the context right after this and shows it. True = sent.
function bool SubmitHackChoice(XComGameStateContext Context)
{
	local XComGameStateContext_Ability Ability;
	local XComPlayerController LocalController;
	local XComPresentationLayer TacticalPres;
	local UIHackingScreen HackScreen;
	local array<byte> Params;
	local int SourceID, AbilityID, Option, Roll;
	local bool bCancel;

	Ability = XComGameStateContext_Ability(Context);
	if (bIsHost || !bWatchingTactical || Ability == none || !class'XComCoop_Config'.default.bOwnerDecidesHacks)
	{
		return false;
	}
	LocalController = XComPlayerController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	TacticalPres = LocalController != none ? XComPresentationLayer(LocalController.Pres) : none;
	if (TacticalPres == none || TacticalPres.ScreenStack == none)
	{
		return false;
	}
	HackScreen = UIHackingScreen(TacticalPres.ScreenStack.GetScreen(class'UIHackingScreen'));
	if (HackScreen == none)
	{
		return false;
	}
	AbilityID = Ability.InputContext.AbilityRef.ObjectID;
	bCancel = HackScreen.CancelHackAbility != none && HackScreen.CancelHackAbility.ObjectID == AbilityID;
	if (!bCancel && (HackScreen.FinalizeHackAbility == none || HackScreen.FinalizeHackAbility.ObjectID != AbilityID))
	{
		return false;
	}
	SourceID = Ability.InputContext.SourceObject.ObjectID;
	if (OwnedUnitIDs.Find(SourceID) == INDEX_NONE || !class'XComCoop_Util'.static.IsConnected())
	{
		Say("Session: WARNING the hack of soldier " $ SourceID $ " was not sent to " $ OtherName()
			$ (OwnedUnitIDs.Find(SourceID) == INDEX_NONE ? " (not this player's soldier)" : " (not connected)"));
		return false;
	}
	if (!bCancel)
	{
		Option = HackScreen.SelectedHackRewardOption;
		Roll = Ability.ResultContext.StatContestResult;
	}
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(SourceID, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(AbilityID, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Ability.InputContext.PrimaryTarget.ObjectID, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Option, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Roll, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(SyncedIndex, Params);
	SendCommand(CMD_HACK, Params);
	Say("Session: hack to " $ OtherName() $ ": " $ Ability.InputContext.AbilityTemplateName $ " (ability " $ AbilityID
		$ ") by soldier " $ SourceID $ " on " $ Ability.InputContext.PrimaryTarget.ObjectID
		$ (bCancel ? ", cancelled" : ", reward " $ Option $ ", roll " $ Roll) $ ", built on index " $ SyncedIndex);
	return true;
}

/// Host: what the client's player chose on its hacking screen. Done as soon as the rules can take it
/// (ProcessHackChoice).
function HandleHackChoice(array<byte> RawParams)
{
	local CoopHackChoice Choice;
	local array<int> Values;

	if (!bIsHost)
	{
		return;
	}
	while (RawParams.Length > 0 && Values.Length < 6)
	{
		Values.AddItem(class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams));
	}
	if (Values.Length < 5)
	{
		Say("Session: WARNING a hack from " $ OtherName() $ " could not be read (" $ Values.Length $ " values)");
		return;
	}
	Choice.UnitID = Values[0];
	Choice.AbilityID = Values[1];
	Choice.TargetID = Values[2];
	Choice.Option = Values[3];
	Choice.Roll = Values[4];
	Choice.ClientIndex = Values.Length > 5 ? Values[5] : 0;
	Choice.ReceivedAt = class'XComCoop_Util'.static.Now();
	HackChoice = Choice;
	bHackChoiceWaiting = true;
	ProcessHackChoice();
}

/// Host (HandleHackChoice, and every frame while one waits: TacticalFrame): finalizes the client's
/// hack. While the rules are in the middle of something it waits, as an order does (OrderQueueSeconds);
/// while the host has a hacking screen of its own open it waits for that, because the rules would
/// read the host's screen.
function ProcessHackChoice()
{
	local array<byte> Params;
	local name Reason;
	local float Waited;

	if (!bHackChoiceWaiting)
	{
		return;
	}
	Reason = DoHackChoice();
	if (Reason == 'HostHacking')
	{
		return;
	}
	if (Reason == 'HostBusy')
	{
		// Now() starts again on every map; a choice from another map has waited long enough.
		Waited = class'XComCoop_Util'.static.Now() - HackChoice.ReceivedAt;
		if (Waited >= 0 && Waited < class'XComCoop_Config'.default.OrderQueueSeconds)
		{
			return;
		}
	}
	bHackChoiceWaiting = false;
	Say("Session: hack from " $ OtherName() $ ": ability " $ HackChoice.AbilityID $ " by soldier " $ HackChoice.UnitID $ " on "
		$ HackChoice.TargetID $ ", reward " $ HackChoice.Option $ ", roll " $ HackChoice.Roll $ ": " $ (Reason == '' ? "done" : "REFUSED, " $ Reason)
		$ ", index " $ `XCOMHISTORY.GetCurrentHistoryIndex() $ " (built on " $ HackChoice.ClientIndex $ ")");
	if (Reason != '' && class'XComCoop_Util'.static.IsConnected())
	{
		// Told as an order that was not done (number 0 is none of the client's own): its screen
		// showed a result that did not happen here.
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(0, Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Reason), Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(`XCOMHISTORY.GetCurrentHistoryIndex(), Params);
		SendCommand(CMD_ORDER_RESULT, Params);
	}
}

/// Host: finalizes the hack of the client's soldier with the reward and the roll from the client's
/// screen, the way the game's own hacking screen does it (UIHackingScreen.InitiateHack). The rules
/// take the reward and the chances from the hacking screen they find in the screen stack; there is
/// none here, so a stand-in is put there for the moment it takes: a hacking screen that is never
/// opened, with the numbers the real one would hold. Returns why not, or '' when the hack is in the history.
function name DoHackChoice()
{
	local XComGameStateHistory History;
	local X2TacticalGameRuleset Rules;
	local XComGameState_Unit UnitState;
	local XComGameState_Ability AbilityState;
	local XComGameState_BaseObject TargetState;
	local Hackable HackTarget;
	local XComPlayerController LocalController;
	local XComPresentationLayer TacticalPres;
	local UIHackingScreen StandIn;
	local X2HackRewardTemplateManager RewardManager;
	local X2HackRewardTemplate RewardTemplate;
	local array<name> RewardNames;
	local XComGameStateContext_Ability FinalContext;
	local int i, IndexBefore, Role;

	if (SessionState != eCoopState_InCampaign || !class'XComCoop_Util'.static.IsInTactical())
	{
		return 'NotInMission';
	}
	if (ClientUnitIDs.Find(HackChoice.UnitID) == INDEX_NONE)
	{
		return 'NotYourSoldier';
	}
	History = `XCOMHISTORY;
	Rules = `TACTICALRULES;
	UnitState = XComGameState_Unit(History.GetGameStateForObjectID(HackChoice.UnitID));
	if (Rules == none || UnitState == none)
	{
		return 'NotInMission';
	}
	if (bMissionEnded)
	{
		return 'MissionOver';
	}
	if (!IsOnXComSide(UnitState))
	{
		return 'NotUnderCommand';
	}
	if (Rules.GetCachedUnitActionPlayerRef().ObjectID != UnitState.ControllingPlayer.ObjectID)
	{
		return 'NotYourTurn';
	}
	if (Rules.BuildingLatentGameState || !Rules.AddNewStatesAllowed())
	{
		return 'HostBusy';
	}
	AbilityState = XComGameState_Ability(History.GetGameStateForObjectID(HackChoice.AbilityID));
	if (AbilityState == none || AbilityState.OwnerStateObject.ObjectID != HackChoice.UnitID)
	{
		return 'AbilityGone';
	}
	Role = HackAbilityRole(UnitState, AbilityState.GetMyTemplateName());
	if (Role == 0)
	{
		return 'AbilityGone';
	}
	TargetState = History.GetGameStateForObjectID(HackChoice.TargetID);
	HackTarget = Hackable(TargetState);
	if (HackTarget == none)
	{
		return 'TargetGone';
	}
	if (Role == 2)
	{
		// The player backed out: the ability that cancels the hack, as the game's screen submits it
		// (UIHackingScreen.OnCancel). It shows nothing and needs no screen.
		IndexBefore = History.GetCurrentHistoryIndex();
		FinalContext = class'XComGameStateContext_Ability'.static.BuildContextFromAbility(AbilityState, HackChoice.TargetID);
		if (FinalContext != none)
		{
			Rules.SubmitGameStateContext(FinalContext);
		}
		`log("Session: " $ OtherName() $ " backed out of the hack by soldier " $ HackChoice.UnitID $ " (" $ AbilityState.GetMyTemplateName() $ ")",, 'XComCoop');
		return History.GetCurrentHistoryIndex() == IndexBefore ? 'NotDone' : '';
	}
	LocalController = XComPlayerController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	TacticalPres = LocalController != none ? XComPresentationLayer(LocalController.Pres) : none;
	if (TacticalPres == none || TacticalPres.ScreenStack == none)
	{
		return 'NotInMission';
	}
	if (TacticalPres.ScreenStack.GetScreen(class'UIHackingScreen') != none)
	{
		return 'HostHacking';
	}

	StandIn = TacticalPres.Spawn(class'UIHackingScreen', TacticalPres);
	if (StandIn == none)
	{
		return 'NotDone';
	}
	// What UIHackingScreen.InitScreen and PopulateResultsInfo fill in, without the screen itself.
	RewardManager = class'X2HackRewardTemplateManager'.static.GetHackRewardTemplateManager();
	RewardNames = HackTarget.GetHackRewards(AbilityState.GetMyTemplateName());
	for (i = 0; i < RewardNames.Length; i++)
	{
		RewardTemplate = RewardManager.FindHackRewardTemplate(RewardNames[i]);
		if (RewardTemplate != none)
		{
			StandIn.HackRewards.AddItem(RewardTemplate);
		}
	}
	StandIn.HackRollMods = HackTarget.GetHackRewardRollMods();
	StandIn.FinalizeHackAbility = AbilityState;
	StandIn.HackOffense = class'X2AbilityToHitCalc_Hacking'.static.GetHackAttackForUnit(UnitState, AbilityState);
	StandIn.HackDefense = class'X2AbilityToHitCalc_Hacking'.static.GetHackDefenseForTarget(TargetState);
	// Rewards 1 and 2 can be gone for; 0 is what a failed hack gives.
	StandIn.SelectedHackRewardOption = (HackChoice.Option >= 1 && HackChoice.Option < StandIn.HackRewards.Length) ? HackChoice.Option : 1;
	if (StandIn.HackRewards.Length < 2 || StandIn.HackDefense <= 0)
	{
		StandIn.Destroy();
		return 'TargetGone';
	}

	IndexBefore = History.GetCurrentHistoryIndex();
	FinalContext = class'XComGameStateContext_Ability'.static.BuildContextFromAbility(AbilityState, HackChoice.TargetID);
	if (FinalContext != none)
	{
		// The roll the client's screen has shown its player.
		FinalContext.ResultContext.StatContestResult = Clamp(HackChoice.Roll, 0, 99);
		// At the bottom of the stack, where nothing takes it for the screen on top, and only for this call.
		TacticalPres.ScreenStack.Screens.AddItem(StandIn);
		Rules.SubmitGameStateContext(FinalContext);
		TacticalPres.ScreenStack.Screens.RemoveItem(StandIn);
	}
	StandIn.Destroy();
	if (History.GetCurrentHistoryIndex() == IndexBefore)
	{
		return 'NotDone';
	}
	// The result plays on the map; the host keeps its camera (and the loot window of the client's
	// soldier closes by itself: XComCoop_UILootListener).
	ShowOrderQuietly(IndexBefore);
	return '';
}

/// Host: what is this ability to one of this soldier's hacks? 1 = it finalizes one, 2 = it cancels one,
/// 0 = neither. Some ability of the soldier's names it as the one to finalize or to cancel with
/// (X2AbilityTemplate.FinalizeAbilityName, CancelAbilityName).
function int HackAbilityRole(XComGameState_Unit UnitState, name TemplateName)
{
	local XComGameStateHistory History;
	local XComGameState_Ability AbilityState;
	local X2AbilityTemplate Template;
	local int i;

	if (UnitState == none || TemplateName == '')
	{
		return 0;
	}
	History = `XCOMHISTORY;
	for (i = 0; i < UnitState.Abilities.Length; i++)
	{
		AbilityState = XComGameState_Ability(History.GetGameStateForObjectID(UnitState.Abilities[i].ObjectID));
		Template = AbilityState != none ? AbilityState.GetMyTemplate() : none;
		if (Template == none)
		{
			continue;
		}
		if (Template.FinalizeAbilityName == TemplateName)
		{
			return 1;
		}
		if (Template.CancelAbilityName == TemplateName)
		{
			return 2;
		}
	}
	return 0;
}

/// Client: do the orders go on while the host's soldiers act (both switches in XComCoop.ini)?
function bool KeepsOrdersWhileHostActs()
{
	return class'XComCoop_Config'.default.bClientOrdersWhileHostActs && class'XComCoop_Config'.default.bQuietOtherPlayersActions;
}

/// Client (the replay manager, while the player may give orders): frames From..To have arrived. True
/// when the player can go on giving orders while they are put in and shown: none of them is one this
/// player must see. The log says which frame stopped the orders.
function bool FramesKeepOrders(int From, int To)
{
	local XComGameStateHistory History;
	local XComGameState GameState;
	local XComGameStateContext Context;
	local int i;

	if (!KeepsOrdersWhileHostActs())
	{
		return false;
	}
	History = `XCOMHISTORY;
	for (i = From; i <= To; i++)
	{
		GameState = History.GetGameStateFromHistory(i);
		Context = none;
		if (GameState != none)
		{
			Context = GameState.GetContext();
		}
		if (Context == none || NeedsPlayersEyes(Context))
		{
			`log("Session: orders stop for frame " $ i $ ", this player's to see: "
				$ (Context != none ? DescribeContext(Context) : "not there"),, 'XComCoop');
			return false;
		}
	}
	return true;
}

/// Client (the replay manager, right after frames after From were put in while the player gives orders):
/// does a frame of the mission's script among them show something this player must see? The script's
/// frames go in with the orders on (NeedsPlayersEyes); what they show is known only once they are in. Most
/// show nothing: an event of the script (a unit killed, a turn begun) has nothing to show, and neither has
/// most of what it sets off (a counter counted, a line written); only an operation with a visualization of
/// its own does (X2KismetSeqOpVisualizer: a camera, a film, a message, a voice line). A voice line and the
/// game's small actions stop nothing here either (ShowsNothingInTheWay).
function bool ScriptShowsSomething(int From)
{
	local WorldInfo World;
	local X2Action Action;
	local XComGameStateContext Context;

	World = class'WorldInfo'.static.GetWorldInfo();
	if (World == none)
	{
		return false;
	}
	foreach World.DynamicActors(class'X2Action', Action)
	{
		Context = Action.StateChangeContext;
		if (Action.bCompleted || XComGameStateContext_Kismet(Context) == none || Context.AssociatedState == none
			|| Context.AssociatedState.HistoryIndex <= From || ShowsNothingInTheWay(Action))
		{
			continue;
		}
		`log("Session: orders stop: the mission's script shows something (" $ DescribeShown(Context, Action) $ ")",, 'XComCoop');
		return true;
	}
	return false;
}

/// Client (the replay manager, before frames From..To are put in): is an evacuation among them? Such
/// frames are put in with the tutorial flag down (XComCoop_WatchReplayMgr.StepHostFrames). By the
/// ability's name, so a mod's own evacuation ability that begins the same way counts too.
function bool FramesHaveEvacuation(int From, int To)
{
	local XComGameStateHistory History;
	local XComGameState GameState;
	local XComGameStateContext_Ability Ability;
	local int i;

	History = `XCOMHISTORY;
	for (i = From; i <= To; i++)
	{
		GameState = History.GetGameStateFromHistory(i);
		if (GameState == none)
		{
			continue;
		}
		Ability = XComGameStateContext_Ability(GameState.GetContext());
		if (Ability != none && Left(string(Ability.InputContext.AbilityTemplateName), 4) ~= "Evac")
		{
			return true;
		}
	}
	return false;
}

/// Client: must this player see this frame play, and so stop giving orders until it has? Everything
/// a soldier or an alien does except what the host ordered its own soldiers to do; a pod that wakes;
/// and the rules moving on (the turn, a unit that arrives or changes sides, the end of the mission). The
/// rest is bookkeeping that comes with an action (damage to the map, effects, what the aliens know).
///
/// The mission's script is decided once its frames are in (ScriptShowsSomething). Until 10.12.2026 every
/// frame of it stopped the orders, and most of them show nothing: Lost and Abandoned writes seven to nine
/// with every kill (the host's log of that evening, which counts the Lost left after each one). So every
/// kill of the host's stopped the client's orders until the host's shot had been shown, which fits what the
/// players said: when both fired at the same time, one shot waited for the other. Read from the code and the
/// host's log; the client's log of that evening was not seen.
function bool NeedsPlayersEyes(XComGameStateContext Context)
{
	local XComGameStateContext_TacticalGameRule Rule;

	if (XComGameStateContext_Ability(Context) != none)
	{
		return !IsOtherPlayersAction(Context);
	}
	if (XComGameStateContext_RevealAI(Context) != none)
	{
		return true;
	}
	if (XComGameStateContext_Kismet(Context) != none)
	{
		return false;
	}
	Rule = XComGameStateContext_TacticalGameRule(Context);
	if (Rule != none)
	{
		return !IsBookkeepingRule(Rule);
	}
	return false;
}

/// Both: a rule of the game that only keeps the books and shows nothing to wait for: cover claimed, an
/// action point used, what the aliens know, a corpse seen, visualizers brought in line.
static function bool IsBookkeepingRule(XComGameStateContext_TacticalGameRule Rule)
{
	switch (Rule.GameRuleType)
	{
	case eGameRule_ClaimCover:
	case eGameRule_UpdateAIPlayerData:
	case eGameRule_UpdateAIRemoveAlertTile:
	case eGameRule_MarkCorpseSeen:
	case eGameRule_UseActionPoint:
	case eGameRule_SyncTileLocationToCorpse:
	case eGameRule_ForceSyncVisualizers:
		return true;
	default:
		return false;
	}
}

/// Client (the replay manager): frames of the host's own soldiers were put in while the player gives
/// orders. The soldier under control may be done now (the host's soldier helped it, or hit it): then
/// the next one that can act is selected. False = none of this player's soldiers can act any more.
function bool OnFramesInOrderMode()
{
	local XComTacticalController TacticalController;
	local XComGameState_Unit UnitState;
	local int Current, Pick;

	TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	if (TacticalController == none)
	{
		return false;
	}
	Current = TacticalController.GetActiveUnitStateRef().ObjectID;
	UnitState = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(Current));
	if (OwnedUnitIDs.Find(Current) == INDEX_NONE || !IsOnXComSide(UnitState) || !`TACTICALRULES.UnitHasActionsAvailable(UnitState))
	{
		Pick = NextOwnedUnitWithActions(Current, 1, class'XComGameStateVisualizationMgr'.static.VisualizerBusy());
		if (Pick == 0)
		{
			return false;
		}
		SelectOwnedUnit(Pick);
		return true;
	}
	RefreshHudForOtherPlayer();
	return true;
}

// --- Phase 5, steps 2 and 3: the shared turn ------------------------------------------------------
//
// DESIGN.md, chapter 5: XCOM's turn is one turn for both players. It ends when no soldier can act any
// more (the game does that by itself: X2TacticalGameRuleset.TurnPhase_UnitActions), or when both
// players have pressed End Turn.
//
// The host's End Turn is the game's own. Its controller submits a "skip turn" rule (XGPlayer.EndTurn),
// which takes the actions of every XCOM soldier, the client's too, and the turn is over. The rules ask
// their observers before each action is done (XComCoop_TurnObserver), and there the session holds that
// rule back while the client's soldiers can still act and the client has not pressed END TURN
// (OnPreBuildContext): it is turned into a rule that builds nothing, and counts as the host's vote.
// The client's END TURN is a button of this mod's (XComCoop_UITacticalPanel; the game's own does
// nothing there, the client's rules run no turn) and comes as CMD_END_TURN. When both are done, the
// host's game ends the turn the usual way (EndSharedTurn). A player none of whose soldiers can act
// counts as done. The votes are for one turn of XCOM's (VoteTurn, the player's turn count).

/// Both, every frame in a mission (FrameTick).
function TacticalFrame(float DeltaTime)
{
	if (!IsActive() || !class'XComCoop_Util'.static.IsInTactical())
	{
		return;
	}
	if (bIsHost)
	{
		TickDropHold();
		SendWhatWaited();
		GuardHostSelection();
		FreeHostAbilityKeys();
		WatchMissedFilms();
		if (OrderQueue.Length > 0)
		{
			ProcessOrderQueue();
		}
		if (QuietPendingFrom > 0)
		{
			QuietShownOrders();
		}
		if (bHackChoiceWaiting)
		{
			ProcessHackChoice();
		}
	}
	TacticalTickTime += DeltaTime;
	if (TacticalTickTime < class'XComCoop_Config'.default.TacticalTickSeconds)
	{
		return;
	}
	TacticalTickTime = 0;
	if (bIsHost)
	{
		UpdateBorrowedUnits();
		UpdateLentUnits();
		ForwardMissionVoices();
		SharedTurnTick();
		WatchHostControls();
	}
	else
	{
		ClientTurnTick();
		EnsureTacticalKeys();
		PlayHostVoices();
	}
	EnsureTacticalPanel();
}

/// Host, every frame in a mission started together while the client is not in it: the story films that
/// play here meanwhile, to show in the client's game once it is (SendMissedFilms). On 06.12.2026 the
/// client's player missed the film between two parts of Lost and Abandoned (CIN_XP_RendezvousAssassin):
/// it played in the host's game right after the new map had loaded, while the client was on its way to
/// it, and what is in the history when the client loads a mission is not shown there. A mission's films
/// are shown by an action of the frame that starts them (X2Action_PlayNarrative, from the mission's script:
/// SeqAct_ActivateNarrative), which stays in the world while the film plays and a little after; a film
/// (a bink) holds the game still while it plays, so it is looked for every frame. Only the films, not
/// the voices.
function WatchMissedFilms()
{
	local X2Action_PlayNarrative NarrativeAction;
	local string Path;

	if (!bIsHost || !bTogetherMission || !class'XComCoop_Config'.default.bClientGetsMissedFilms || ClientPresent())
	{
		return;
	}
	foreach class'WorldInfo'.static.GetWorldInfo().DynamicActors(class'X2Action_PlayNarrative', NarrativeAction)
	{
		if (NarrativeAction.Moment == none || NarrativeAction.Moment.eType != eNarrMoment_Bink)
		{
			continue;
		}
		Path = PathName(NarrativeAction.Moment);
		if (MissedFilms.Find(Path) != INDEX_NONE)
		{
			continue;
		}
		MissedFilms.AddItem(Path);
		Say("Session: the film " $ Path $ " plays here while " $ OtherName() $ " is not in the mission; it gets it when it comes in");
	}
}

/// Host (HandleArrived, in a mission): the films the client missed on its way in (WatchMissedFilms).
function SendMissedFilms()
{
	local array<byte> Params;
	local int i;

	for (i = 0; i < MissedFilms.Length; i++)
	{
		Params.Length = 0;
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(MissedFilms[i], Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(true, Params);
		SendCommand(CMD_FILM, Params);
		Say("Session: sent " $ OtherName() $ " the film it missed on its way in: " $ MissedFilms[i]);
	}
	MissedFilms.Length = 0;
}

/// Host: is the other player in this mission right now (its game has loaded it and is connected)?
function bool ClientPresent()
{
	return bIsHost && SessionState == eCoopState_InCampaign && !bClientLoading && class'XComCoop_Util'.static.IsConnected();
}

/// Host: are the client's soldiers the client's to use right now? While it is in the mission; while
/// its game loads a mission started together for the first time (at most TogetherStartWaitSeconds);
/// and always with bTransferUnitsOnDisconnect off. Otherwise the host uses them (chapter 7: after a
/// lost connection the soldiers go to the other player).
function bool ClientUnitsReserved()
{
	if (!bIsHost || !bTacticalHosting || ClientUnitIDs.Length == 0 || bMissionEnded)
	{
		return false;
	}
	return ClientPresent() || !class'XComCoop_Config'.default.bTransferUnitsOnDisconnect || WaitingForClientArrival();
}

/// Host: a mission started together is under way, and the client's game has not loaded it yet. Its
/// soldiers wait for it and the turn does not end without it, for at most TogetherStartWaitSeconds
/// from when the mission got under way; after that the host plays on as if the client had left.
function bool WaitingForClientArrival()
{
	local float Waited;

	if (!bIsHost || !bTacticalHosting || !bTogetherMission || bClientArrivedInMission || bMissionEnded)
	{
		return false;
	}
	// Now() starts again on every map; the mission is one map.
	Waited = class'XComCoop_Util'.static.Now() - MissionStartedAt;
	return Waited >= 0 && Waited < class'XComCoop_Config'.default.TogetherStartWaitSeconds;
}

/// Host: does the client have a say in when the turn ends right now? In the mission, or on its way
/// into a mission started together.
function bool ClientHoldsTurn()
{
	return ClientPresent() || WaitingForClientArrival();
}

/// Host: is it XCOM's turn, in the phase where soldiers act? Gives XCOM's player and its turn count.
function bool HostXComActing(out int PlayerID, out int TurnCount)
{
	local X2TacticalGameRuleset Rules;
	local XComGameState_Player PlayerState;

	Rules = `TACTICALRULES;
	if (Rules == none || !Rules.IsInState('TurnPhase_UnitActions'))
	{
		return false;
	}
	PlayerState = XComGameState_Player(`XCOMHISTORY.GetGameStateForObjectID(Rules.GetCachedUnitActionPlayerRef().ObjectID));
	if (PlayerState == none || PlayerState.TeamFlag != eTeam_XCom)
	{
		return false;
	}
	PlayerID = PlayerState.ObjectID;
	TurnCount = PlayerState.PlayerTurnCount;
	return true;
}

/// Host: how many soldiers of each player's can still act, as the rules see it (UnitHasActionsAvailable,
/// what the game ends the turn by). Anything XCOM controls that is not the client's is the host's.
function UnitsThatCanAct(int PlayerID, out int HostCan, out int ClientCan)
{
	local X2TacticalGameRuleset Rules;
	local XComGameState_Unit UnitState;

	HostCan = 0;
	ClientCan = 0;
	Rules = `TACTICALRULES;
	if (Rules == none)
	{
		return;
	}
	foreach `XCOMHISTORY.IterateByClassType(class'XComGameState_Unit', UnitState)
	{
		if (UnitState.ControllingPlayer.ObjectID != PlayerID || UnitState.bRemovedFromPlay || !Rules.UnitHasActionsAvailable(UnitState))
		{
			continue;
		}
		if (ClientUnitIDs.Find(UnitState.ObjectID) != INDEX_NONE)
		{
			ClientCan++;
		}
		else
		{
			HostCan++;
		}
	}
}

function ClearTurnVotes()
{
	bHostEndTurnVote = false;
	bClientEndTurnVote = false;
	VoteTurn = 0;
}

// --- Phase 5: a player's own action beside the other player's -------------------------------------
//
// The game shows what happens one thing after another: what a new action shows is put after everything
// that is being shown already (XComGameStateContext.MergeIntoVisualizationTree), except a player's
// moves, which the game marks to start at once beside whatever plays (bVisualizationOrderIndependent,
// XComTacticalController.GameStateMoveUnit: "performed simultaneously with other moves or actions").
// With two players that meant waiting: on 06.12.2026 the host's player said that when both fired at the
// same time, its own shot only played when the other player's was over, and it stood idle meanwhile.
//
// So a player's own ability gets the game's mark too when everything being shown is what the other
// player ordered and has nothing to do with the units of the new one: its soldier, its target and the
// others it reaches. Then the two play side by side, in the host's game and, with the same frames, in
// the client's. In every other case the game's order stands: the enemy's turn, a reaction, a film, the
// same player's actions one after another, two actions on the same unit.
//
// Seen with two players the same evening: some shots side by side ("is shown beside" in the log), and the
// host's player still felt its shots wait for the client's. Until then everything was counted that the world
// held of the visualization (all X2Action actors), also the tree's own markers and the game's small
// actions that show nothing in the way: the HUD and the fog brought up to date, a word over a soldier
// without a look at it, and the voice lines of the mission's script, of which Lost and Abandoned says many
// (a line holds its frame for as long as it is said: X2Action_PlayNarrative.WaitForCompletion). Each of them
// was "something not ordered by a player", and the shot waited. Now only the game's own tree of what is
// being shown counts (XComGameStateVisualizationMgr.VisualizationTree), without those small actions
// (ShowsNothingInTheWay); when nothing else plays, the shot starts at once. That those were the ones that
// held the shots up is read from the code, not seen; the log says what a shot waits for ("waits: ...").
//
// The host's log of 10.12.2026 (Lost and Abandoned, about 25 turns with the client in it) has no "waits"
// and no "shown beside" at all, and the players said the shots still waited for each other. Read from the
// code: only what was already in the tree was looked at. A frame that is in the history but not yet put in
// for showing was not, and when the two players fire at nearly the same time, the first shot is just such
// a frame. The game puts new frames in on the visualization manager's own tick, and takes none while a
// move or a shot of the host's is worked out in another thread (CanEvaluateNewGameStates); an order of the
// client's that came meanwhile waits for that (DoOrder: 'HostBusy') and goes in right after, before the
// host's shot is in the tree. With the tree empty the rule stopped without a word, and the two frames were
// put in one after the other. Now those frames count too, by what they are.

/// Host (OnPreBuildContext: the rules are about to do an action): see above.
function ShowSideBySide(XComGameStateContext Context)
{
	local XComGameStateContext_Ability Ability;
	local XComGameState_Unit Source;
	local X2AbilityTemplate Template;
	local X2AbilityTrigger Trigger;
	local XComGameStateVisualizationMgr VisMgr;
	local XComGameStateHistory History;
	local XComGameState Frame;
	local X2Action Action;
	local XComGameStateContext ShownContext;
	local array<XComGameStateContext> Checked;
	local array<X2Action> Nodes;
	local array<int> Units;
	local int Owner, i, n, Others, Small, ShownTo, Newest;
	local bool bPlayerInput;
	local string Why;

	if (!bIsHost || !bTacticalHosting || bMissionEnded || !class'XComCoop_Config'.default.bPlayersActSideBySide || !ClientPresent())
	{
		return;
	}
	Ability = XComGameStateContext_Ability(Context);
	VisMgr = `XCOMVISUALIZATIONMGR;
	History = `XCOMHISTORY;
	if (Ability == none || Ability.bVisualizationOrderIndependent || VisMgr == none)
	{
		return;
	}
	// The last frame put in for showing, and the newest in the history.
	ShownTo = VisMgr.GetCurrenHistoryFrame();
	Newest = History.GetCurrentHistoryIndex();
	if (!class'XComGameStateVisualizationMgr'.static.VisualizerBusy() && VisMgr.VisualizationTree == none && ShownTo >= Newest)
	{
		// Nothing is being shown and no frame waits to be: the game shows it at once anyway.
		return;
	}
	// An ability its player chose, not one that answers something (overwatch, return fire).
	Template = class'X2AbilityTemplateManager'.static.GetAbilityTemplateManager().FindAbilityTemplate(Ability.InputContext.AbilityTemplateName);
	if (Template == none)
	{
		return;
	}
	foreach Template.AbilityTriggers(Trigger)
	{
		bPlayerInput = bPlayerInput || X2AbilityTrigger_PlayerInput(Trigger) != none;
	}
	Source = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(Ability.InputContext.SourceObject.ObjectID));
	if (!bPlayerInput || Source == none || Source.GetTeam() != eTeam_XCom)
	{
		return;
	}
	Owner = ClientUnitIDs.Find(Source.ObjectID) != INDEX_NONE ? 2 : 1;
	AbilityUnits(Ability, Units);

	// The game's own tree of what is being shown and what waits to be.
	if (VisMgr.VisualizationTree != none)
	{
		VisMgr.GetNodesOfType(VisMgr.VisualizationTree, class'X2Action', Nodes);
	}
	for (n = 0; n < Nodes.Length; n++)
	{
		Action = Nodes[n];
		if (Action == none || Action.bCompleted || Action.StateChangeContext == none)
		{
			continue;
		}
		if (ShowsNothingInTheWay(Action))
		{
			Small++;
			continue;
		}
		ShownContext = Action.StateChangeContext;
		if (Checked.Find(ShownContext) != INDEX_NONE)
		{
			continue;
		}
		Checked.AddItem(ShownContext);
		Why = WhyNotBeside(ShownContext, Owner, Units);
		if (Why != "")
		{
			`log("Session: " $ Ability.InputContext.AbilityTemplateName $ " by soldier " $ Source.ObjectID $ " waits for what is being shown: "
				$ Why $ " (" $ DescribeShown(ShownContext, Action) $ ")",, 'XComCoop');
			return;
		}
		Others++;
	}
	// The frames in the history that are not in the tree yet. They go in before this one, and would be
	// shown before it.
	for (i = ShownTo + 1; i <= Newest; i++)
	{
		Frame = History.GetGameStateFromHistory(i, eReturnType_Reference);
		ShownContext = none;
		if (Frame != none)
		{
			ShownContext = Frame.GetContext();
		}
		if (ShownContext == none || Checked.Find(ShownContext) != INDEX_NONE)
		{
			continue;
		}
		Checked.AddItem(ShownContext);
		if (FrameShowsNothing(ShownContext))
		{
			Small++;
			continue;
		}
		Why = WhyNotBeside(ShownContext, Owner, Units);
		if (Why != "")
		{
			`log("Session: " $ Ability.InputContext.AbilityTemplateName $ " by soldier " $ Source.ObjectID $ " waits for frame " $ i
				$ ", not shown yet: " $ Why $ " (" $ DescribeContext(ShownContext) $ ")",, 'XComCoop');
			return;
		}
		Others++;
	}
	if (Others == 0 && Small == 0)
	{
		// Nothing of a frame plays: the game shows it at once anyway.
		return;
	}
	Ability.SetVisualizationOrderIndependent(true);
	`log("Session: " $ Ability.InputContext.AbilityTemplateName $ " by soldier " $ Source.ObjectID $ " is shown beside " $ Others
		$ " of " $ (Owner == 1 ? OtherName() $ "'s" : "the host's") $ " actions that are playing or about to (and " $ Small
		$ " small ones: markers, the HUD, voice lines, the mission script's bookkeeping); " $ (Newest - ShownTo)
		$ " frames were not shown yet",, 'XComCoop');
}

/// Host (ShowSideBySide): why an action of the player Owner, touching Units, cannot be shown beside what
/// this context shows; "" when it can. It must be the other player's order, and touch none of those units.
function string WhyNotBeside(XComGameStateContext ShownContext, int Owner, array<int> Units)
{
	local array<int> ShownUnits;
	local int i, By;

	By = OrderedBy(ShownContext);
	if (By != 3 - Owner)
	{
		return By == Owner ? "the same player's action" : "not ordered by a player";
	}
	AbilityUnits(XComGameStateContext_Ability(ShownContext), ShownUnits);
	for (i = 0; i < ShownUnits.Length; i++)
	{
		if (Units.Find(ShownUnits[i]) != INDEX_NONE)
		{
			return "unit " $ ShownUnits[i] $ " is in both";
		}
	}
	return "";
}

/// Host (ShowSideBySide): a frame that is not in the tree yet and will show nothing in the way of an action
/// beside it. The mission's script: most of its frames are bookkeeping that shows nothing at all (a unit
/// killed, a counter counted, a line written; Lost and Abandoned writes seven to nine of them with every kill,
/// the host's log of 10.12.2026), and what it shows is known only once it is put in. A frame of it that
/// does show a film or move the camera then plays beside this action; rare in XCOM's turn, and only a matter
/// of the picture. The rules' small bookkeeping (IsBookkeepingRule). A change of the game's with no
/// visualization of its own.
static function bool FrameShowsNothing(XComGameStateContext Context)
{
	local XComGameStateContext_TacticalGameRule Rule;
	local XComGameStateContext_ChangeContainer Change;

	if (XComGameStateContext_Kismet(Context) != none)
	{
		return true;
	}
	Rule = XComGameStateContext_TacticalGameRule(Context);
	if (Rule != none)
	{
		return IsBookkeepingRule(Rule);
	}
	Change = XComGameStateContext_ChangeContainer(Context);
	if (Change != none)
	{
		return Change.BuildVisualizationFn == none && Change.PreBuildVisualizationFn.Length == 0
			&& Change.PostBuildVisualizationFn.Length == 0;
	}
	return false;
}

/// Host (ShowSideBySide): an action in the tree that holds nothing up for an action beside it: the tree's
/// own markers, the HUD and the fog of war brought up to date, a word over a soldier that does not move the
/// camera, and a voice line (not a film, and not the one that ends a mission).
static function bool ShowsNothingInTheWay(X2Action Action)
{
	local X2Action_PlaySoundAndFlyOver FlyOver;
	local X2Action_PlayNarrative Narrative;

	if (X2Action_MarkerNamed(Action) != none || X2Action_MarkerTreeInsertBegin(Action) != none || X2Action_MarkerTreeInsertEnd(Action) != none
		|| X2Action_MarkerInterruptBegin(Action) != none || X2Action_MarkerInterruptEnd(Action) != none
		|| X2Action_UpdateUI(Action) != none || X2Action_UpdateFOW(Action) != none)
	{
		return true;
	}
	FlyOver = X2Action_PlaySoundAndFlyOver(Action);
	if (FlyOver != none)
	{
		// X2Action_PlaySoundAndFlyOver looks at the soldier only with LookAtDuration, and not once its player
		// has moved on (bNewUnitSelected).
		return FlyOver.LookAtDuration <= 0 || FlyOver.bNewUnitSelected;
	}
	Narrative = X2Action_PlayNarrative(Action);
	if (Narrative != none)
	{
		return IsPlainVoice(Narrative.Moment) && !Narrative.bEndOfMissionNarrative;
	}
	return false;
}

/// Both, for the log: what is being shown, in short.
static function string DescribeShown(XComGameStateContext Context, X2Action Action)
{
	return DescribeContext(Context) $ ", " $ Action.Class.Name;
}

/// Both, for the log: a frame of the history, in short. For the mission's script, the operation of it
/// (the game's own summary names it).
static function string DescribeContext(XComGameStateContext Context)
{
	local XComGameStateContext_Ability Ability;
	local string Text;

	Ability = XComGameStateContext_Ability(Context);
	Text = string(Context.Class.Name);
	if (Ability != none)
	{
		Text $= " " $ Ability.InputContext.AbilityTemplateName $ " by unit " $ Ability.InputContext.SourceObject.ObjectID;
	}
	else if (XComGameStateContext_Kismet(Context) != none || XComGameStateContext_TacticalGameRule(Context) != none)
	{
		Text $= " (" $ Context.SummaryString() $ ")";
	}
	if (Context.AssociatedState != none)
	{
		Text $= ", index " $ Context.AssociatedState.HistoryIndex;
	}
	return Text;
}

/// Host: the units an ability has to do with: its soldier, its target and the others it reaches.
static function AbilityUnits(XComGameStateContext_Ability Ability, out array<int> Units)
{
	local int i;

	Units.Length = 0;
	if (Ability == none)
	{
		return;
	}
	Units.AddItem(Ability.InputContext.SourceObject.ObjectID);
	if (Ability.InputContext.PrimaryTarget.ObjectID > 0)
	{
		Units.AddItem(Ability.InputContext.PrimaryTarget.ObjectID);
	}
	for (i = 0; i < Ability.InputContext.MultiTargets.Length; i++)
	{
		Units.AddItem(Ability.InputContext.MultiTargets[i].ObjectID);
	}
}

/// Host: which player ordered what this frame of the history shows? 1 = the host's, 2 = the client's,
/// 0 = neither: the enemy, the mission, a reaction (overwatch), or what a soldier does because of
/// those. A frame in a chain of events counts as its first frame does.
function int OrderedBy(XComGameStateContext Context)
{
	local XComGameStateContext_Ability Ability, FirstAbility;
	local XComGameState_Unit Source;
	local XComGameState First;
	local X2ReactionFireSequencer Sequencer;
	local int Owner;

	Ability = XComGameStateContext_Ability(Context);
	if (Ability == none)
	{
		return 0;
	}
	Source = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(Ability.InputContext.SourceObject.ObjectID));
	if (Source == none || Source.GetTeam() != eTeam_XCom)
	{
		return 0;
	}
	Sequencer = class'XComTacticalGRI'.static.GetReactionFireSequencer();
	if (Sequencer != none && Sequencer.IsReactionFire(Ability))
	{
		return 0;
	}
	Owner = ClientUnitIDs.Find(Source.ObjectID) != INDEX_NONE ? 2 : 1;
	First = Context.GetFirstStateInEventChain();
	if (First != none && First.GetContext() != Context)
	{
		FirstAbility = XComGameStateContext_Ability(First.GetContext());
		if (FirstAbility == none)
		{
			return 0;
		}
		Source = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(FirstAbility.InputContext.SourceObject.ObjectID));
		if (Source == none || Source.GetTeam() != eTeam_XCom || (ClientUnitIDs.Find(Source.ObjectID) != INDEX_NONE ? 2 : 1) != Owner)
		{
			return 0;
		}
	}
	return Owner;
}

/// Host (XComCoop_TurnObserver: the rules are about to do an action). The host's own End Turn in a
/// shared mission only ends the turn when the other player is done too; until then it is held back
/// and remembered. Everything else passes untouched.
function OnPreBuildContext(XComGameStateContext Context)
{
	local XComGameStateContext_TacticalGameRule Rule;
	local int PlayerID, TurnCount, HostCan, ClientCan;

	// A player's own action beside the other player's (see ShowSideBySide).
	ShowSideBySide(Context);
	Rule = XComGameStateContext_TacticalGameRule(Context);
	if (Rule == none || Rule.GameRuleType != eGameRule_SkipTurn || bEndingTurnNow || Rule.bNetworkAdded)
	{
		return;
	}
	if (!bIsHost || !class'XComCoop_Config'.default.bSharedEndTurn || !ClientUnitsReserved())
	{
		return;
	}
	// Only XCOM's own turn; the aliens' turns are skipped the same way when their time is up.
	if (!HostXComActing(PlayerID, TurnCount) || Rule.PlayerRef.ObjectID != PlayerID)
	{
		return;
	}
	if (TurnCount != VoteTurn)
	{
		ClearTurnVotes();
		VoteTurn = TurnCount;
	}
	UnitsThatCanAct(PlayerID, HostCan, ClientCan);
	if (bClientEndTurnVote || ClientCan == 0 || !ClientHoldsTurn())
	{
		Say("Session: End Turn in turn " $ TurnCount $ ": " $ (bClientEndTurnVote ? OtherName() $ " is ready too"
			: (ClientCan == 0 ? OtherName() $ "'s soldiers are done" : OtherName() $ " is not in the mission")) $ "; the turn ends");
		return;
	}
	// Held: this kind of rule builds no game state (XComGameStateContext_TacticalGameRule.ContextBuildGameState),
	// so nothing is added to the history and the turn goes on.
	Rule.GameRuleType = eGameRule_ClaimCover;
	if (!bHostEndTurnVote)
	{
		bHostEndTurnVote = true;
		Say("Session: End Turn in turn " $ TurnCount $ " is held: " $ ClientCan $ " of " $ OtherName() $ "'s soldiers can still act"
			$ (ClientPresent() ? "" : " (its game is still loading the mission)"));
		ShowBanner(strTurnTitle, Repl(ClientPresent() ? strTurnHeld : strTurnHeldLoading, "%PLAYER", OtherName()), eUIState_Normal);
		SendTurnState();
	}
}

/// Host, a few times a second in a mission: the votes belong to one turn, and the turn ends when both
/// players are done although some soldier could still act (otherwise the game ends it by itself).
function SharedTurnTick()
{
	local int PlayerID, TurnCount, HostCan, ClientCan;
	local bool bHostReady, bClientReady;

	if (!bTacticalHosting || bMissionEnded || ClientUnitIDs.Length == 0)
	{
		return;
	}
	if (!HostXComActing(PlayerID, TurnCount))
	{
		if (bHostEndTurnVote || bClientEndTurnVote)
		{
			ClearTurnVotes();
			SendTurnState();
		}
		return;
	}
	if (TurnCount != VoteTurn)
	{
		ClearTurnVotes();
		VoteTurn = TurnCount;
		SendTurnState();
		LogXComTurnStart(PlayerID, TurnCount);
	}
	if (!bHostEndTurnVote && !bClientEndTurnVote)
	{
		return;
	}
	UnitsThatCanAct(PlayerID, HostCan, ClientCan);
	if (HostCan == 0 && ClientCan == 0)
	{
		// Nobody can act: the game ends the turn by itself.
		return;
	}
	bHostReady = bHostEndTurnVote || HostCan == 0;
	// A client that is gone does not hold the turn (its soldiers are the host's then); one whose game
	// is loading a mission started together does, for a while (WaitingForClientArrival).
	bClientReady = bClientEndTurnVote || ClientCan == 0 || !ClientHoldsTurn();
	if (bHostReady && bClientReady)
	{
		EndSharedTurn();
	}
}

/// Host (SharedTurnTick, once per turn of XCOM's): each player's soldiers as the turn begins, and why one
/// cannot act (under the enemy's mind control, panicked, down, no actions), for the log. Added after a
/// tester's turn seemed to be skipped while one of their soldiers was under mind control (06.12.2026).
function LogXComTurnStart(int PlayerID, int TurnCount)
{
	local X2TacticalGameRuleset Rules;
	local XComGameState_Unit UnitState;
	local string HostList, ClientList, UnitWhy;
	local bool bClients;

	Rules = `TACTICALRULES;
	if (Rules == none)
	{
		return;
	}
	foreach `XCOMHISTORY.IterateByClassType(class'XComGameState_Unit', UnitState)
	{
		bClients = ClientUnitIDs.Find(UnitState.ObjectID) != INDEX_NONE;
		if (UnitState.bRemovedFromPlay || UnitState.GetMyTemplate() == none || UnitState.GetMyTemplate().bIsCosmetic
			|| (!bClients && UnitState.ControllingPlayer.ObjectID != PlayerID
				&& !(UnitState.IsMindControlled() && UnitState.GetPreviousTeam() == eTeam_XCom)))
		{
			continue;
		}
		if (Rules.UnitHasActionsAvailable(UnitState))
		{
			UnitWhy = "can act";
		}
		else if (!IsOnXComSide(UnitState))
		{
			UnitWhy = UnitState.IsAlive() ? "under the enemy's control" : "dead";
		}
		else if (UnitState.bPanicked || UnitState.IsPanicked())
		{
			UnitWhy = "panicked";
		}
		else if (UnitState.IsIncapacitated())
		{
			UnitWhy = "down";
		}
		else
		{
			UnitWhy = "no actions";
		}
		if (bClients)
		{
			ClientList $= (ClientList != "" ? ", " : "") $ UnitState.GetName(eNameType_Full) $ " (" $ UnitWhy $ ")";
		}
		else
		{
			HostList $= (HostList != "" ? ", " : "") $ UnitState.GetName(eNameType_Full) $ " (" $ UnitWhy $ ")";
		}
	}
	`log("Session: XCOM's turn " $ TurnCount $ " begins. Ours: " $ HostList $ ". " $ OtherName() $ "'s: " $ ClientList,, 'XComCoop');
}

/// Host: both players are done. Ends XCOM's turn the way the game's own End Turn does, once the rules
/// can take it and everything so far has been shown; tried again on the next tick otherwise.
function EndSharedTurn()
{
	local X2TacticalGameRuleset Rules;
	local XComTacticalController TacticalController;

	Rules = `TACTICALRULES;
	TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	if (Rules == none || TacticalController == none || OrderQueue.Length > 0 || Rules.BuildingLatentGameState
		|| !Rules.AddNewStatesAllowed() || Rules.WaitingForVisualizer())
	{
		return;
	}
	Say("Session: both players are done with turn " $ VoteTurn $ " (End Turn here " $ bHostEndTurnVote $ ", " $ OtherName() $ " " $ bClientEndTurnVote
		$ "); ending XCOM's turn");
	bEndingTurnNow = true;
	// Not as player input: that asks first when a connection is open (XComTacticalController.PerformEndTurn).
	TacticalController.PerformEndTurn(ePlayerEndTurnType_AI);
	bEndingTurnNow = false;
	bHostEndTurnVote = false;
	bClientEndTurnVote = false;
	SendTurnState();
}

/// Host: the client pressed END TURN.
function HandleEndTurnVote(array<byte> RawParams)
{
	local int Turn, PlayerID, TurnCount;

	if (!bIsHost || RawParams.Length == 0)
	{
		return;
	}
	Turn = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	if (!bTacticalHosting || !HostXComActing(PlayerID, TurnCount) || Turn != TurnCount)
	{
		Say("Session: " $ OtherName() $ " pressed END TURN for turn " $ Turn $ ", which is not XCOM's turn here now; ignored");
		SendTurnState();
		return;
	}
	if (TurnCount != VoteTurn)
	{
		ClearTurnVotes();
		VoteTurn = TurnCount;
	}
	if (!bClientEndTurnVote)
	{
		bClientEndTurnVote = true;
		Say("Session: " $ OtherName() $ " is ready to end turn " $ Turn);
		if (!bHostEndTurnVote)
		{
			ShowBanner(strTurnTitle, Repl(strTurnOtherReady, "%PLAYER", OtherName()), eUIState_Normal);
		}
	}
	SendTurnState();
	SharedTurnTick();
}

/// Host: tells the client who has pressed End Turn this turn, for its panel.
function SendTurnState()
{
	local array<byte> Params;

	if (!bIsHost || !bTacticalHosting || !ClientPresent())
	{
		return;
	}
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(VoteTurn, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(bHostEndTurnVote, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(bClientEndTurnVote, Params);
	SendCommand(CMD_TURN_STATE, Params);
}

/// Client: who has pressed End Turn this turn, as the host has it.
function HandleTurnState(array<byte> RawParams)
{
	local bool bHostWasReady;

	if (bIsHost || RawParams.Length == 0)
	{
		return;
	}
	bHostWasReady = bHostEndTurnVote;
	VoteTurn = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	bHostEndTurnVote = RawParams.Length > 0 && class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	bClientEndTurnVote = RawParams.Length > 0 && class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	if (bHostEndTurnVote && !bHostWasReady && !bClientEndTurnVote)
	{
		Say("Session: " $ OtherName() $ " is ready to end turn " $ VoteTurn);
		ShowBanner(strTurnTitle, Repl(strTurnOtherReady, "%PLAYER", OtherName()), eUIState_Normal);
	}
	NotifyChanged();
}

/// Client, a few times a second while watching: votes from a turn that is over are forgotten.
function ClientTurnTick()
{
	if (!bWatchingTactical || (!bHostEndTurnVote && !bClientEndTurnVote))
	{
		return;
	}
	if (!IsXComTurn() || TurnScanCount != VoteTurn)
	{
		bHostEndTurnVote = false;
		bClientEndTurnVote = false;
	}
}

/// Client (the panel's END TURN, console: CoopEndTurn): this player is done for this turn. The host's
/// game ends the turn when the host's player is done too. Orders can still be given until then.
/// Host (console only): the game's own End Turn.
function RequestEndTurn()
{
	local XComTacticalController TacticalController;
	local array<byte> Params;

	if (bIsHost)
	{
		TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
		if (TacticalController != none && class'XComCoop_Util'.static.IsInTactical())
		{
			TacticalController.PerformEndTurn(ePlayerEndTurnType_PlayerInput);
		}
		return;
	}
	if (!bWatchingTactical || OwnedUnitIDs.Length == 0 || bMissionOverHeard || !class'XComCoop_Util'.static.IsConnected() || !IsXComTurn())
	{
		Say("Session: END TURN is for your side's turn in a mission where you have soldiers");
		ShowBanner(strTurnTitle, strTurnNotNow, eUIState_Warning);
		return;
	}
	if (bClientEndTurnVote && VoteTurn == TurnScanCount)
	{
		return;
	}
	if (VoteTurn != TurnScanCount)
	{
		bHostEndTurnVote = false;
	}
	bClientEndTurnVote = true;
	VoteTurn = TurnScanCount;
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(VoteTurn, Params);
	SendCommand(CMD_END_TURN, Params);
	Say("Session: END TURN pressed for turn " $ VoteTurn $ "; " $ OtherName() $ "'s game ends the turn when both are done");
	if (!bHostEndTurnVote)
	{
		// Without the panel this is where the player sees that the key was taken.
		ShowBanner(strTurnTitle, Repl(strTurnHeld, "%PLAYER", OtherName()), eUIState_Normal);
	}
	NotifyChanged();
}

/// Host (console: CoopForceEndTurn): ends XCOM's turn without waiting for the other player, for when
/// that player is away from the keyboard. Counts as both having pressed End Turn; the turn ends on the
/// next tick, once everything so far has been shown (SharedTurnTick).
function ForceEndTurn()
{
	local int PlayerID, TurnCount;

	if (!bIsHost || !bTacticalHosting || !HostXComActing(PlayerID, TurnCount))
	{
		Say("Session: CoopForceEndTurn is for the host, on XCOM's turn in a shared mission");
		return;
	}
	Say("Session: forcing the end of turn " $ TurnCount);
	VoteTurn = TurnCount;
	bHostEndTurnVote = true;
	bClientEndTurnVote = true;
	SendTurnState();
	SharedTurnTick();
}

/// Host, every frame in a mission: the host's own game lets its player use every XCOM soldier, and
/// selects the next one that can act by itself (XGPlayer.OnUnitActionPhase_ActionsAvailable,
/// XComTacticalController.OnVisualizationIdle, Tab, a click). A soldier of the client's that got
/// selected is swapped for the next of the host's own that can act, or for none: no soldier under
/// control, as while the other side plays. The same once the host has pressed End Turn and waits.
/// Script cannot stop the selection itself, so the wrong soldier is selected for a frame at most.
function GuardHostSelection()
{
	local XComTacticalController TacticalController;
	local XComGameState_Unit UnitState;
	local int ActiveID, Pick;
	local bool bClientsUnit;

	if (!bTacticalHosting || ClientUnitIDs.Length == 0 || bMissionEnded || !class'XComCoop_Config'.default.bHostKeepsOffClientSoldiers)
	{
		return;
	}
	TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	if (TacticalController == none)
	{
		return;
	}
	ActiveID = TacticalController.GetActiveUnitStateRef().ObjectID;
	if (ActiveID == 0)
	{
		return;
	}
	bClientsUnit = ClientUnitIDs.Find(ActiveID) != INDEX_NONE;
	if ((!bClientsUnit && !bHostEndTurnVote) || !ClientUnitsReserved())
	{
		return;
	}
	if (!bHostEndTurnVote)
	{
		Pick = NextHostUnitWithActions(ActiveID);
		UnitState = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(Pick));
		if (Pick != 0 && UnitState != none && TacticalController.Visualizer_SelectUnit(UnitState))
		{
			`log("Session: soldier " $ ActiveID $ " is " $ OtherName() $ "'s; selected our own " $ UnitState.GetName(eNameType_Full) $ " (" $ Pick $ ") instead",, 'XComCoop');
			return;
		}
	}
	TacticalController.Visualizer_ReleaseControl();
	`log("Session: no soldier under control here (" $ (bHostEndTurnVote ? "End Turn pressed, waiting for " $ OtherName()
		: "soldier " $ ActiveID $ " is " $ OtherName() $ "'s, and none of our own can act") $ ")",, 'XComCoop');
}

/// Host: the next soldier of the host's own that can act, after AfterID in the game's own order
/// (XGPlayer.GetUnits, as XComTacticalController.Visualizer_CycleToNextAvailableUnit), or 0.
function int NextHostUnitWithActions(int AfterID)
{
	local X2TacticalGameRuleset Rules;
	local XGPlayer PlayerVisualizer;
	local array<XComGameState_Unit> Units;
	local int PlayerID, TurnCount, Start, i, Index;

	Rules = `TACTICALRULES;
	if (Rules == none || !HostXComActing(PlayerID, TurnCount))
	{
		return 0;
	}
	PlayerVisualizer = XGPlayer(`XCOMHISTORY.GetVisualizer(PlayerID));
	if (PlayerVisualizer == none)
	{
		return 0;
	}
	PlayerVisualizer.GetUnits(Units, , true);
	for (i = 0; i < Units.Length; i++)
	{
		if (Units[i].ObjectID == AfterID)
		{
			Start = i + 1;
			break;
		}
	}
	for (i = 0; i < Units.Length; i++)
	{
		Index = (Start + i) % Units.Length;
		if (ClientUnitIDs.Find(Units[Index].ObjectID) == INDEX_NONE && !Units[Index].bRemovedFromPlay && Rules.UnitHasActionsAvailable(Units[Index]))
		{
			return Units[Index].ObjectID;
		}
	}
	return 0;
}

// --- Phase 5: the co-op panel in a mission ----------------------------------------------------------

/// Both, a few times a second in a mission: the panel on the tactical HUD, once the HUD is up. It is
/// looked up by name each time; the session keeps no reference to it (CLAUDE.md).
function EnsureTacticalPanel()
{
	local XComPresentationLayer TacticalPres;
	local UITacticalHUD HUD;
	local XComCoop_UITacticalPanel Panel;

	TacticalPres = XComPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (TacticalPres == none)
	{
		return;
	}
	HUD = TacticalPres.GetTacticalHUD();
	if (HUD == none || !HUD.bIsInited || HUD.GetChildByName(class'XComCoop_UITacticalPanel'.const.PANEL_NAME, false) != none)
	{
		return;
	}
	if (!class'XComCoop_Config'.default.bTacticalPanel)
	{
		// No box on the screen (05.12.2026): the client changes soldier and ends its turn with the game's
		// own keys (OnTacticalHudInput), and what the panel said about the turn comes as banners.
		return;
	}
	if (bIsHost ? !bTacticalHosting : !bWatchingTactical)
	{
		return;
	}
	Panel = HUD.Spawn(class'XComCoop_UITacticalPanel', HUD);
	Panel.InitTacticalPanel();
	`log("Session: the co-op panel is on the tactical HUD",, 'XComCoop');
}

/// Both (XComCoop_UITacticalPanel, on its own timer): what the panel shows. False = nothing.
/// Status: the line at the top, as HTML. SoldierIDs: one button each (the client's own soldiers).
/// ActiveID: the soldier under control here. EndTurnState: 0 = no button, 1 = END TURN, 2 = pressed.
function bool TacticalPanelInfo(out string Status, out array<int> SoldierIDs, out int ActiveID, out int EndTurnState)
{
	local XComTacticalController TacticalController;
	local XComCoop_WatchReplayMgr ReplayMgr;
	local XComGameState_Unit UnitState;
	local string Line;
	local int i;

	Status = "";
	SoldierIDs.Length = 0;
	ActiveID = 0;
	EndTurnState = 0;
	if (!IsActive() || !class'XComCoop_Util'.static.IsInTactical())
	{
		return false;
	}
	if (bIsHost)
	{
		if (!bTacticalHosting || ClientUnitIDs.Length == 0 || bMissionEnded)
		{
			return false;
		}
		if (ClientPresent())
		{
			Status = Repl(Repl(strPanelTheirSoldiers, "%PLAYER", OtherName()), "%NAMES", ShortUnitNames(ClientUnitIDs));
			if (bHostEndTurnVote)
			{
				Status $= "<br>" $ class'UIUtilities_Text'.static.GetColoredText(Repl(strPanelYouReady, "%PLAYER", OtherName()), eUIState_Warning);
			}
			else if (bClientEndTurnVote)
			{
				Status $= "<br>" $ class'UIUtilities_Text'.static.GetColoredText(Repl(strPanelOtherReady, "%PLAYER", OtherName()), eUIState_Good);
			}
		}
		else if (ClientUnitsReserved())
		{
			Status = class'UIUtilities_Text'.static.GetColoredText(
				Repl(Repl(strPanelWaitingArrival, "%PLAYER", OtherName()), "%NAMES", ShortUnitNames(ClientUnitIDs)), eUIState_Warning);
			if (bHostEndTurnVote)
			{
				Status $= "<br>" $ class'UIUtilities_Text'.static.GetColoredText(Repl(strPanelYouReady, "%PLAYER", OtherName()), eUIState_Warning);
			}
		}
		else
		{
			Status = class'UIUtilities_Text'.static.GetColoredText(Repl(strPanelOtherGone, "%PLAYER", OtherName()), eUIState_Warning);
		}
		return true;
	}

	if (!bWatchingTactical)
	{
		return false;
	}
	if (OwnedUnitIDs.Length == 0)
	{
		Status = Repl(strPanelWatching, "%PLAYER", OtherName());
		return true;
	}
	for (i = 0; i < OwnedUnitIDs.Length; i++)
	{
		UnitState = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(OwnedUnitIDs[i]));
		if (UnitState != none && UnitState.IsAlive() && !UnitState.bRemovedFromPlay)
		{
			SoldierIDs.AddItem(OwnedUnitIDs[i]);
		}
	}
	TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	ReplayMgr = GetWatchReplayMgr();
	if (bMissionOverHeard)
	{
		Line = Repl(strPanelMissionOver, "%PLAYER", OtherName());
	}
	else if (!IsXComTurn())
	{
		Line = strPanelEnemyTurn;
	}
	else
	{
		EndTurnState = (bClientEndTurnVote && VoteTurn == TurnScanCount) ? 2 : 1;
		if (ReplayMgr != none && ReplayMgr.IsCommanding())
		{
			Line = class'UIUtilities_Text'.static.GetColoredText(strPanelYourOrders, eUIState_Good);
			if (TacticalController != none)
			{
				ActiveID = TacticalController.GetActiveUnitStateRef().ObjectID;
			}
		}
		else if (bOrderPending)
		{
			Line = strPanelOrderSent;
		}
		else
		{
			Line = strPanelShowing;
		}
		if (EndTurnState == 2)
		{
			Line $= "<br>" $ class'UIUtilities_Text'.static.GetColoredText(Repl(strPanelYouReady, "%PLAYER", OtherName()), eUIState_Warning);
		}
		else if (bHostEndTurnVote && VoteTurn == TurnScanCount)
		{
			Line $= "<br>" $ class'UIUtilities_Text'.static.GetColoredText(Repl(strPanelOtherReady, "%PLAYER", OtherName()), eUIState_Good);
		}
	}
	Status = Line;
	return true;
}

/// Both (the panel): the name on a soldier's button, with a mark when the soldier cannot act any more.
function string PanelSoldierLabel(int UnitID)
{
	local X2TacticalGameRuleset Rules;
	local XComGameState_Unit UnitState;
	local string Label;

	UnitState = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(UnitID));
	if (UnitState == none)
	{
		return "?";
	}
	Label = UnitState.GetName(eNameType_Full);
	Rules = `TACTICALRULES;
	if (!IsOnXComSide(UnitState))
	{
		// Mind-controlled: on the list so the player sees where the soldier went, but not to command.
		Label @= strPanelNotUnderCommand;
	}
	else if (Rules != none && IsXComTurn() && !Rules.UnitHasActionsAvailable(UnitState))
	{
		Label @= strPanelDone;
	}
	return Label;
}

/// The soldiers' names without their IDs, for the panel.
static function string ShortUnitNames(const out array<int> UnitIDs)
{
	local XComGameState_Unit UnitState;
	local string Names;
	local int i;

	for (i = 0; i < UnitIDs.Length; i++)
	{
		UnitState = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(UnitIDs[i]));
		Names $= (i > 0 ? ", " : "") $ (UnitState != none ? UnitState.GetName(eNameType_Full) : "?");
	}
	return Names;
}

/// Client (the panel): one of this player's soldiers was clicked. Selected now if orders can be given;
/// otherwise it is the one selected when they can next (OnOrderModeBegan).
function PanelSelectSoldier(int UnitID)
{
	local XComCoop_WatchReplayMgr ReplayMgr;

	if (bIsHost || OwnedUnitIDs.Find(UnitID) == INDEX_NONE)
	{
		return;
	}
	ReplayMgr = GetWatchReplayMgr();
	if (ReplayMgr != none && ReplayMgr.IsCommanding())
	{
		PanelPickID = 0;
		SelectOwnedUnit(UnitID);
		return;
	}
	PanelPickID = UnitID;
}

// --- Phase 5: the game's own keys on the client -------------------------------------------------------
//
// While a client gives orders, the game's replay manager is a tutorial manager (XComCoop_WatchReplayMgr),
// and with one in place the game takes no change of soldier and no end of turn from its player
// (XComTacticalController.Visualizer_CycleToNextAvailableUnit, XComTacticalInput.Back_Button and
// ClickSoldier all stop at "a tutorial manager exists"). Until 05.12.2026 a panel of this mod's had
// buttons for both; the players asked for the game's keys and no box.
// The keys go to the user interface before the game's own handlers (XComInputBase.InputEvent), and the
// Highlander lets a mod ask for the ones a screen would get (UIScreenStack.SubscribeToOnInputForScreen,
// issue #501). So the session asks for the tactical HUD's: they come here only when no menu, dialog or
// other screen above the HUD has taken them. The screen stack holds that subscription (it lives with
// the map, and drops it when the HUD goes); the session keeps no reference to either.

/// Client, a few times a second in a mission: asks the screen stack for the tactical HUD's keys. Asking
/// again for the same screen changes nothing.
function EnsureTacticalKeys()
{
	local XComPresentationLayer TacticalPres;
	local UITacticalHUD HUD;

	if (bIsHost || !bWatchingTactical || !class'XComCoop_Config'.default.bClientUsesGameKeys)
	{
		return;
	}
	TacticalPres = XComPresentationLayer(class'XComCoop_Util'.static.GetPres());
	HUD = TacticalPres != none ? TacticalPres.GetTacticalHUD() : none;
	if (HUD == none || !HUD.bIsInited || HUD.Movie == none || HUD.Movie.Stack == none)
	{
		return;
	}
	HUD.Movie.Stack.SubscribeToOnInputForScreen(HUD, OnTacticalHudInput);
	if (!bKeysLogged)
	{
		bKeysLogged = true;
		`log("Session: the game's keys for the next and the previous soldier and for the end of the turn come to this mod here",, 'XComCoop');
	}
}

/// Client (the screen stack, for every key and button the tactical HUD would get): the game's own keys
/// for the next and the previous soldier and for the end of the turn, as XComTacticalInput reads them
/// while a soldier is under control (Key_Tab, Key_Left_Shift, Mouse4, Mouse5, the bumpers; Back_Button
/// from Backspace, End and the controller's Select). Acted on when the key is let go, as the game does.
/// True = taken; everything else goes on to the game.
function bool OnTacticalHudInput(UIScreen Screen, int iInput, int ActionMask)
{
	local XComTacticalController TacticalController;
	local UITacticalHUD HUD;
	local int Direction;
	local bool bEndTurn;

	if (bIsHost || !bWatchingTactical || OwnedUnitIDs.Length == 0 || bMissionOverHeard
		|| !class'XComCoop_Config'.default.bClientUsesGameKeys)
	{
		return false;
	}
	switch (iInput)
	{
	case class'UIUtilities_Input'.const.FXS_KEY_TAB:
	case class'UIUtilities_Input'.const.FXS_MOUSE_4:
	case class'UIUtilities_Input'.const.FXS_BUTTON_RBUMPER:
		Direction = 1;
		break;
	case class'UIUtilities_Input'.const.FXS_KEY_LEFT_SHIFT:
	case class'UIUtilities_Input'.const.FXS_MOUSE_5:
	case class'UIUtilities_Input'.const.FXS_BUTTON_LBUMPER:
		Direction = -1;
		break;
	case class'UIUtilities_Input'.const.FXS_KEY_BACKSPACE:
	case class'UIUtilities_Input'.const.FXS_KEY_END:
	case class'UIUtilities_Input'.const.FXS_BUTTON_SELECT:
		bEndTurn = true;
		break;
	default:
		return false;
	}
	HUD = UITacticalHUD(Screen);
	TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	if (HUD == none || TacticalController == none || HUD.IsMenuRaised())
	{
		// An aim is open: there these keys are the aim's own (the next target, and so on).
		return false;
	}
	if ((ActionMask & class'UIUtilities_Input'.const.FXS_ACTION_RELEASE) == 0)
	{
		return false;
	}
	if (bEndTurn)
	{
		RequestEndTurn();
		return true;
	}
	if (iInput == class'UIUtilities_Input'.const.FXS_KEY_TAB && TacticalController.PlayerInput != none
		&& (TacticalController.PlayerInput.PressedKeys.Find('LeftShift') != INDEX_NONE
			|| TacticalController.PlayerInput.PressedKeys.Find('RightShift') != INDEX_NONE))
	{
		// Shift and Tab together: the previous soldier, as in the game.
		Direction = -1;
	}
	SelectNextOwnedUnit(Direction);
	return true;
}

/// Client (XComCoop_XGPlayer.EndTurn, which the End Turn button on the game's HUD ends in): does this
/// player's End Turn go to the host as its word that it is done?
function bool ClientEndsTurnThroughHost()
{
	return !bIsHost && bWatchingTactical && OwnedUnitIDs.Length > 0;
}

/// Client (XComCoop_UITacticalHUD_MouseControls): one of the buttons at the bottom left of the HUD.
/// 1 = End Turn, 2 = next soldier, 3 = previous soldier. They do what the keys do here
/// (OnTacticalHudInput). False = not in a mission of the host's with soldiers of this player's: the
/// game's own button then.
function bool OnClientHudButton(int Button)
{
	if (bIsHost || !bWatchingTactical || OwnedUnitIDs.Length == 0)
	{
		return false;
	}
	switch (Button)
	{
	case 1:
		`log("Session: the HUD's End Turn button",, 'XComCoop');
		RequestEndTurn();
		return true;
	case 2:
		SelectNextOwnedUnit(1);
		return true;
	case 3:
		SelectNextOwnedUnit(-1);
		return true;
	}
	return false;
}

// --- Phase 5, step 4: starting a mission together ---------------------------------------------------
//
// DESIGN.md, chapter 5 and phase 5: the one who starts a mission chooses, on squad select, whether it
// is for both players (the button this mod adds there, OnSquadSelectOpened). The mission always runs
// in the host's game: the host works out everything (chapter 1), and the client's game shows it and
// gives orders (steps 1 to 3).
//
// The host starts it: the client hears it with the squad (CMD_HOST_MISSION) and, once the host's
// mission is under way and listening, loads it by itself instead of waiting for WATCH MISSION
// (LinkToHostMission). The squad is split from the first turn (StartMissionServer).
//
// The client starts it: the client chose the mission and leads it in its own copy of the campaign
// from squad select on, as in phase 4 (AskForMission). When its player launches, the client asks the
// host to start that mission in the host's game instead, with the squad it chose (AskTogether). What
// the player changed since the campaigns split (equipment in squad select) goes first, as requests.
// If the host agrees, the client drops its own copy and its own launch (AbandonLocalMission) and says
// go; the host puts the squad in, starts the mission the way the game's own launch does
// (LaunchTogetherMission), and from there it is a mission the host started together. The host's
// campaign stays the one that counts, so nothing has to be taken over afterwards. If the host cannot,
// or the client's own launch got too far first, the mission goes on as the client's own (phase 4).

/// The mission needs both players from the start (chapter 7).
static function bool MissionNeedsBothPlayers(int MissionID)
{
	local XComGameState_MissionSite Mission;

	Mission = XComGameState_MissionSite(`XCOMHISTORY.GetGameStateForObjectID(MissionID));
	return Mission != none && class'XComCoop_Config'.default.MissionSourcesRequiringBothPlayers.Find(Mission.Source) != INDEX_NONE;
}

/// Both: can the mission whose squad is being chosen be played together? Host: the client is in the
/// campaign. Client: it leads (or has asked to lead) the mission, connected.
function bool TogetherOffered()
{
	if (!class'XComCoop_Config'.default.bHostListensDuringMission || SessionState != eCoopState_InCampaign || !class'XComCoop_Util'.static.IsConnected())
	{
		return false;
	}
	if (bIsHost)
	{
		return !bClientLoading && !bClientMission;
	}
	return bLocalMission || bMissionAsked;
}

/// Host: the mission being started must be played together (the client cannot lead such a mission).
function bool TogetherRequired()
{
	local XComGameState_HeadquartersXCom XComHQ;

	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	return bIsHost && XComHQ != none && MissionNeedsBothPlayers(XComHQ.MissionRef.ObjectID);
}

function string TogetherLabel()
{
	if (TogetherRequired())
	{
		return Repl(strTogetherRequired, "%PLAYER", OtherName());
	}
	return Repl(bTogetherChoice ? strTogetherOn : strTogetherOff, "%PLAYER", OtherName());
}

/// Both (XComCoop_UISquadSelectListener): squad select opened and stays open. The choice starts at
/// the default, and the button that changes it is added to the screen. The button belongs to the
/// screen; its click comes back here with the button itself, so no reference is kept.
function OnSquadSelectOpened(UIScreen Screen)
{
	local UIButton Button;

	// A mission the client chose is for both (HandleSquadOpenAsk).
	bTogetherChoice = class'XComCoop_Config'.default.bMissionsTogetherByDefault
		|| (bIsHost && ClientChosenMissionID != 0 && class'XComCoop_Requests'.static.GetXComHQ() != none
			&& class'XComCoop_Requests'.static.GetXComHQ().MissionRef.ObjectID == ClientChosenMissionID);
	bTogetherChoiceSet = true;
	bTogetherAsked = false;
	if (bIsHost)
	{
		// Step 6: nothing is left of the squad select before this one.
		bSquadSlotsLocked = false;
		bSquadSelectShared = false;
		SharedSquadMissionID = 0;
		ClientSquadSlots.Length = 0;
		bClientSquadReady = false;
		bClientUnitsPreset = false;
		PresetClientUnitIDs.Length = 0;
	}
	if (Screen == none || !TogetherOffered() || Screen.GetChildByName(TOGETHER_BUTTON_NAME, false) != none)
	{
		return;
	}
	Button = Screen.Spawn(class'UIButton', Screen);
	Button.InitButton(TOGETHER_BUTTON_NAME, TogetherLabel(), OnTogetherClicked);
	Button.AnchorTopCenter();
	Button.SetPosition(TOGETHER_BUTTON_X, TOGETHER_BUTTON_Y);
	Button.DisableNavigation();
	if (TogetherRequired())
	{
		Button.SetDisabled(true);
	}
	Say("Session: squad select: this mission is " $ ((bTogetherChoice || TogetherRequired()) ? "for both players" : "for this player alone")
		$ " (the button at the top, or CoopTogether in the console, changes it)");
	if (bIsHost && (bTogetherChoice || TogetherRequired()))
	{
		// Step 6: the other player chooses its half of the squad on its own screen.
		ShareSquadSelect(UISquadSelect(Screen), true);
	}
	if (bIsHost && Screen.Movie != none && Screen.Movie.Stack != none)
	{
		// The controller's button for LAUNCH goes past the button itself (UISquadSelect.OnUnrealCommand).
		Screen.Movie.Stack.SubscribeToOnInputForScreen(Screen, OnHostSquadSelectInput);
	}
}

// --- Phase 5: both READY before the mission starts --------------------------------------------------
//
// Wished for on 06.12.2026: the mission starts when both players are ready, and both see who is. The
// client has READY on its copy of squad select (step 6). The host's LAUNCH stays the game's button, but
// while squad select is shared it counts as the host's READY when the client is not ready yet
// (OnHostLaunchClicked). The lines at the top of squad select say where each player stands
// (SquadSelectPanelInfo).
//
// Made smoother on 06.12.2026: a player who changes a soldier on their side after READY (in or out, or
// what the soldier carries) is not ready any more, and both see it (SquadSideSignature, in
// SquadSelectTick). And when both are READY, the lines count down LaunchCountdownSeconds before the
// mission starts (or the next squad comes); a press of READY or a change on either side stops it
// (StartLaunchCountdown, LaunchCountdownTick).

/// Host: does the host's LAUNCH wait for the client's READY now?
function bool HostLaunchGateActive()
{
	// Not while the client has no place in the squad being chosen (the host's whole squad).
	return bIsHost && bSquadSelectShared && class'XComCoop_Config'.default.bBothReadyToLaunch && TogetherOffered()
		&& ClientSquadSlots.Length > 0;
}

/// Host (SquadSelectTick): LAUNCH on the host's squad select, and the button for the next squad in a
/// mission with several, go through OnHostLaunchClicked while they wait for both; otherwise they are the
/// game's own again. The game makes the button again whenever it redraws the screen, so this is put back
/// on every look.
function GuardHostLaunchButton(UISquadSelect SquadSelect)
{
	if (SquadSelect == none || SquadSelect.LaunchButton == none || SquadSelect.bLaunched)
	{
		return;
	}
	if (HostLaunchGateActive())
	{
		SquadSelect.LaunchButton.OnClickedDelegate = OnHostLaunchClicked;
	}
	else if (IsNextSquadStep(SquadSelect))
	{
		SquadSelect.LaunchButton.OnClickedDelegate = SquadSelect.OnNextSquad;
	}
	else
	{
		SquadSelect.LaunchButton.OnClickedDelegate = SquadSelect.OnLaunchMission;
	}
}

/// Host: LAUNCH (the button, or the controller's) while squad select is shared. With the client READY the
/// mission starts; otherwise the host is READY now (or not any more, on a second press), and the mission
/// starts when the client is too.
function OnHostLaunchClicked(UIButton Button)
{
	local UISquadSelect SquadSelect;
	local bool bNext;

	SquadSelect = OpenSquadSelect();
	if (SquadSelect == none || SquadSelect.bLaunched)
	{
		return;
	}
	bNext = IsNextSquadStep(SquadSelect);
	if (!HostLaunchGateActive())
	{
		if (bNext)
		{
			GoToNextSharedSquad(SquadSelect);
		}
		else
		{
			LaunchSharedSquad(SquadSelect);
		}
		return;
	}
	if (bNext ? !SquadSelect.CurrentSquadHasEnoughSoldiers() : !SquadSelect.CanLaunchMission())
	{
		SquadSelect.Movie.Pres.PlayUISound(eSUISound_MenuClose);
		return;
	}
	bHostSquadReady = !bHostSquadReady;
	if (bHostSquadReady)
	{
		HostReadySignature = SquadSideSignature(false);
	}
	if (bHostSquadReady && bClientSquadReady)
	{
		StartLaunchCountdown();
	}
	else
	{
		CancelLaunchCountdown();
	}
	SendHostSquadReady();
	SquadSelect.Movie.Pres.PlayUISound(eSUISound_MenuSelect);
	Say("Session: " $ (bHostSquadReady ? "READY: " $ (bNext ? "the next squad comes" : "the mission starts") $ " when " $ OtherName()
		$ " is READY too" : "not ready after all"));
	if (bHostSquadReady && !bClientSquadReady)
	{
		ShowBanner(strSquadSelectTitle, Repl(strSquadHostWaitsReady, "%PLAYER", OtherName()), eUIState_Normal);
	}
	NotifyChanged();
}

/// Host: both are READY. The lines count down, and the launch (or the next squad) comes when they are at 0
/// (LaunchCountdownTick). With LaunchCountdownSeconds at 0, at once, as before 06.12.2026.
function StartLaunchCountdown()
{
	if (class'XComCoop_Config'.default.LaunchCountdownSeconds <= 0)
	{
		// On the next tick, not inside the network's call.
		class'XComCoop_Timers'.static.Schedule(0.05, false, nameof(LaunchWhenBothReady), self);
		return;
	}
	LaunchCountdownEnd = class'XComCoop_Util'.static.Now() + class'XComCoop_Config'.default.LaunchCountdownSeconds;
	LaunchCountdownShown = -1;
	Say("Session: both players are READY; " $ (IsNextSquadStep(OpenSquadSelect()) ? "the next squad" : "the launch") $ " in "
		$ class'XComCoop_Config'.default.LaunchCountdownSeconds $ " s");
}

/// Host: the countdown stops (someone is not READY any more).
function CancelLaunchCountdown()
{
	if (LaunchCountdownEnd <= 0)
	{
		return;
	}
	LaunchCountdownEnd = 0;
	Say("Session: the countdown to the launch stopped");
}

/// Host (SquadSelectTick): the countdown's end, or its stop when the reason for it is gone.
function LaunchCountdownTick()
{
	local float Time;

	if (LaunchCountdownEnd <= 0)
	{
		return;
	}
	if (!bHostSquadReady || !bClientSquadReady || !HostLaunchGateActive())
	{
		CancelLaunchCountdown();
		SendHostSquadReady();
		return;
	}
	Time = class'XComCoop_Util'.static.Now();
	// Now() starts again on a new map; a time far before the countdown began means that.
	if (Time >= LaunchCountdownEnd || Time < LaunchCountdownEnd - class'XComCoop_Config'.default.LaunchCountdownSeconds - 1)
	{
		LaunchCountdownEnd = 0;
		LaunchWhenBothReady();
	}
}

/// Host: one side of the squad being chosen, with what each soldier there carries: every soldier and item
/// by the history index of its newest version. A READY side whose signature changed has been changed since.
function string SquadSideSignature(bool bClientSide)
{
	local XComGameStateHistory History;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_Unit Unit;
	local XComGameState_BaseObject Item;
	local string Signature;
	local int Slot, i;

	History = `XCOMHISTORY;
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	if (XComHQ == none)
	{
		return "";
	}
	for (Slot = 0; Slot < XComHQ.Squad.Length; Slot++)
	{
		if ((ClientSquadSlots.Find(Slot) != INDEX_NONE) != bClientSide)
		{
			continue;
		}
		Signature $= "|" $ Slot $ ":" $ XComHQ.Squad[Slot].ObjectID;
		Unit = XComGameState_Unit(History.GetGameStateForObjectID(XComHQ.Squad[Slot].ObjectID));
		if (Unit == none)
		{
			continue;
		}
		Signature $= "@" $ (Unit.GetParentGameState() != none ? Unit.GetParentGameState().HistoryIndex : -1);
		for (i = 0; i < Unit.InventoryItems.Length; i++)
		{
			Item = History.GetGameStateForObjectID(Unit.InventoryItems[i].ObjectID);
			Signature $= "," $ Unit.InventoryItems[i].ObjectID $ "@" $ ((Item != none && Item.GetParentGameState() != none) ? Item.GetParentGameState().HistoryIndex : -1);
		}
	}
	return Signature;
}

/// Host: the game's own launch, as if its player had pressed LAUNCH with nothing waiting.
function LaunchSharedSquad(UISquadSelect SquadSelect)
{
	if (SquadSelect == none || SquadSelect.bLaunched)
	{
		return;
	}
	Say("Session: launching the mission" $ (bSquadSelectShared ? " (both players are READY)" : ""));
	SquadSelect.OnLaunchMission(SquadSelect.LaunchButton);
}

/// Host (a timer from HandleSquadReady, not from inside the network's call): both are READY.
function LaunchWhenBothReady()
{
	local UISquadSelect SquadSelect;

	if (!bIsHost || !bHostSquadReady || !bClientSquadReady || !HostLaunchGateActive())
	{
		return;
	}
	SquadSelect = OpenSquadSelect();
	if (IsNextSquadStep(SquadSelect))
	{
		GoToNextSharedSquad(SquadSelect);
	}
	else
	{
		LaunchSharedSquad(SquadSelect);
	}
}

/// Host: tells the client whether the host's player is READY.
function SendHostSquadReady()
{
	local array<byte> Params;

	if (!bIsHost || !class'XComCoop_Util'.static.IsConnected())
	{
		return;
	}
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(bHostSquadReady, Params);
	// The client's READY as it stands here (it drops when its side changed), and the countdown in ms (0 = none).
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(bClientSquadReady, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(LaunchCountdownEnd > 0
		? Max(1, int((LaunchCountdownEnd - class'XComCoop_Util'.static.Now()) * 1000.0)) : 0, Params);
	SendCommand(CMD_SQUAD_HOST_READY, Params);
}

/// Client: the host's player is READY, or not any more.
function HandleSquadHostReady(array<byte> RawParams)
{
	local bool bReady, bStillReady;
	local int CountdownMs;

	if (bIsHost || RawParams.Length == 0)
	{
		return;
	}
	bReady = class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams) && bSquadSelectShared;
	bStillReady = RawParams.Length > 0 ? class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams) : bClientSquadReady;
	CountdownMs = RawParams.Length > 0 ? class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams) : 0;
	LaunchCountdownEnd = CountdownMs > 0 ? class'XComCoop_Util'.static.Now() + CountdownMs / 1000.0 : 0.0;
	if (LaunchCountdownEnd <= 0)
	{
		LaunchCountdownShown = -1;
	}
	if (bClientSquadReady && !bStillReady)
	{
		// This player changed a soldier on its side after READY (the host's check, SquadSideSignature).
		bClientSquadReady = false;
		Say("Session: this player's side of the squad changed after READY; not ready any more");
		ShowBanner(strSquadSelectTitle, strSquadReadyDroppedClient, eUIState_Warning);
		RefreshCopyReadyButton();
	}
	if (bReady != bHostSquadReady)
	{
		bHostSquadReady = bReady;
		Say("Session: " $ OtherName() $ (bReady ? " is READY" : " is choosing again"));
		if (bReady && !bClientSquadReady)
		{
			ShowBanner(strSquadSelectTitle, Repl(strSquadClientMustReady, "%PLAYER", OtherName()), eUIState_Good);
		}
	}
	NotifyChanged();
}

/// Client: the READY button on the copy of squad select shows what the session has.
function RefreshCopyReadyButton()
{
	local XComPresentationLayerBase Pres;
	local XComCoop_UISquadSelect Copy;

	Pres = class'XComCoop_Util'.static.GetPres();
	Copy = (Pres != none && Pres.ScreenStack != none) ? XComCoop_UISquadSelect(Pres.ScreenStack.GetFirstInstanceOf(class'XComCoop_UISquadSelect')) : none;
	if (Copy != none)
	{
		Copy.CreateOrUpdateLaunchButton();
	}
}

/// Host (the input of its squad select, Highlander's SubscribeToOnInputForScreen): the controller's button
/// for LAUNCH waits for both, as the button on screen does.
function bool OnHostSquadSelectInput(UIScreen Screen, int iInput, int ActionMask)
{
	local UISquadSelect SquadSelect;

	SquadSelect = UISquadSelect(Screen);
	if (iInput != class'UIUtilities_Input'.const.FXS_BUTTON_X || SquadSelect == none || !HostLaunchGateActive() || bClientSquadReady)
	{
		return false;
	}
	if ((ActionMask & class'UIUtilities_Input'.const.FXS_ACTION_RELEASE) != 0)
	{
		OnHostLaunchClicked(SquadSelect.LaunchButton);
	}
	return true;
}

function OnTogetherClicked(UIButton Button)
{
	ToggleTogether();
	if (Button != none)
	{
		Button.SetText(TogetherLabel());
	}
}

/// Both (the button on squad select, console: CoopTogether): together or alone, for the mission whose
/// squad is being chosen.
function ToggleTogether()
{
	local XComPresentationLayerBase Pres;
	local UIScreen SquadSelect;
	local UIButton Button;

	if (!TogetherOffered())
	{
		Say("Session: together or alone is chosen on squad select, with the other player in the campaign");
		return;
	}
	if (!TogetherRequired() && !bTogetherAsked)
	{
		bTogetherChoice = !bTogetherChoice;
		bTogetherChoiceSet = true;
	}
	Say("Session: " $ TogetherLabel());
	// From the console: the button shows it too.
	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres != none && Pres.ScreenStack != none)
	{
		SquadSelect = Pres.ScreenStack.GetFirstInstanceOf(class'UISquadSelect');
		if (SquadSelect != none)
		{
			Button = UIButton(SquadSelect.GetChildByName(TOGETHER_BUTTON_NAME, false));
			if (Button != none)
			{
				Button.SetText(TogetherLabel());
			}
			if (bIsHost)
			{
				// Step 6: the other player's copy of squad select opens or closes with the choice.
				ShareSquadSelect(UISquadSelect(SquadSelect), bTogetherChoice || TogetherRequired());
			}
		}
	}
}

/// Client (MirrorGuard, while it leads a mission): its player has pressed LAUNCH on squad select. The
/// screen stays up, hidden, while the squad walks to the Skyranger (UISquadSelect.CloseScreen), which
/// leaves time to ask the host before this game's own launch goes on.
function WatchTogetherLaunch()
{
	local XComPresentationLayerBase Pres;
	local UISquadSelect SquadSelect;

	if (bIsHost || !bLocalMission || bTogetherAsked || !bTogetherChoice || !TogetherOffered())
	{
		return;
	}
	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres == none || Pres.ScreenStack == none)
	{
		return;
	}
	SquadSelect = UISquadSelect(Pres.ScreenStack.GetFirstInstanceOf(class'UISquadSelect'));
	if (SquadSelect != none && SquadSelect.bLaunched)
	{
		AskTogether();
	}
}

/// Client: asks the host to start the mission this client leads in the host's game, with the squad
/// chosen here. First what the player changed here since the campaigns split, as requests.
function AskTogether()
{
	local XComGameState_HeadquartersXCom XComHQ;
	local array<byte> Params;
	local array<int> Squad;
	local int Sent;

	if (bIsHost || bTogetherAsked || !bLocalMission || !TogetherOffered())
	{
		return;
	}
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	ReadSquad(Squad);
	if (XComHQ == none || XComHQ.MissionRef.ObjectID == 0 || Squad.Length == 0)
	{
		return;
	}
	bTogetherAsked = true;
	Sent = SendForkRequests();
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(XComHQ.MissionRef.ObjectID, Params);
	WriteSquad(Squad, Params);
	SendCommand(CMD_TOGETHER_ASK, Params);
	Say("Session: asked " $ OtherName() $ " to start mission " $ XComHQ.MissionRef.ObjectID $ " ("
		$ class'XComCoop_Requests'.static.PlaceName(XComHQ.MissionRef.ObjectID) $ ") together, with " $ Squad.Length $ " soldiers: "
		$ UnitNames(Squad) $ " (" $ Sent $ " changes from squad select sent first)");
}

/// Client: what its player changed in its own copy of the campaign since it split off from the host's
/// (equipment and the like, in squad select), sent to the host as requests. Not what belongs to the
/// mission itself (the flight there) or uses something made meanwhile. Returns how many went.
function int SendForkRequests()
{
	local XComGameStateHistory History;
	local XComGameState GameState;
	local CoopRequest Request;
	local int Index, Last, Sent;

	History = `XCOMHISTORY;
	Last = History.GetCurrentHistoryIndex();
	for (Index = SyncedIndex + 1; Index <= Last; Index++)
	{
		GameState = History.GetGameStateFromHistory(Index);
		if (GameState == none || !class'XComCoop_Requests'.static.Recognize(GameState, Index - 1, Request)
			|| class'XComCoop_Requests'.static.IsGeoscapeRequest(Request.Kind))
		{
			continue;
		}
		class'XComCoop_Requests'.static.UseTemplatesForNewItems(Request, SyncedIndex);
		if (class'XComCoop_Requests'.static.ReferencesNewObjects(Request, SyncedIndex))
		{
			Say("Session: not sent with the mission (made here meanwhile): " $ Request.Kind $ " " $ class'XComCoop_Requests'.static.Describe(Request));
			continue;
		}
		Request.BaseIndex = SyncedIndex;
		SendRequest(Request);
		Sent++;
	}
	return Sent;
}

/// Host: why the client's mission cannot be started here now with that squad, or ''.
function name CheckTogetherLaunch(int MissionID, const out array<int> Squad)
{
	local XComGameStateHistory History;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_MissionSite Mission;
	local XComGameState_Unit UnitState;
	local int i;

	History = `XCOMHISTORY;
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	if (!class'XComCoop_Config'.default.bHostListensDuringMission)
	{
		return 'MissionHostOnly';
	}
	if (!bClientMission || ClientMissionID != MissionID)
	{
		return 'TryAgain';
	}
	if (SessionState != eCoopState_InCampaign || XComHQ == none || !IsStrategyRunning())
	{
		return 'HostNotReady';
	}
	if (XComHQ.IsCurrentlyInFlight())
	{
		return 'InFlight';
	}
	Mission = XComGameState_MissionSite(History.GetGameStateForObjectID(MissionID));
	if (Mission == none || !Mission.Available)
	{
		return 'NotAvailable';
	}
	if (Squad.Length == 0)
	{
		return 'SquadChanged';
	}
	for (i = 0; i < Squad.Length; i++)
	{
		UnitState = XComGameState_Unit(History.GetGameStateForObjectID(Squad[i]));
		if (UnitState == none || !UnitState.IsSoldier() || !UnitState.IsAlive() || UnitState.IsOnCovertAction()
			|| XComHQ.Crew.Find('ObjectID', Squad[i]) == INDEX_NONE)
		{
			return 'SquadChanged';
		}
	}
	return '';
}

/// Host: the client wants its mission started here, for both. The answer goes back at once; the
/// mission starts when the client says go (HandleTogetherGo), which it does once its own launch is off.
function HandleTogetherAsk(array<byte> RawParams)
{
	local array<byte> Params;
	local array<int> Squad;
	local name Reason;
	local int MissionID;

	if (!bIsHost || RawParams.Length == 0)
	{
		return;
	}
	MissionID = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	ReadSquadParams(RawParams, Squad);
	Reason = CheckTogetherLaunch(MissionID, Squad);
	Say("Session: " $ OtherName() $ " asks to start mission " $ MissionID $ " (" $ class'XComCoop_Requests'.static.PlaceName(MissionID)
		$ ") together, with " $ Squad.Length $ " soldiers: " $ (Reason == '' ? "yes" : "no, " $ Reason));
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(Reason == '', Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Reason), Params);
	SendCommand(CMD_TOGETHER_ANSWER, Params);
	if (Reason != '')
	{
		return;
	}
	bTogetherPending = true;
	TogetherMissionID = MissionID;
	TogetherSquad = Squad;
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.TogetherGoTimeoutSeconds, false, nameof(TogetherGoTimeout), self);
	ShowBanner(strMissionTitle, Repl(Repl(strTogetherAskedHost, "%PLAYER", OtherName()),
		"%MISSION", class'XComCoop_Requests'.static.PlaceName(MissionID)), eUIState_Good);
}

/// Host: no go came. The client's own launch got too far, or the connection went; its mission stays
/// its own (phase 4).
function TogetherGoTimeout()
{
	if (!bIsHost || !bTogetherPending)
	{
		return;
	}
	bTogetherPending = false;
	Say("Session: no go from " $ OtherName() $ " for the mission together; it stays " $ OtherName() $ "'s own");
}

/// Host: the client's own launch is off; the mission starts here. From a timer, a moment later: the
/// launch closes the connection (OnMissionStart), which is not done from inside a message of that
/// connection, and the client's go is its last word before this game's "on a mission" reaches it.
function HandleTogetherGo()
{
	if (!bIsHost || !bTogetherPending)
	{
		return;
	}
	Say("Session: " $ OtherName() $ " says go; starting the mission together");
	class'XComCoop_Timers'.static.Cancel(nameof(TogetherGoTimeout), self);
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.CampaignLoadDelaySeconds, false, nameof(LaunchTogetherMission), self);
}

/// Host: starts the client's mission in this game with the client's squad, the way the game's own
/// launch does once the squad is chosen (XComGameState_MissionSite.SelectSquad and ConfirmMission),
/// without the Skyranger's flight on the Geoscape: the mission is prepared, the squad put in, and the
/// tactical game launched. OnPreMission follows (OnMissionStart), which tells the client and closes
/// the connection for the map load, as for any mission of the host's.
function LaunchTogetherMission()
{
	local XComGameStateHistory History;
	local XComHeadquartersGame HQGame;
	local XComGameState NewGameState;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_MissionSite Mission;
	local StateObjectReference UnitRef;
	local array<byte> Params;
	local name Reason;
	local int MissionID, i;

	if (!bIsHost || !bTogetherPending)
	{
		// The client left meanwhile, or its own launch came first (ResetMissionFlags, HandleMissionStarted).
		return;
	}
	bTogetherPending = false;
	History = `XCOMHISTORY;
	HQGame = XComHeadquartersGame(class'WorldInfo'.static.GetWorldInfo().Game);
	MissionID = TogetherMissionID;
	// Once more: a moment has passed since the answer.
	Reason = CheckTogetherLaunch(MissionID, TogetherSquad);
	if (Reason == '' && (HQGame == none || HQGame.GetGameCore() == none))
	{
		Reason = 'HostNotReady';
	}
	if (Reason != '')
	{
		// The client is back in this campaign already; mirroring again, as after it backs out of squad select.
		Say("Session: cannot start " $ OtherName() $ "'s mission together after all: " $ Reason);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(false, Params);
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Reason), Params);
		SendCommand(CMD_TOGETHER_ANSWER, Params);
		HandleMissionCancel();
		return;
	}
	Say("Session: starting mission " $ MissionID $ " (" $ class'XComCoop_Requests'.static.PlaceName(MissionID) $ ") together, with "
		$ OtherName() $ "'s squad: " $ UnitNames(TogetherSquad));
	// The client leads no mission any more: this game runs it. (Clears the squad that was locked for it.)
	ResetMissionFlags();
	HQGame.GetGameCore().PrepareTacticalBattle(MissionID);

	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("XComCoop: squad for a mission started together");
	XComHQ = XComGameState_HeadquartersXCom(NewGameState.ModifyStateObject(class'XComGameState_HeadquartersXCom', XComHQ.ObjectID));
	XComHQ.Squad.Length = 0;
	for (i = 0; i < TogetherSquad.Length; i++)
	{
		UnitRef.ObjectID = TogetherSquad[i];
		XComHQ.Squad.AddItem(UnitRef);
	}
	XComHQ.AllSquads.Length = 0;
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);

	Mission = XComGameState_MissionSite(History.GetGameStateForObjectID(MissionID));
	bLaunchingForClient = true;
	Mission.ConfirmMission();
	bLaunchingForClient = false;
}

/// Client: the host's answer to AskTogether.
function HandleTogetherAnswer(array<byte> RawParams)
{
	local array<byte> Params;
	local name Reason;
	local bool bOk;

	if (bIsHost || RawParams.Length == 0)
	{
		return;
	}
	bOk = class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	Reason = name(class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams));
	if (!bOk)
	{
		Say("Session: " $ OtherName() $ " cannot start the mission together: " $ Reason
			$ (bLocalMission ? "; it goes on as this player's own" : "; the mission is off"));
		if (bLocalMission)
		{
			ShowBanner(strMissionTitle, Repl(Repl(strTogetherRefused, "%REASON", class'XComCoop_Requests'.static.ReasonText(Reason)),
				"%PLAYER", OtherName()), eUIState_Warning);
		}
		else
		{
			// After this game's own launch was dropped for it (AbandonLocalMission): back in the host's campaign.
			ShowBanner(strMissionTitle, Repl(Repl(strMissionRefused, "%REASON", class'XComCoop_Requests'.static.ReasonText(Reason)),
				"%PLAYER", OtherName()), eUIState_Bad);
		}
		return;
	}
	if (!bTogetherAsked || !bLocalMission || SessionState != eCoopState_InCampaign || !IsStrategyRunning())
	{
		// This game's own launch got too far (the mission loads here). The host gives up when no go comes.
		Say("Session: " $ OtherName() $ " would start the mission together, but this game's own launch is too far along; it stays this player's own");
		return;
	}
	Say("Session: " $ OtherName() $ " starts the mission together; this game's own launch is off");
	AbandonLocalMission();
	Params.Length = 0;
	SendCommand(CMD_TOGETHER_GO, Params);
	ShowBanner(strMissionTitle, Repl(strTogetherStartingClient, "%PLAYER", OtherName()), eUIState_Good);
	NotifyChanged();
}

/// Client: the mission it led goes on in the host's game instead. This game's own copy of the
/// campaign since it split off goes, and with it the launch under way: squad select, if it is still
/// up behind the walk to the Skyranger, takes the way out of a squad select that was cancelled when
/// that ends (UISquadSelect.GoToGeoscape with bLaunched off); the Skyranger's flight is undone like
/// any flight of the client's own; and the "Skyranger has arrived" screen closes.
function AbandonLocalMission()
{
	local XComPresentationLayerBase Pres;
	local UISquadSelect SquadSelect;
	local UIScreen Arrived;

	bMissionAsked = false;
	bLocalMission = false;
	bTogetherAsked = false;
	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres != none && Pres.ScreenStack != none)
	{
		SquadSelect = UISquadSelect(Pres.ScreenStack.GetFirstInstanceOf(class'UISquadSelect'));
		if (SquadSelect != none)
		{
			if (SquadSelect.bLaunched)
			{
				SquadSelect.bLaunched = false;
			}
			else
			{
				SquadSelect.CloseScreen();
			}
		}
		Arrived = Pres.ScreenStack.GetFirstInstanceOf(class'UISkyrangerArrives');
		if (Arrived != none)
		{
			Pres.ScreenStack.Pop(Arrived);
		}
	}
	ExaminedUntil = `XCOMHISTORY.GetCurrentHistoryIndex();
	RollbackLocalChanges(true);
	RefreshStrategyView(false);
	// The flight just undone was this mission's; no "only the host can change this" for it.
	FlightRequestedAt = class'XComCoop_Util'.static.Now();
	ResetClientFlightUI();
}

// --- Phase 5, step 6: the shared squad select -------------------------------------------------------
//
// After the first missions together (03.12.2026) the client was only pulled along when the host
// launched. Now the squad is chosen together. The host's squad select is the game's own; when its
// mission is for both players, the client's game opens a copy of it (XComCoop_UISquadSelect) that shows
// the same squad. The line-up is split down the middle: the left side is the host's, the right side the
// client's, and with an odd number the host, who starts the mission, has one place more (chapter 5).
// Each player fills the places on their own side and equips those soldiers; the other side's places are
// locked. What the client does goes to the host as requests, like everything else it does on the Avenger
// (a place filled or emptied: 'SquadSlot', XComCoop_Requests.SetSquadSlot; equipment: the Armory's
// requests), and comes back with the mirroring. The host launches. In the mission each player commands
// the soldiers from their own places (SnapshotClientSquad, AssignClientUnits).
//
// Missions the game asks several squads for (UISquadSelect.SquadCount: Lost and Abandoned, the Chosen's
// attack on the Avenger) are shared too since 06.12.2026, one squad after the other, as the game's own
// screen shows them (UISquadSelect.OnNextSquad). Each squad is split down the middle, the odd place the
// host's in the first and the client's in the second; or, in the missions listed in
// WholeSquadPerPlayerMissions, the host chooses the first squad and the client the second. The host goes
// on to the next squad when both are READY, as with the launch. Before that the host chose every squad
// alone and the client commanded the second one. A mission the client chose itself (step 4) is still the
// client's to choose alone.

/// The squad select on screen here, or none: the game's own on the host, the copy on the client.
static function UISquadSelect OpenSquadSelect()
{
	local XComPresentationLayerBase Pres;

	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres == none || Pres.ScreenStack == none)
	{
		return none;
	}
	return UISquadSelect(Pres.ScreenStack.GetFirstInstanceOf(class'UISquadSelect'));
}

/// Host (ShareSquadSelect): notes how the open squad select is laid out: its places in the order on
/// screen, left to right (UISquadSelect.SlotListOrder; the squad's own order is not that), how many squads
/// it takes, and whether each player chooses a whole one.
function SetUpSharedSquads(UISquadSelect SquadSelect)
{
	local XComGameState_HeadquartersXCom XComHQ;
	local int i;

	SharedSquadShown.Length = 0;
	for (i = 0; i < SquadSelect.SlotListOrder.Length; i++)
	{
		if (SquadSelect.SlotListOrder[i] < SquadSelect.SoldierSlotCount)
		{
			SharedSquadShown.AddItem(SquadSelect.SlotListOrder[i]);
		}
	}
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	SharedSquadCount = Max(1, SquadSelect.SquadCount);
	bSharedWholeSquads = SharedSquadCount > 1 && XComHQ != none && WholeSquadMission(XComHQ.MissionRef.ObjectID);
	bSharedChosenByClient = XComHQ != none && ClientChosenMissionID != 0 && XComHQ.MissionRef.ObjectID == ClientChosenMissionID;
	SharedSquadIndex = XComHQ != none ? Min(XComHQ.AllSquads.Length, SharedSquadCount - 1) : 0;
}

/// Host: the places that are the client's in the squad with this index (from 0). The right half of the
/// line-up as the screen shows it; the host, who starts the mission, keeps the odd place in the first
/// squad, and the client gets it in the second, so both have as many soldiers. Or, with whole squads, all
/// places of every squad after the first.
function ClientPlacesForSquad(int SquadIndex, out array<int> Places)
{
	local int i, HostShare;

	Places.Length = 0;
	if (bSharedWholeSquads)
	{
		if (SquadIndex >= 1)
		{
			Places = SharedSquadShown;
		}
		return;
	}
	if (SharedSquadCount <= 1)
	{
		// The one who chose the mission keeps the odd place.
		HostShare = bSharedChosenByClient ? SharedSquadShown.Length / 2 : (SharedSquadShown.Length + 1) / 2;
	}
	else
	{
		HostShare = (SquadIndex & 1) == 0 ? (SharedSquadShown.Length + 1) / 2 : SharedSquadShown.Length / 2;
	}
	for (i = HostShare; i < SharedSquadShown.Length; i++)
	{
		Places.AddItem(SharedSquadShown[i]);
	}
}

/// Is this a mission where each player chooses a whole squad (WholeSquadPerPlayerMissions)?
static function bool WholeSquadMission(int MissionID)
{
	local XComGameState_MissionSite Mission;

	Mission = XComGameState_MissionSite(`XCOMHISTORY.GetGameStateForObjectID(MissionID));
	return Mission != none
		&& class'XComCoop_Config'.default.WholeSquadPerPlayerMissions.Find(Mission.GeneratedMission.Mission.MissionName) != INDEX_NONE;
}

/// Is the squad select's big button the one that goes on to the next squad (a mission with several,
/// before the last one), rather than LAUNCH?
static function bool IsNextSquadStep(UISquadSelect SquadSelect)
{
	return SquadSelect != none && SquadSelect.XComHQ != none && SquadSelect.XComHQ.AllSquads.Length < SquadSelect.SquadCount - 1;
}

/// Host (OnSquadSelectOpened, ToggleTogether): shares the open squad select with the client, or stops
/// sharing it (the mission is for this player alone after all).
function ShareSquadSelect(UISquadSelect SquadSelect, bool bShare)
{
	local XComGameState_HeadquartersXCom XComHQ;

	if (!bIsHost)
	{
		return;
	}
	if (!bShare)
	{
		if (bSquadSelectShared)
		{
			bSquadSelectShared = false;
			bClientSquadReady = false;
			bHostSquadReady = false;
			bClientUnitsPreset = false;
			PresetClientUnitIDs.Length = 0;
			SendSquadSelect(false, false);
			Say("Session: squad select is this player's alone again");
			if (bSquadSlotsLocked)
			{
				// The other player's places are this player's again, and shown so.
				bSquadSlotsLocked = false;
				RedrawSquadSelect(SquadSelect);
			}
		}
		return;
	}
	if (bSquadSelectShared || SquadSelect == none || SquadSelect.bLaunched || !class'XComCoop_Config'.default.bSharedSquadSelect || !TogetherOffered())
	{
		return;
	}
	if (SquadSelect.Class != class'UISquadSelect')
	{
		// Another mod's squad select (a class override, for example a bigger or scrolling line-up). The
		// places, the lock on them and the client's copy are built on the game's own screen, so this one
		// is not shared: the host chooses the squad, and it is split when the mission starts, as before
		// step 6.
		Say("Session: squad select here is " $ SquadSelect.Class.Name $ ", another mod's; it is not shared, and the squad is split when the mission starts");
		return;
	}
	SetUpSharedSquads(SquadSelect);
	ClientPlacesForSquad(SharedSquadIndex, ClientSquadSlots);
	if (ClientSquadSlots.Length == 0 && SharedSquadCount <= 1)
	{
		return;
	}
	if (SharedSquadCount > 1)
	{
		Say("Session: this mission takes " $ SharedSquadCount $ " squads, chosen one after the other; "
			$ (bSharedWholeSquads ? "this player chooses the first, " $ OtherName() $ " the next" : "each squad is split between both players"));
	}
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	bSquadSelectShared = true;
	SharedSquadMissionID = XComHQ != none ? XComHQ.MissionRef.ObjectID : 0;
	bClientSquadReady = false;
	bHostSquadReady = false;
	SnapshotClientSquad();
	EnsureSquadSelectPanel(SquadSelect);
	SendSquadSelect(true, false);
	Say("Session: squad select is shared with " $ OtherName() $ ", who fills " $ ClientSquadSlots.Length $ " of "
		$ SquadSelect.SoldierSlotCount $ " places" $ (SharedSquadCount > 1 ? " in squad " $ (SharedSquadIndex + 1) $ " of " $ SharedSquadCount : ""));
}

/// Host (SquadSelectTick): a player who changed a soldier on their side after READY is not ready any more.
function CheckReadySides()
{
	local bool bChanged;

	if (bHostSquadReady && SquadSideSignature(false) != HostReadySignature)
	{
		bHostSquadReady = false;
		bChanged = true;
		Say("Session: this player changed its side of the squad after READY; not ready any more");
		ShowBanner(strSquadSelectTitle, strSquadReadyDroppedHost, eUIState_Warning);
	}
	if (bClientSquadReady && SquadSideSignature(true) != ClientReadySignature)
	{
		bClientSquadReady = false;
		bChanged = true;
		Say("Session: " $ OtherName() $ "'s side of the squad changed after READY; " $ OtherName() $ " is not ready any more");
	}
	if (bChanged)
	{
		CancelLaunchCountdown();
		SendHostSquadReady();
		NotifyChanged();
	}
}

/// Host: the squad select went on to another squad (the next one, when both were READY:
/// GoToNextSharedSquad; or back to the one before, with the screen's own back button). The client's
/// places are those of that squad now, and both choose again before going on.
function OnSharedSquadChanged(UISquadSelect SquadSelect, int NewIndex)
{
	SharedSquadIndex = NewIndex;
	ClientPlacesForSquad(NewIndex, ClientSquadSlots);
	bClientSquadReady = false;
	bHostSquadReady = false;
	LaunchCountdownEnd = 0;
	SendSquadSelect(true, false);
	RedrawSquadSelect(SquadSelect);
	Say("Session: squad select is at squad " $ (NewIndex + 1) $ " of " $ SharedSquadCount $ "; " $ OtherName() $ " fills "
		$ ClientSquadSlots.Length $ " of its places");
	NotifyChanged();
}

/// Host: the game's own step to the next squad (UISquadSelect.OnNextSquad), as if its player had pressed
/// the button with nothing waiting.
function GoToNextSharedSquad(UISquadSelect SquadSelect)
{
	local XComGameState_HeadquartersXCom XComHQ;

	if (SquadSelect == none || SquadSelect.bLaunched || !IsNextSquadStep(SquadSelect))
	{
		return;
	}
	Say("Session: on to the next squad" $ (bSquadSelectShared ? " (both players are READY)" : ""));
	SquadSelect.OnNextSquad(SquadSelect.LaunchButton);
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	if (bSquadSelectShared && XComHQ != none && XComHQ.AllSquads.Length != SharedSquadIndex)
	{
		OnSharedSquadChanged(SquadSelect, Min(XComHQ.AllSquads.Length, SharedSquadCount - 1));
	}
}

/// Host: tells the client that squad select is open for both, with the places that are the client's
/// and this game's history index (the client opens its copy once that update is there), or that it
/// closed: launched, or not.
function SendSquadSelect(bool bOpen, bool bLaunched)
{
	local array<byte> Params;

	if (!bIsHost || !class'XComCoop_Util'.static.IsConnected())
	{
		return;
	}
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(bOpen, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(bLaunched, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(SharedSquadMissionID, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(`XCOMHISTORY.GetCurrentHistoryIndex(), Params);
	WriteSquad(ClientSquadSlots, Params);
	// Which squad, of how many, and whether each player chooses a whole one.
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(SharedSquadIndex, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Max(1, SharedSquadCount), Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(bSharedWholeSquads, Params);
	SendCommand(CMD_SQUAD_SELECT, Params);
}

/// Host: the soldiers standing in the client's places right now. Taken while squad select is shared
/// and once more when the squad is launched; the mission that follows gives the client these soldiers
/// (OnMissionStart, AssignClientUnits).
function SnapshotClientSquad()
{
	local XComGameState_HeadquartersXCom XComHQ;
	local array<int> Places;
	local int i, k, Slot;

	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	if (XComHQ == none)
	{
		return;
	}
	PresetClientUnitIDs.Length = 0;
	if (SharedSquadShown.Length == 0)
	{
		bClientUnitsPreset = false;
		return;
	}
	// The squads chosen already, in order (all of them once launched: UISquadSelect.FinalizeReserveSquads),
	// then the one being chosen.
	for (k = 0; k < XComHQ.AllSquads.Length; k++)
	{
		ClientPlacesForSquad(k, Places);
		for (i = 0; i < Places.Length; i++)
		{
			Slot = Places[i];
			if (Slot < XComHQ.AllSquads[k].SquadMembers.Length && XComHQ.AllSquads[k].SquadMembers[Slot].ObjectID != 0)
			{
				PresetClientUnitIDs.AddItem(XComHQ.AllSquads[k].SquadMembers[Slot].ObjectID);
			}
		}
	}
	if (XComHQ.AllSquads.Length < Max(1, SharedSquadCount))
	{
		ClientPlacesForSquad(XComHQ.AllSquads.Length, Places);
		for (i = 0; i < Places.Length; i++)
		{
			Slot = Places[i];
			if (Slot < XComHQ.Squad.Length && XComHQ.Squad[Slot].ObjectID != 0)
			{
				PresetClientUnitIDs.AddItem(XComHQ.Squad[Slot].ObjectID);
			}
		}
	}
	bClientUnitsPreset = true;
}

/// Host (XComCoop_UISquadSelectPanel, a few times a second while squad select is up): keeps the list
/// of the client's soldiers current, tells the client when the squad is launched, and keeps the host's
/// player off the client's places: the game redraws a place as its own whenever it changes, so the
/// lock is put back here. An empty place stays open to both.
function SquadSelectTick(UISquadSelect SquadSelect)
{
	local XComGameState_HeadquartersXCom XComHQ;
	local UISquadSelect_ListItem ListItem;
	local int i;

	if (!bIsHost || SquadSelect == none)
	{
		return;
	}
	KeepSquadSelectHQ(SquadSelect);
	GuardHostLaunchButton(SquadSelect);
	if (!bSquadSelectShared)
	{
		return;
	}
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	if (!SquadSelect.bLaunched && XComHQ != none && XComHQ.AllSquads.Length < SharedSquadCount && XComHQ.AllSquads.Length != SharedSquadIndex)
	{
		// The next squad, or back to the one before (the screen's back button).
		OnSharedSquadChanged(SquadSelect, XComHQ.AllSquads.Length);
	}
	if (!SquadSelect.bLaunched)
	{
		CheckReadySides();
		LaunchCountdownTick();
	}
	SnapshotClientSquad();
	if (SquadSelect.bLaunched)
	{
		// The places are kept for the mission; the client's copy closes now, not when the walk to the
		// Skyranger is over.
		bSquadSelectShared = false;
		bHostSquadReady = false;
		SendSquadSelect(false, true);
		Say("Session: the squad is launched; " $ OtherName() $ " commands " $ PresetClientUnitIDs.Length $ " of its soldiers: " $ UnitNames(PresetClientUnitIDs));
		return;
	}
	if (SquadSelect.m_kSlotList == none)
	{
		return;
	}
	DropDoubleSquadPick(SquadSelect);
	if (!class'XComCoop_Config'.default.bHostLocksClientSquadSlots || !TogetherOffered())
	{
		// The other player is gone: every place is the host's to fill, and shown so.
		if (bSquadSlotsLocked)
		{
			bSquadSlotsLocked = false;
			RedrawSquadSelect(SquadSelect);
		}
		return;
	}
	bSquadSlotsLocked = true;
	for (i = 0; i < SquadSelect.m_kSlotList.ItemCount; i++)
	{
		ListItem = UISquadSelect_ListItem(SquadSelect.m_kSlotList.GetItem(i));
		if (ListItem == none || !ListItem.bIsInited || ListItem.bDisabled || ListItem.bDisabledDismiss)
		{
			continue;
		}
		if (ClientSquadSlots.Find(ListItem.SlotIndex) != INDEX_NONE)
		{
			ListItem.UpdateData(ListItem.SlotIndex, true, true, true);
		}
	}
	// A place with a bonded soldier just left the screen without its headquarters (KeepSquadSelectHQ).
	KeepSquadSelectHQ(SquadSelect);
}

/// Host: the game's squad select asks whether a soldier's bondmate is in the squad (the bond icon on a
/// place: UISquadSelect_ListItem.UpdateData, UISquadSelect.IsUnitOnSquad) by taking the headquarters
/// from the change it keeps ready, also when there is none; the screen is then left without its
/// headquarters. The game's own redraw happens to put it back right after (UpdateNavHelp:
/// ShowRecoveryBoostButton). This mod's redraw of the client's places (SquadSelectTick) did not. From
/// then on the game counted no soldier in the squad (NOT ENOUGH SOLDIERS, no launch) and every change
/// of a place failed: on 06.12.2026, after the campaign's first bond, a retaliation and a guerrilla op
/// could not be launched (the log: "ModifyStateObject called with a specified ObjectID of '0'", from
/// UISquadSelect.CreatePendingStates). Put back here, as the game's redraw does.
static function KeepSquadSelectHQ(UISquadSelect SquadSelect)
{
	if (SquadSelect != none && SquadSelect.UpdateState == none && SquadSelect.XComHQ == none)
	{
		SquadSelect.XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	}
}

/// Host (SquadSelectTick): both players picked the same soldier at the same moment, each for a place
/// of their own: the host's own list of soldiers did not know of the client's pick yet. The host's
/// place keeps the soldier, and the client's is emptied, the way the screen itself empties a place.
function DropDoubleSquadPick(UISquadSelect SquadSelect)
{
	local XComGameState_HeadquartersXCom XComHQ;
	local int i, j, Slot, UnitID;

	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	if (XComHQ == none || SquadSelect.UpdateState != none)
	{
		return;
	}
	for (i = 0; i < ClientSquadSlots.Length; i++)
	{
		Slot = ClientSquadSlots[i];
		UnitID = Slot < XComHQ.Squad.Length ? XComHQ.Squad[Slot].ObjectID : 0;
		if (UnitID == 0)
		{
			continue;
		}
		for (j = 0; j < XComHQ.Squad.Length; j++)
		{
			if (j != Slot && XComHQ.Squad[j].ObjectID == UnitID && ClientSquadSlots.Find(j) == INDEX_NONE)
			{
				Say("Session: soldier " $ UnitID $ " was picked for two places at once (" $ j $ " here, " $ Slot $ " by " $ OtherName()
					$ "); it stays in this player's place");
				KeepSquadSelectHQ(SquadSelect);
				SquadSelect.CreatePendingStates();
				SquadSelect.XComHQ.Squad[Slot].ObjectID = 0;
				SquadSelect.StoreGameStateChanges();
				RedrawSquadSelect(SquadSelect);
				return;
			}
		}
	}
}

/// Both: the panel on squad select, once the screen is up. Looked up by name; the session keeps no
/// reference to it (CLAUDE.md).
function EnsureSquadSelectPanel(UISquadSelect SquadSelect)
{
	local XComCoop_UISquadSelectPanel Panel;

	if (SquadSelect == none || SquadSelect.GetChildByName(class'XComCoop_UISquadSelectPanel'.const.PANEL_NAME, false) != none)
	{
		return;
	}
	Panel = SquadSelect.Spawn(class'XComCoop_UISquadSelectPanel', SquadSelect);
	Panel.InitSquadSelectPanel();
}

/// Both (XComCoop_UISquadSelectPanel): the lines at the top of squad select while it is shared.
/// False = nothing to show.
function bool SquadSelectPanelInfo(out string Status)
{
	local XComGameState_HeadquartersXCom XComHQ;
	local array<int> Theirs;
	local string Names;
	local int i, Slot;

	Status = "";
	if (!bSquadSelectShared || !IsActive())
	{
		return false;
	}
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	for (i = 0; XComHQ != none && i < ClientSquadSlots.Length; i++)
	{
		Slot = ClientSquadSlots[i];
		if (Slot < XComHQ.Squad.Length && XComHQ.Squad[Slot].ObjectID != 0)
		{
			Theirs.AddItem(XComHQ.Squad[Slot].ObjectID);
		}
	}
	Names = Theirs.Length > 0 ? ShortUnitNames(Theirs) : strSquadSelectNobody;
	if (SharedSquadCount > 1)
	{
		Status = Repl(Repl(strSquadSelectSquadOf, "%N", string(SharedSquadIndex + 1)), "%COUNT", string(SharedSquadCount));
	}
	if (bIsHost)
	{
		if (ClientSquadSlots.Length == 0)
		{
			Status $= Repl(strSquadSelectPanelSecondSquadHost, "%PLAYER", OtherName());
		}
		else if (bSharedWholeSquads)
		{
			Status $= Repl(Repl(strSquadSelectPanelHostAll, "%PLAYER", OtherName()), "%NAMES", Names);
		}
		else
		{
			Status $= Repl(Repl(strSquadSelectPanelHost, "%PLAYER", OtherName()), "%NAMES", Names);
		}
		if (ClientSquadSlots.Length > 0)
		{
			Status $= "<br>" $ ReadyLine(bHostSquadReady, bClientSquadReady);
			if (HostLaunchGateActive() && !bHostSquadReady && !bClientSquadReady)
			{
				Status $= "  " $ (IsNextSquadStep(OpenSquadSelect()) ? strSquadHostNextIsReady : strSquadHostLaunchIsReady);
			}
			Status $= CountdownText(IsNextSquadStep(OpenSquadSelect()));
		}
	}
	else
	{
		if (ClientSquadSlots.Length == 0)
		{
			Status $= Repl(strSquadSelectPanelSecondSquadClient, "%PLAYER", OtherName());
		}
		else if (bSharedWholeSquads)
		{
			Status $= Repl(Repl(strSquadSelectPanelClientAll, "%PLAYER", OtherName()), "%NAMES", Names);
		}
		else if (SharedSquadIndex < SharedSquadCount - 1)
		{
			Status $= Repl(Repl(strSquadSelectPanelClientNext, "%PLAYER", OtherName()), "%NAMES", Names);
		}
		else
		{
			Status $= Repl(Repl(strSquadSelectPanelClientBoth, "%PLAYER", OtherName()), "%NAMES", Names);
		}
		if (ClientSquadSlots.Length > 0)
		{
			Status $= "<br>" $ ReadyLine(bClientSquadReady, bHostSquadReady);
			Status $= CountdownText(SharedSquadIndex < SharedSquadCount - 1);
		}
	}
	return true;
}

/// Both (XComCoop_UISquadSelectPanel, a few times a second): the name over a place in the line-up while
/// squad select is shared, so both see whose place it is, also when it is empty: the host's name in one
/// colour and the client's in another, the same on both screens. Over a soldier the other player has open
/// (equipping it, the soft lock's OtherLockID), that player's name says so. "" = no name there.
function string SquadPlaceTag(int SlotIndex)
{
	local XComGameState_HeadquartersXCom XComHQ;
	local string PlayerName;
	local int UnitID;
	local bool bClientsPlace, bMine;

	if (!bSquadSelectShared || !class'XComCoop_Config'.default.bSquadPlaceNames || !IsActive())
	{
		return "";
	}
	bClientsPlace = ClientSquadSlots.Find(SlotIndex) != INDEX_NONE;
	bMine = bClientsPlace != bIsHost;
	PlayerName = bMine ? class'XComCoop_Util'.static.DisplayName(class'XComCoop_Util'.static.GetMyName()) : OtherName();
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	UnitID = (XComHQ != none && SlotIndex < XComHQ.Squad.Length) ? XComHQ.Squad[SlotIndex].ObjectID : 0;
	if (!bMine && UnitID != 0 && UnitID == OtherLockID)
	{
		PlayerName = Repl(strSquadPlaceEditing, "%PLAYER", PlayerName);
	}
	return class'UIUtilities_Text'.static.GetColoredText(PlayerName, bClientsPlace ? eUIState_Warning : eUIState_Normal);
}

/// Both (SquadSelectPanelInfo, a few times a second): "Launching in 2..." while the countdown runs, with
/// a sound for each second.
function string CountdownText(bool bNext)
{
	local XComPresentationLayerBase Pres;
	local int Seconds;

	if (LaunchCountdownEnd <= 0)
	{
		return "";
	}
	Seconds = Max(1, int(LaunchCountdownEnd - class'XComCoop_Util'.static.Now() + 0.999));
	if (Seconds != LaunchCountdownShown)
	{
		LaunchCountdownShown = Seconds;
		Pres = class'XComCoop_Util'.static.GetPres();
		if (Pres != none)
		{
			Pres.PlayUISound(eSUISound_MenuSelect);
		}
	}
	return "     " $ class'UIUtilities_Text'.static.GetColoredText(Repl(bNext ? strSquadNextIn : strSquadLaunchIn, "%SECONDS", string(Seconds)), eUIState_Warning);
}

/// Both (SquadSelectPanelInfo): "You: READY   Echo: still choosing".
function string ReadyLine(bool bMine, bool bTheirs)
{
	local string Mine, Theirs;

	Mine = bMine ? class'UIUtilities_Text'.static.GetColoredText(strSquadReadyIs, eUIState_Good) : strSquadReadyNot;
	Theirs = bTheirs ? class'UIUtilities_Text'.static.GetColoredText(strSquadReadyIs, eUIState_Good) : strSquadReadyNot;
	return Repl(strSquadReadyYou, "%STATE", Mine) $ "     " $ Repl(Repl(strSquadReadyThem, "%PLAYER", OtherName()), "%STATE", Theirs);
}

/// Client (the copy of squad select, the Armory behind it): is this place in the squad this player's
/// to fill?
function bool IsMySquadSlot(int SquadIndex)
{
	return !bIsHost && bSquadSelectShared && ClientSquadSlots.Find(SquadIndex) != INDEX_NONE;
}

/// Client: the host's squad select opened for both players, or closed again.
function HandleSquadSelect(array<byte> RawParams)
{
	local XComPresentationLayerBase Pres;
	local XComCoop_UISquadSelect Copy;
	local array<int> Slots;
	local int MissionID, HostIndex, NewIndex, Count;
	local bool bOpen, bLaunched, bWhole, bSquadChanged;

	if (bIsHost || RawParams.Length == 0)
	{
		return;
	}
	bOpen = class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	bLaunched = RawParams.Length > 0 && class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	if (RawParams.Length > 0)
	{
		MissionID = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	}
	if (RawParams.Length > 0)
	{
		HostIndex = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	}
	ReadSquadParams(RawParams, Slots);
	Count = 1;
	if (RawParams.Length > 0)
	{
		NewIndex = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	}
	if (RawParams.Length > 0)
	{
		Count = Max(1, class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams));
	}
	bWhole = RawParams.Length > 0 && class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	if (!bOpen)
	{
		Say("Session: " $ OtherName() $ "'s squad select closed (" $ (bLaunched ? "the squad is launched" : "no launch") $ ")");
		CloseSquadSelectCopy(bLaunched);
		return;
	}
	// The host went on to another squad of the same squad select.
	bSquadChanged = bSquadSelectShared && SharedSquadMissionID == MissionID && NewIndex != SharedSquadIndex;
	bSquadSelectShared = true;
	bSharedSquadAsked = false;
	SharedSquadMissionID = MissionID;
	SquadSelectHostIndex = HostIndex;
	ClientSquadSlots = Slots;
	SharedSquadIndex = NewIndex;
	SharedSquadCount = Count;
	bSharedWholeSquads = bWhole;
	bClientSquadReady = false;
	bHostSquadReady = false;
	LaunchCountdownEnd = 0;
	RefreshCopyReadyButton();
	if (bSquadChanged)
	{
		Say("Session: " $ OtherName() $ "'s squad select is at squad " $ (NewIndex + 1) $ " of " $ Count $ "; this player fills "
			$ Slots.Length $ " places");
		if (Slots.Length > 0)
		{
			ShowBanner(strSquadSelectTitle, Repl(Repl(strSquadSelectNewSquad, "%N", string(NewIndex + 1)), "%COUNT", string(Count)), eUIState_Good);
		}
		Pres = class'XComCoop_Util'.static.GetPres();
		Copy = (Pres != none && Pres.ScreenStack != none) ? XComCoop_UISquadSelect(Pres.ScreenStack.GetFirstInstanceOf(class'XComCoop_UISquadSelect')) : none;
		if (Copy != none)
		{
			Copy.RefreshFromCampaign();
		}
		NotifyChanged();
		return;
	}
	bSquadSelectDismissed = false;
	bSquadSelectNoticeShown = false;
	Say("Session: " $ OtherName() $ " is choosing the squad for mission " $ MissionID $ " (" $ class'XComCoop_Requests'.static.PlaceName(MissionID)
		$ "); this player fills " $ Slots.Length $ " places; its campaign is at index " $ HostIndex $ ", here " $ SyncedIndex);
	TryOpenSquadSelectCopy();
	NotifyChanged();
}

/// Client (HandleSquadSelect, MirrorGuard, CoopSquad): opens the copy of the host's squad select once
/// the host's update with that squad is here and this game stands free: on the Avenger's overview or
/// on the Geoscape, the two places the game itself opens squad select from. Anywhere else (the Armory,
/// a room) the player gets a notice and the copy opens when they are back.
/// Client (MirrorGuard): while the host's squad select is shared and this player's side of it is not on
/// screen (closed by the player, or this player is in a room), a button at the top of the Avenger's HUD
/// opens it (wished for on 06.12.2026). Looked up by name; the session keeps no reference to it.
function UpdateJoinSquadButton()
{
	local XComHQPresentationLayer HQPres;
	local UIButton Button;
	local bool bWanted;

	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres == none || HQPres.m_kAvengerHUD == none || HQPres.ScreenStack == none)
	{
		return;
	}
	bWanted = !bIsHost && bSquadSelectShared && class'XComCoop_Config'.default.bJoinSquadButton && SessionState == eCoopState_InCampaign
		&& bMirrorReady && !bLocalMission && class'XComCoop_Util'.static.IsConnected()
		&& HQPres.ScreenStack.GetFirstInstanceOf(class'UISquadSelect') == none;
	Button = UIButton(HQPres.m_kAvengerHUD.GetChildByName(JOIN_SQUAD_BUTTON_NAME, false));
	if (!bWanted)
	{
		if (Button != none && Button.bIsVisible)
		{
			Button.Hide();
		}
		return;
	}
	if (Button == none)
	{
		if (!HQPres.m_kAvengerHUD.bIsInited)
		{
			return;
		}
		Button = HQPres.m_kAvengerHUD.Spawn(class'UIButton', HQPres.m_kAvengerHUD);
		Button.InitButton(JOIN_SQUAD_BUTTON_NAME, Repl(strSquadSelectJoin, "%PLAYER", OtherName()), OnJoinSquadClicked);
		Button.AnchorTopCenter();
		Button.SetPosition(-JOIN_SQUAD_BUTTON_WIDTH / 2, JOIN_SQUAD_BUTTON_Y);
		Button.SetWidth(JOIN_SQUAD_BUTTON_WIDTH);
		Button.DisableNavigation();
		return;
	}
	if (!Button.bIsVisible)
	{
		Button.SetText(Repl(strSquadSelectJoin, "%PLAYER", OtherName()));
		Button.Show();
	}
}

/// Client (the button at the top): to the Avenger's overview, and this player's side of squad select there.
function OnJoinSquadClicked(UIButton Button)
{
	local XComHQPresentationLayer HQPres;

	if (bIsHost || !bSquadSelectShared)
	{
		return;
	}
	Say("Session: joining " $ OtherName() $ "'s squad select (the button at the top)");
	bSquadSelectDismissed = false;
	bSquadSelectNoticeShown = false;
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres != none && HQPres.ScreenStack != none && UIFacilityGrid(HQPres.ScreenStack.GetCurrentScreen()) == none
		&& UIStrategyMap(HQPres.ScreenStack.GetCurrentScreen()) == none)
	{
		// The copy opens on the overview or the Geoscape (TryOpenSquadSelectCopy); from a room the player is
		// taken there, as when the game's own squad select opens.
		HQPres.ClearUIToHUD();
	}
	TryOpenSquadSelectCopy();
	if (Button != none)
	{
		Button.Hide();
	}
}

function TryOpenSquadSelectCopy()
{
	local XComHQPresentationLayer HQPres;
	local XComGameState_HeadquartersXCom XComHQ;
	local UIScreen Top;

	if (bIsHost || !bSquadSelectShared || bSquadSelectDismissed || !class'XComCoop_Config'.default.bSharedSquadSelect)
	{
		return;
	}
	if (SessionState != eCoopState_InCampaign || !bMirrorReady || bLocalMission || bMissionAsked || !IsStrategyRunning()
		|| !class'XComCoop_Util'.static.IsConnected())
	{
		return;
	}
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres == none || HQPres.ScreenStack == none || HQPres.ScreenStack.GetFirstInstanceOf(class'UISquadSelect') != none)
	{
		return;
	}
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	if (SyncedIndex < SquadSelectHostIndex || XComHQ == none || SharedSquadMissionID == 0 || XComHQ.MissionRef.ObjectID != SharedSquadMissionID)
	{
		// The host's update with the mission and the squad it filled in has not come yet.
		return;
	}
	Top = HQPres.ScreenStack.GetCurrentScreen();
	if (UIFacilityGrid(Top) == none && UIStrategyMap(Top) == none)
	{
		if (!bSquadSelectNoticeShown)
		{
			bSquadSelectNoticeShown = true;
			ShowBanner(strSquadSelectTitle, Repl(strSquadSelectWaiting, "%PLAYER", OtherName()), eUIState_Good);
		}
		return;
	}
	Say("Session: opening this player's side of " $ OtherName() $ "'s squad select");
	HQPres.ScreenStack.Push(HQPres.Spawn(class'XComCoop_UISquadSelect', HQPres));
}

/// Client: the copy of squad select goes: the host launched, backed out or chose to go alone, or the
/// session cannot go on. Its soldier screens go with it (XComCoop_UISquadSelect.CloseForHost).
function CloseSquadSelectCopy(bool bLaunched)
{
	local XComPresentationLayerBase Pres;
	local XComCoop_UISquadSelect Copy;
	local bool bWasShared;

	if (bIsHost)
	{
		return;
	}
	bWasShared = bSquadSelectShared;
	bSquadSelectShared = false;
	SharedSquadMissionID = 0;
	ClientSquadSlots.Length = 0;
	bClientSquadReady = false;
	bSquadSelectDismissed = false;
	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres != none && Pres.ScreenStack != none)
	{
		Copy = XComCoop_UISquadSelect(Pres.ScreenStack.GetFirstInstanceOf(class'XComCoop_UISquadSelect'));
		if (Copy != none && bLaunched && class'XComCoop_Config'.default.bClientWalksToSkyranger)
		{
			Copy.CloseForLaunch();
		}
		else if (Copy != none)
		{
			Copy.CloseForHost();
		}
	}
	if (bWasShared)
	{
		ShowBanner(strSquadSelectTitle, Repl(bLaunched ? strSquadSelectLaunched : strSquadSelectClosed, "%PLAYER", OtherName()),
			bLaunched ? eUIState_Good : eUIState_Normal);
	}
	NotifyChanged();
}

/// Client (XComCoop_UISquadSelect): its player closed the copy while the host's squad select is still
/// open. It stays closed until asked for (the CO-OP screen's button, or CoopSquad).
function OnSquadSelectCopyClosed()
{
	if (bIsHost || !bSquadSelectShared)
	{
		return;
	}
	bSquadSelectDismissed = true;
	if (bClientSquadReady)
	{
		ToggleSquadReady();
	}
	ShowBanner(strSquadSelectTitle, Repl(strSquadSelectReopen, "%PLAYER", OtherName()), eUIState_Normal);
	NotifyChanged();
}

/// Client (the CO-OP screen's button, console: CoopSquad): the copy of the host's squad select again,
/// after its player closed it.
function ReopenSquadSelect()
{
	if (bIsHost || !bSquadSelectShared)
	{
		Say("Session: squad select opens here when " $ OtherName() $ " chooses the squad for a mission for both players");
		return;
	}
	bSquadSelectDismissed = false;
	bSquadSelectNoticeShown = false;
	TryOpenSquadSelectCopy();
}

/// Client (the READY button on the copy): done choosing, or not after all. The host sees it on its
/// squad select and launches when it wants; nothing waits for this.
function ToggleSquadReady()
{
	local array<byte> Params;

	if (bIsHost || !bSquadSelectShared || !class'XComCoop_Util'.static.IsConnected())
	{
		return;
	}
	bClientSquadReady = !bClientSquadReady;
	if (!bClientSquadReady)
	{
		LaunchCountdownEnd = 0;
	}
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(bClientSquadReady, Params);
	SendCommand(CMD_SQUAD_READY, Params);
	Say("Session: " $ (bClientSquadReady ? "READY: told " $ OtherName() $ " that this player's side of the squad is done" : "not ready after all"));
	NotifyChanged();
}

/// Host: the client pressed READY on its copy of squad select, or took it back.
function HandleSquadReady(array<byte> RawParams)
{
	local bool bReady;

	if (!bIsHost || RawParams.Length == 0)
	{
		return;
	}
	bReady = class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams) && bSquadSelectShared;
	if (bReady == bClientSquadReady)
	{
		return;
	}
	bClientSquadReady = bReady;
	Say("Session: " $ OtherName() $ (bReady ? " is ready with its side of the squad" : " is choosing again"));
	if (bReady)
	{
		ClientReadySignature = SquadSideSignature(true);
		ShowBanner(strSquadSelectTitle, Repl(strSquadSelectOtherReady, "%PLAYER", OtherName()), eUIState_Good);
		if (bHostSquadReady && HostLaunchGateActive())
		{
			StartLaunchCountdown();
			SendHostSquadReady();
		}
	}
	else if (LaunchCountdownEnd > 0)
	{
		CancelLaunchCountdown();
		SendHostSquadReady();
	}
	NotifyChanged();
}

/// Host (DoRequest): the client's request changed the squad or one of its soldiers while squad select
/// is up here. The screen draws from its own copy of the campaign, read when it last had a reason to;
/// it reads again now if it is on top, or when it is next.
function RefreshSquadSelectAfterRequest(const out CoopRequest Request)
{
	local UISquadSelect SquadSelect;
	local array<int> Squad;

	SquadSelect = OpenSquadSelect();
	if (!bIsHost || SquadSelect == none)
	{
		return;
	}
	ReadSquad(Squad);
	if (Request.Kind != 'SquadSlot' && !class'XComCoop_Requests'.static.InvolvesSoldiers(Request, Squad))
	{
		return;
	}
	RedrawSquadSelect(SquadSelect);
}

/// Host: the game's squad select draws every place again from the campaign as it is now: at once if
/// it is the screen on top, otherwise when it next is (it redraws what is marked when it gets the
/// focus back, UISquadSelect.OnReceiveFocus).
function RedrawSquadSelect(UISquadSelect SquadSelect)
{
	local XComPresentationLayerBase Pres;

	if (SquadSelect == none || SquadSelect.bLaunched || SquadSelect.m_kSlotList == none)
	{
		return;
	}
	SquadSelect.m_kSlotList.MarkAllListItemsAsDirty();
	SquadSelect.bDirty = true;
	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres != none && Pres.ScreenStack != none && Pres.ScreenStack.GetCurrentScreen() == SquadSelect)
	{
		SquadSelect.UpdateData();
	}
}

// --- Every map change -----------------------------------------------------------------------------
//
// The session's timers run on an actor of the current map and end with it (XComCoop_Timers). Phase 5
// changes maps on its own: the transition map before a mission, the mission, the transition map again
// before the campaign comes back. A map nothing has set a timer on yet runs nothing of the mod until
// a message comes over the network. So a tick that outlives the maps (XComCoop_Interaction) looks for
// a new map, and sets going again what the old map's timers were doing.

/// Both: adds the tick that outlives maps to the game's viewport, once per game.
function EnsureInteraction()
{
	local GameViewportClient Viewport;

	if (bInteractionAdded)
	{
		return;
	}
	Viewport = class'Engine'.static.GetEngine().GameViewport;
	if (Viewport == none)
	{
		return;
	}
	if (Viewport.InsertInteraction(new(Viewport) class'XComCoop_Interaction') != -1)
	{
		bInteractionAdded = true;
		`log("Session: the tick that outlives maps is in place",, 'XComCoop');
	}
}

/// Both (XComCoop_Interaction, every frame on every map): notices a new map. A new map's clock starts
/// again; a map that lived shorter than the one before is told by its name, looked at every
/// MapCheckSeconds. While a session is on, it also makes sure the map has the actor that runs the
/// session's timers.
function GlobalTick(float DeltaTime)
{
	local WorldInfo WI;
	local GameEngine Eng;
	local bool bChanged;

	WI = class'WorldInfo'.static.GetWorldInfo();
	if (WI == none)
	{
		return;
	}
	if (bIsHost && bTacticalHosting)
	{
		// The host's game is about to leave its mission's map some other way than by ending the
		// mission: EXIT GAME in the pause menu, a save loaded, the mission restarted. The engine
		// travels at the end of this frame (the viewport, and so this tick, comes before that).
		Eng = GameEngine(class'Engine'.static.GetEngine());
		if (Eng != none && Eng.TravelURL != "")
		{
			CloseMissionForTravel(Eng.TravelURL);
		}
	}
	if (bOwnTransition)
	{
		WatchOwnTransition(DeltaTime);
	}
	if (!bIsHost && bWatchingTactical)
	{
		// Where an update's time goes (HandleWatchUpdate).
		if (bReceivingMirror)
		{
			WatchIncomingUpdate();
		}
		WatchTickMs = DayMs();
	}
	bChanged = WI.RealTimeSeconds < GlobalLastNow;
	GlobalLastNow = WI.RealTimeSeconds;
	GlobalCheckTime += DeltaTime;
	if (bChanged || GlobalCheckTime >= class'XComCoop_Config'.default.MapCheckSeconds)
	{
		GlobalCheckTime = 0;
		if (WI.GetMapName() != GlobalMapName)
		{
			bChanged = GlobalMapName != "";
			GlobalMapName = WI.GetMapName();
		}
		if (IsActive())
		{
			class'XComCoop_Timers'.static.Find(true);
		}
	}
	if (bChanged)
	{
		OnMapChanged();
	}
}

/// Host (GlobalTick): this game leaves the mission's map while the other player is connected to it.
/// On 03.12.2026 the host pressed EXIT GAME in a mission played together, and the game crashed on
/// the way to the main menu: none of the mission's maps could be cleaned up ("World ... not cleaned
/// up by garbage collection"). A save loaded from the same mission a little later, after the other
/// player had gone, did not crash; what differed was the open connection. So no connection is open
/// when a map is left, as at the start and at the end of a mission (OnMissionStart,
/// EndMissionServer). The state is the one after a mission: on the Avenger this game listens again
/// by itself (a save loaded: OnLoadedToStrategy), and in a mission it does when a turn begins
/// (a tactical save, or the mission restarted: StartMissionServer).
function CloseMissionForTravel(string URL)
{
	Say("Session: this game leaves the mission's map (" $ URL $ ") while listening for " $ OtherName() $ "; the connection closes first");
	// The state first, so the closed callback that Disconnect sets off leaves it at that.
	bTacticalHosting = false;
	StopMirroring();
	bHosting = false;
	bClientLoading = true;
	bClientArrivedInMission = false;
	OrderQueue.Length = 0;
	ClearTurnVotes();
	SetState(eCoopState_HostAway);
	`XCOMNETMANAGER.Disconnect();
}

/// Both: the game is on another map than at the last look. The timers of the old map are gone; the
/// ones the session's state needs are set again. Each is only set if it is not running, and each
/// checks the state itself when it fires.
function OnMapChanged()
{
	// The host's hold of a mission's drop belongs to the map it was on.
	ClearDropHold();
	if (!IsActive())
	{
		return;
	}
	`log("Session: on a new map (" $ GlobalMapName $ "), state " $ StateName(),, 'XComCoop');
	if (bNetDelegatesAdded)
	{
		EnsureHeartbeat();
	}
	if (bIsHost)
	{
		if (SessionState == eCoopState_HostAway && bHostInMission && !bHosting && class'XComCoop_Config'.default.bHostListensOnArrival
			&& class'XComCoop_Util'.static.IsInStrategy() && !class'XComCoop_Timers'.static.IsScheduled(nameof(ListenWhenAvengerRuns), self))
		{
			class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.MirrorGuardSeconds, true, nameof(ListenWhenAvengerRuns), self);
		}
		return;
	}
	if (SessionState == eCoopState_HostAway && class'XComCoop_Config'.default.bClientRejoinsByItself
		&& !class'XComCoop_Timers'.static.IsScheduled(nameof(AutoRejoin), self))
	{
		StartAutoRejoin();
	}
	if (bEnterCampaignPending && SessionState == eCoopState_LoadingCampaign && !class'XComCoop_Timers'.static.IsScheduled(nameof(EnterCampaign), self))
	{
		// The campaign arrived on the map before, and the timer that loads it went with that map.
		Say("Session: the campaign arrived before the map changed; loading it from here");
		class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.CampaignLoadDelaySeconds, false, nameof(EnterCampaign), self);
	}
}

/// Client (HandleCampaignCommand): the host's campaign is about to arrive while this game still stands
/// in the mission it watched. A mission's history arriving on the Avenger crashed the game
/// (02.12.2026, OpenWatchMap), and the other way round nothing of a mission should be running either
/// when its history is swapped for the campaign's. So this game leaves for the transition map first,
/// where no battle runs; the campaign arrives there over the next frames (the map changes at the
/// start of the next one), and the Avenger loads from there (EnterCampaign).
function LeaveMissionForCampaign()
{
	local PlayerController PC;
	local string MapName;

	MapName = `MAPS.GetTransitionMap();
	PC = class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController();
	if (MapName == "" || PC == none || IsOnTransitionMap())
	{
		return;
	}
	Say("Session: leaving the mission for the transition map; the campaign arrives there: open " $ MapName $ WATCH_GAME_OPTION);
	NoteOwnTransition();
	PC.ConsoleCommand("open " $ MapName $ WATCH_GAME_OPTION);
}

/// The game's transition map (the dropship between the Avenger and a mission), where this mod waits
/// for a history to arrive. It has no HUD and no pause menu, so nothing may be left waiting there
/// for good.
static function bool IsOnTransitionMap()
{
	local WorldInfo WI;
	local string MapName;

	WI = class'WorldInfo'.static.GetWorldInfo();
	MapName = `MAPS.GetTransitionMap();
	return WI != none && MapName != "" && (WI.GetMapName(true) ~= MapName || WI.GetMapName(false) ~= MapName);
}

/// Client: the session ended (or cannot go on) while this game waits on the transition map. Back to the
/// main menu, as the game's own "disconnect" does; the co-op screen there says why (Problems).
function LeaveTransitionMap()
{
	local PlayerController PC;

	if (!IsOnTransitionMap())
	{
		return;
	}
	PC = class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController();
	if (PC != none)
	{
		Say("Session: nothing more to wait for on the transition map; back to the main menu");
		// Once: the map is left with this, and WatchOwnTransition must not ask again every frame.
		bOwnTransition = false;
		bOwnTransitionSeen = false;
		PC.ConsoleCommand("disconnect");
	}
}

// --- Phase 4: missions alone ---------------------------------------------------------------------
//
// DESIGN.md, chapter 4: either player can lead a mission alone, on their own PC. Time stands
// still meanwhile, the soldiers on the mission are locked, and the other player can go on using
// the Avenger. The results are added to the campaign, not written over it.
//
// The host's mission: the connection closes as in phase 2. What the client does meanwhile stays
// on its PC as requests (KeepQueuedChanges). When it joins again they go first
// (FlushQueuedRequests), the host does them on its campaign with the mission's results, and then
// the campaign goes out (HandleQueueDone).
//
// The client's mission: choosing a mission asks the host (AskForMission). If the host agrees, the
// client's campaign is its own from that history index on: squad select, the Skyranger's flight
// (time runs on the client), the mission and the after action report happen on the client, and
// the host's time stands still. Back on the Avenger the client saves, joins again and sends its
// whole campaign. The host takes it over (AdoptClientCampaign) and does again, as requests, what
// it did itself since the client split off (BuildHostReplay). Then the client joins once more and
// gets that campaign. An object made meanwhile on one side has an ID that means another object on
// the other, so an action on it cannot be carried over (XComCoop_Requests.ReferencesNewObjects).

/// The soldiers in XComHQ.Squad: the mission being launched.
static function ReadSquad(out array<int> Squad)
{
	local XComGameState_HeadquartersXCom XComHQ;
	local int i;

	Squad.Length = 0;
	XComHQ = XComGameState_HeadquartersXCom(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_HeadquartersXCom', true));
	if (XComHQ == none)
	{
		return;
	}
	for (i = 0; i < XComHQ.Squad.Length; i++)
	{
		if (XComHQ.Squad[i].ObjectID != 0)
		{
			Squad.AddItem(XComHQ.Squad[i].ObjectID);
		}
	}
}

static function WriteSquad(const out array<int> Squad, out array<byte> Params)
{
	local int i;

	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Squad.Length, Params);
	for (i = 0; i < Squad.Length; i++)
	{
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Squad[i], Params);
	}
}

static function ReadSquadParams(out array<byte> Params, out array<int> Squad)
{
	local int Count, i;

	Squad.Length = 0;
	if (Params.Length == 0)
	{
		return;
	}
	Count = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Params);
	for (i = 0; i < Count && Params.Length > 0; i++)
	{
		Squad.AddItem(class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Params));
	}
}

/// A banner, bottom left, like the game's own notices.
function ShowBanner(string Title, string Text, EUIState State)
{
	local XComPresentationLayerBase Pres;

	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres == none || Pres.m_kEventNotices == none)
	{
		return;
	}
	Pres.NotifyBanner(Title, class'UIUtilities_Image'.const.EventQueue_Resistance, Text, "", State);
}

/// A line of text at the top of the Avenger HUD, like the watch banner; Text "" removes it. The
/// line belongs to the HUD and is looked up by name; the session keeps no reference to it.
function SetHudLine(name LineName, int Y, string Text, EUIState State)
{
	local XComHQPresentationLayer HQPres;
	local UIText Line;
	local string Html;

	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres == none || HQPres.m_kAvengerHUD == none)
	{
		return;
	}
	Line = UIText(HQPres.m_kAvengerHUD.GetChildByName(LineName, false));
	if (Text == "")
	{
		if (Line != none)
		{
			Line.Remove();
		}
		return;
	}
	Html = class'UIUtilities_Text'.static.AlignCenter(class'UIUtilities_Text'.static.GetColoredText(Text, State));
	if (Line == none)
	{
		Line = HQPres.m_kAvengerHUD.Spawn(class'UIText', HQPres.m_kAvengerHUD);
		Line.InitText(LineName);
		Line.AnchorTopCenter();
		Line.SetWidth(WATCH_BANNER_WIDTH);
		Line.SetPosition(-WATCH_BANNER_WIDTH / 2, Y);
		Line.SetHtmlText(Html);
	}
	else if (Line.HtmlText != Html)
	{
		Line.SetHtmlText(Html);
	}
}

/// Both: a line while this player has open a soldier who is on the other player's mission (such a
/// soldier is locked). Client while the host is away; host while the client leads a mission.
function UpdateSoldierLine()
{
	local string Text;
	local int OpenID;

	if (MissionSquad.Length > 0)
	{
		OpenID = class'XComCoop_Requests'.static.OpenSoldierID();
	}
	if (OpenID != 0 && MissionSquad.Find(OpenID) != INDEX_NONE)
	{
		Text = Repl(Repl(bIsHost ? strMissionSoldierHost : strMissionSoldierClient, "%PLAYER", OtherName()),
			"%SOLDIER", class'XComCoop_Requests'.static.UnitName(OpenID));
	}
	SetHudLine(SOLDIER_LINE_NAME, LOCK_BANNER_Y, Text, eUIState_Warning);
}

/// Both: the soldier is on the other player's mission now (X2EventListener_XComCoop shows it as
/// such in the soldier lists, as the game does for a covert action).
function bool IsOnOtherPlayersMission(int UnitID)
{
	if (MissionSquad.Length == 0 || MissionSquad.Find(UnitID) == INDEX_NONE)
	{
		return false;
	}
	if (bIsHost)
	{
		return bClientMission;
	}
	return SessionState == eCoopState_HostAway && bHostInMission;
}

/// The colour of that status: greyed, as for a soldier who cannot be picked.
static function int OnMissionUIState()
{
	local EUIState Greyed;

	Greyed = eUIState_Disabled;
	return Greyed;
}

/// Both: back to no mission of the client's.
function ResetMissionFlags()
{
	bClientMission = false;
	ClientMissionID = 0;
	ClientMissionBaseIndex = 0;
	MissionSquad.Length = 0;
	// Phase 5, step 4: and no mission of the client's waits to be started here for both.
	bTogetherPending = false;
	class'XComCoop_Timers'.static.Cancel(nameof(TogetherGoTimeout), self);
	class'XComCoop_Timers'.static.Cancel(nameof(MissionWatch), self);
	SetHudLine(MISSION_BANNER_NAME, WATCH_BANNER_Y, "", eUIState_Normal);
	SetHudLine(SOLDIER_LINE_NAME, LOCK_BANNER_Y, "", eUIState_Normal);
}

/// Host timer while the client leads a mission: the line at the top, and the one about a soldier
/// on the mission.
function MissionWatch()
{
	if (!bIsHost || !bClientMission)
	{
		ResetMissionFlags();
		return;
	}
	GuardHostGeoscape();
	SetHudLine(MISSION_BANNER_NAME, WATCH_BANNER_Y, Repl(strMissionBannerHost, "%PLAYER", OtherName()), eUIState_Warning);
	UpdateSoldierLine();
}

/// Host while the client leads a mission: time stands still here (ShouldFreezeGeoscape), and the
/// Geoscape moves no airship then (XGGeoscape.Tick). A flight the host's player starts (to a
/// place, to a mission, to make contact or build a relay) would leave the Geoscape in flight mode
/// until the client is back, and a scan would only show as running. The flight's game states are
/// undone, as on the client (ResetClientFlightUI), the scan goes back to normal time, and the
/// player gets a notice. BuildHostReplay leaves Geoscape actions out anyway.
function GuardHostGeoscape()
{
	local XComGameStateHistory History;
	local XComGameState GameState;
	local XComHQPresentationLayer HQPres;
	local XGGeoscape Geoscape;
	local CoopRequest Request;
	local int Index, Last, Cut;
	local bool bScanStopped;

	if (!bIsHost || !bClientMission || bAdoptingClientCampaign || SessionState == eCoopState_LoadingCampaign
		|| !class'XComCoop_Config'.default.bFreezeTimeDuringClientMission || !IsStrategyRunning())
	{
		return;
	}
	History = `XCOMHISTORY;
	Last = History.GetCurrentHistoryIndex();
	if (HostGeoscapeCheckedUntil > Last)
	{
		HostGeoscapeCheckedUntil = Last;
	}
	for (Index = Max(HostGeoscapeCheckedUntil, ClientMissionBaseIndex) + 1; Index <= Last; Index++)
	{
		GameState = History.GetGameStateFromHistory(Index);
		if (GameState != none && class'XComCoop_Requests'.static.Recognize(GameState, Index - 1, Request)
			&& class'XComCoop_Requests'.static.IsGeoscapeRequest(Request.Kind))
		{
			Cut = Index;
			break;
		}
	}
	HostGeoscapeCheckedUntil = Last;
	if (Cut > 0)
	{
		History.ObliterateGameStatesFromHistory(Last - Cut + 1);
		HostGeoscapeCheckedUntil = Cut - 1;
		Say("Session: undid our own " $ Request.Kind $ " " $ class'XComCoop_Requests'.static.Describe(Request)
			$ " (" $ (Last - Cut + 1) $ " game states from index " $ Cut $ "): time stands still while "
			$ OtherName() $ " leads a mission");
	}
	Geoscape = GetGeoscape();
	if (Geoscape != none && Geoscape.IsScanning())
	{
		Geoscape.RestoreNormalTimeFrame();
		bScanStopped = true;
		Say("Session: stopped our own scan: time stands still while " $ OtherName() $ " leads a mission");
	}
	if (Cut == 0 && !bScanStopped)
	{
		return;
	}
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres != none && HQPres.StrategyMap2D != none)
	{
		if (HQPres.StrategyMap2D.m_eUIState == eSMS_Flight)
		{
			HQPres.StrategyMap2D.SetUIState(eSMS_Default);
		}
		HQPres.StrategyMap2D.UpdateButtonHelp();
	}
	RefreshHostView();
	ShowBanner(strMissionTitle, Repl(strHostTimeStill, "%PLAYER", OtherName()), eUIState_Warning);
}

/// Client: the player chose a mission (UIMission's launch sets the Skyranger's destination, and
/// squad select opens next). Asks the host to lead it. Everything here is kept until the answer
/// (RollbackLocalChanges, MirrorGuard).
function AskForMission(int MissionID)
{
	local array<byte> Params;

	if (class'XComCoop_Config'.default.bClientMissionsShared && class'XComCoop_Config'.default.bSharedSquadSelect
		&& class'XComCoop_Config'.default.bHostListensDuringMission)
	{
		AskSharedSquadSelect(MissionID);
		return;
	}
	bMissionAsked = true;
	MissionAskedAt = class'XComCoop_Util'.static.Now();
	// The flight that follows on the client is not undone with the undo notice (ResetClientFlightUI).
	FlightRequestedAt = MissionAskedAt;
	// A flight or scan that waited for the host's Geoscape is off: the mission comes first (the host
	// drops it too, HandleMissionAsk).
	ForgetGeoscapeWait();
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(MissionID, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(SyncedIndex, Params);
	SendCommand(CMD_MISSION_ASK, Params);
	Say("Session: asked " $ OtherName() $ " to lead mission " $ MissionID $ " ("
		$ class'XComCoop_Requests'.static.PlaceName(MissionID) $ "), built on index " $ SyncedIndex);
	ShowBanner(strMissionTitle, Repl(strMissionAsking, "%PLAYER", OtherName()), eUIState_Normal);
	NotifyChanged();
}

// --- Phase 5: squad select for a mission the client chose -------------------------------------------
//
// Before 06.12.2026 the client chose the whole squad alone for a mission it had chosen itself, with time
// standing still on the host, and the host's game split the soldiers by their order when the mission
// started (steps 4 and 6). Now the squad is chosen together as for a mission the host chose: the client's
// game asks the host to open its squad select for that mission (CMD_SQUAD_OPEN_ASK), and its own squad
// select, with what choosing the mission changed in its game, gives way (AskSharedSquadSelect). The host's
// game goes to the Geoscape if it is not there and launches the mission as its mission popup does
// (UIMission.OnLaunchClicked: ConfirmSelection, which brings the Skyranger home and opens squad select),
// and that squad select is shared as usual, with the odd place the client's. At once when the host's
// player is free (on the Avenger's overview or the Geoscape, nothing open); otherwise a button at the top
// offers it, and it opens by itself when the player is back there. A mission in another region needs the
// Avenger there first, as in the game: refused with that reason.
//
// Read from the game's code; not yet seen running (built 06.12.2026).

/// Client (AskForMission): the player chose a mission.
function AskSharedSquadSelect(int MissionID)
{
	local array<byte> Params;

	if (bSharedSquadAsked)
	{
		return;
	}
	bSharedSquadAsked = true;
	MissionAskedAt = class'XComCoop_Util'.static.Now();
	// What this game's squad select does as it gives way is undone without the notice (ShowUndoNotice).
	LastUndoNotice = MissionAskedAt;
	FlightRequestedAt = MissionAskedAt;
	ForgetGeoscapeWait();
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(MissionID, Params);
	SendCommand(CMD_SQUAD_OPEN_ASK, Params);
	Say("Session: asked " $ OtherName() $ " to open squad select for mission " $ MissionID $ " ("
		$ class'XComCoop_Requests'.static.PlaceName(MissionID) $ ") for both players");
	ShowBanner(strSquadSelectTitle, Repl(Repl(strSquadOpenAsked, "%PLAYER", OtherName()), "%MISSION",
		class'XComCoop_Requests'.static.PlaceName(MissionID)), eUIState_Normal);
	// Not from inside the rollback that found the choice (RollbackLocalChanges).
	class'XComCoop_Timers'.static.Schedule(0.1, false, nameof(DropOwnMissionChoice), self);
	NotifyChanged();
}

/// Client (a timer from AskSharedSquadSelect): this game's own squad select, if it opened, and what choosing
/// the mission changed here go. The listener closes a squad select that opens later
/// (XComCoop_UISquadSelectListener).
function DropOwnMissionChoice()
{
	local XComPresentationLayerBase Pres;
	local UISquadSelect SquadSelect;

	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres != none && Pres.ScreenStack != none)
	{
		SquadSelect = UISquadSelect(Pres.ScreenStack.GetFirstInstanceOf(class'UISquadSelect'));
		if (SquadSelect != none && XComCoop_UISquadSelect(SquadSelect) == none && !SquadSelect.bLaunched && SquadSelect.bIsVisible)
		{
			SquadSelect.CloseScreen();
		}
	}
	LastUndoNotice = class'XComCoop_Util'.static.Now();
	ExaminedUntil = `XCOMHISTORY.GetCurrentHistoryIndex();
	RollbackLocalChanges(true);
	RefreshStrategyView(false);
	ResetClientFlightUI();
}

/// Client: the host's answer: squad select opens (at once, or when the host is free), or not.
function HandleSquadOpenAnswer(array<byte> RawParams)
{
	local name Reason;
	local bool bOk;

	if (bIsHost || RawParams.Length == 0)
	{
		return;
	}
	bOk = class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	Reason = name(class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams));
	if (Reason == 'None')
	{
		// string('') is "None" (CLAUDE.md).
		Reason = '';
	}
	Say("Session: " $ OtherName() $ " answered about squad select for this player's mission: " $ (bOk ? "it opens" : "no")
		$ (Reason != '' ? " (" $ Reason $ ")" : ""));
	if (!bOk)
	{
		bSharedSquadAsked = false;
		ShowBanner(strSquadSelectTitle, Repl(Repl(strSquadOpenRefused, "%REASON", class'XComCoop_Requests'.static.ReasonText(Reason)),
			"%PLAYER", OtherName()), eUIState_Bad);
	}
	else if (Reason == 'HostBusy')
	{
		ShowBanner(strSquadSelectTitle, Repl(strSquadOpenWaits, "%PLAYER", OtherName()), eUIState_Normal);
	}
	NotifyChanged();
}

/// Host: the client chose a mission on its Geoscape.
function HandleSquadOpenAsk(array<byte> RawParams)
{
	local int MissionID;
	local name Reason;

	if (!bIsHost || RawParams.Length == 0)
	{
		return;
	}
	MissionID = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	Reason = ClientMissionOpenBlocked(MissionID);
	Say("Session: " $ OtherName() $ " chose mission " $ MissionID $ " (" $ class'XComCoop_Requests'.static.PlaceName(MissionID)
		$ ") and asks for squad select for both: " $ (Reason == '' ? "yes" : "no, " $ Reason));
	if (Reason != '')
	{
		SendSquadOpenAnswer(false, Reason);
		return;
	}
	if (bGeoscapeRequestWaiting)
	{
		// The client forgot it when it chose the mission.
		ForgetGeoscapeWait();
	}
	StopBackgroundScan(OtherName() $ " chose a mission");
	ClientChosenMissionID = MissionID;
	ClientMissionMapSince = 0;
	if (HostFreeForSquadSelect())
	{
		SendSquadOpenAnswer(true, '');
		ShowBanner(strSquadSelectTitle, Repl(Repl(strSquadOpenHost, "%PLAYER", OtherName()), "%MISSION",
			class'XComCoop_Requests'.static.PlaceName(MissionID)), eUIState_Good);
		OpenClientsMission();
		return;
	}
	bClientChosenMissionWaits = true;
	SendSquadOpenAnswer(true, 'HostBusy');
	ShowBanner(strSquadSelectTitle, Repl(Repl(strSquadOpenHostWaits, "%PLAYER", OtherName()), "%MISSION",
		class'XComCoop_Requests'.static.PlaceName(MissionID)), eUIState_Good);
	UpdateClientMissionButton();
}

function SendSquadOpenAnswer(bool bOk, name Reason)
{
	local array<byte> Params;

	if (!class'XComCoop_Util'.static.IsConnected())
	{
		return;
	}
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(bOk, Params);
	// string('') is "None" (CLAUDE.md): "" when there is no reason.
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(Reason == '' ? "" : string(Reason), Params);
	SendCommand(CMD_SQUAD_OPEN_ANSWER, Params);
}

/// Host: why the client's mission cannot have its squad select here now, or ''.
function name ClientMissionOpenBlocked(int MissionID)
{
	local XComGameState_MissionSite Mission;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_Skyranger Skyranger;
	local XComHQPresentationLayer HQPres;

	if (!class'XComCoop_Config'.default.bClientMissionsShared || !class'XComCoop_Config'.default.bClientMayStartMissions)
	{
		return 'MissionHostOnly';
	}
	if (SessionState != eCoopState_InCampaign || bClientLoading || !IsStrategyRunning())
	{
		return 'HostNotReady';
	}
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	Mission = XComGameState_MissionSite(`XCOMHISTORY.GetGameStateForObjectID(MissionID));
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (XComHQ == none || HQPres == none || HQPres.ScreenStack == none)
	{
		return 'HostNotReady';
	}
	Skyranger = XComGameState_Skyranger(`XCOMHISTORY.GetGameStateForObjectID(XComHQ.SkyrangerRef.ObjectID));
	if (bClientMission || (Skyranger != none && Skyranger.SquadOnBoard) || HQPres.ScreenStack.IsInStack(class'UISquadSelect')
		|| (ClientChosenMissionID != 0 && ClientChosenMissionID != MissionID))
	{
		return 'MissionInProgress';
	}
	if (XComHQ.IsCurrentlyInFlight() || bBackgroundFlight)
	{
		return 'InFlight';
	}
	if (Mission == none || !Mission.Available)
	{
		return 'NotAvailable';
	}
	if (Mission.GetMissionSource() != none && Mission.GetMissionSource().bRequiresSkyrangerTravel && Mission.Region.ObjectID != 0
		&& Mission.Region != XComHQ.Region)
	{
		// As the game: the Avenger flies to the mission's region first (UIMission.OnLaunchClicked).
		return 'NotInRegion';
	}
	return '';
}

/// Host: is this player free for squad select to open: on the Avenger's overview or the Geoscape, nothing
/// else open, nothing flying?
function bool HostFreeForSquadSelect()
{
	local XComHQPresentationLayer HQPres;
	local XComGameState_HeadquartersXCom XComHQ;
	local UIScreen Top;

	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	if (HQPres == none || HQPres.ScreenStack == none || XComHQ == none || XComHQ.IsCurrentlyInFlight() || bBackgroundFlight)
	{
		return false;
	}
	Top = HQPres.ScreenStack.GetCurrentScreen();
	if (UIFacilityGrid(Top) == none && (UIStrategyMap(Top) == none || HQPres.StrategyMap2D == none || HQPres.StrategyMap2D.m_eUIState == eSMS_Flight))
	{
		return false;
	}
	return BackgroundScanBlocked() == "";
}

/// Host: to the Geoscape if this player is not there (as the CIC's button does), and the mission's launch
/// once the Geoscape stands ready (WaitForMapForClientsMission).
function OpenClientsMission()
{
	local XComHQPresentationLayer HQPres;

	bClientChosenMissionWaits = false;
	UpdateClientMissionButton();
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres == none || HQPres.ScreenStack == none || ClientChosenMissionID == 0)
	{
		return;
	}
	ClientMissionEnteringAt = class'XComCoop_Util'.static.Now();
	ClientMissionMapSince = 0;
	if (!HQPres.ScreenStack.IsInStack(class'UIStrategyMap'))
	{
		Say("Session: to the Geoscape for " $ OtherName() $ "'s mission");
		HQPres.ClearToFacilityMainMenu();
		if (HQPres.m_kFacilityGrid != none)
		{
			HQPres.m_kFacilityGrid.Hide();
		}
		HQPres.UIEnterStrategyMap(true);
	}
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.ClientMissionOpenCheckSeconds, true,
		nameof(WaitForMapForClientsMission), self);
}

/// Host (timer): the Geoscape has stood ready for ClientMissionOpenSettleSeconds (its own popups on entry
/// come first): the mission's launch. After ClientMissionOpenMaxSeconds it gives up and says so.
function WaitForMapForClientsMission()
{
	local XComHQPresentationLayer HQPres;
	local float Time;

	if (ClientChosenMissionID == 0 || SessionState != eCoopState_InCampaign)
	{
		class'XComCoop_Timers'.static.Cancel(nameof(WaitForMapForClientsMission), self);
		return;
	}
	Time = class'XComCoop_Util'.static.Now();
	if (Time - ClientMissionEnteringAt > class'XComCoop_Config'.default.ClientMissionOpenMaxSeconds || Time < ClientMissionEnteringAt)
	{
		class'XComCoop_Timers'.static.Cancel(nameof(WaitForMapForClientsMission), self);
		Say("Session: the Geoscape never stood ready for " $ OtherName() $ "'s mission; given up");
		ShowBanner(strSquadSelectTitle, Repl(strSquadOpenGaveUp, "%PLAYER", OtherName()), eUIState_Warning);
		SendSquadOpenAnswer(false, 'HostBusy');
		ClientChosenMissionID = 0;
		return;
	}
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres == none || HQPres.StrategyMap2D == none || HQPres.ScreenStack == none
		|| HQPres.ScreenStack.GetCurrentScreen() != HQPres.StrategyMap2D || HQPres.StrategyMap2D.m_eUIState == eSMS_Flight)
	{
		ClientMissionMapSince = 0;
		return;
	}
	if (ClientMissionMapSince <= 0)
	{
		ClientMissionMapSince = Time;
		return;
	}
	if (Time - ClientMissionMapSince < class'XComCoop_Config'.default.ClientMissionOpenSettleSeconds)
	{
		return;
	}
	class'XComCoop_Timers'.static.Cancel(nameof(WaitForMapForClientsMission), self);
	LaunchClientsMissionOnMap();
}

/// Host: what the mission's popup does on LAUNCH (UIMission.OnLaunchClicked): the camera to the Avenger,
/// and ConfirmSelection, which brings the Skyranger home and opens squad select. A mission without a
/// flight opens its squad select at once (SelectSquad).
function LaunchClientsMissionOnMap()
{
	local XComHQPresentationLayer HQPres;
	local XComGameState_MissionSite Mission;
	local XComGameState_HeadquartersXCom XComHQ;
	local name Reason;
	local int MissionID;

	MissionID = ClientChosenMissionID;
	Reason = ClientMissionOpenBlocked(MissionID);
	Mission = XComGameState_MissionSite(`XCOMHISTORY.GetGameStateForObjectID(MissionID));
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (Reason != '' || Mission == none || XComHQ == none || HQPres == none)
	{
		Say("Session: " $ OtherName() $ "'s mission cannot have its squad select now (" $ Reason $ ")");
		SendSquadOpenAnswer(false, Reason != '' ? Reason : 'NotAvailable');
		ClientChosenMissionID = 0;
		return;
	}
	Say("Session: launching " $ OtherName() $ "'s mission " $ MissionID $ " (" $ class'XComCoop_Requests'.static.PlaceName(MissionID)
		$ ") here; its squad select opens for both");
	HQPres.CAMLookAtEarth(XComHQ.Get2DLocation());
	if (Mission.GetMissionSource() != none && !Mission.GetMissionSource().bRequiresSkyrangerTravel)
	{
		Mission.SelectSquad();
	}
	else
	{
		Mission.ConfirmSelection();
	}
}

/// Host (MirrorClock): while the client's mission waits for this player, a button at the top of the
/// Avenger's HUD opens its squad select, and it opens by itself once this player is free.
function UpdateClientMissionButton()
{
	local XComHQPresentationLayer HQPres;
	local UIButton Button;
	local bool bWanted;

	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (!bIsHost || HQPres == none || HQPres.m_kAvengerHUD == none || HQPres.ScreenStack == none)
	{
		return;
	}
	if (ClientChosenMissionID != 0 && bClientChosenMissionWaits && SessionState != eCoopState_InCampaign)
	{
		// The client left: nothing waits any more.
		ClientChosenMissionID = 0;
		bClientChosenMissionWaits = false;
	}
	bWanted = ClientChosenMissionID != 0 && bClientChosenMissionWaits;
	if (bWanted && HostFreeForSquadSelect())
	{
		OpenClientsMission();
		return;
	}
	Button = UIButton(HQPres.m_kAvengerHUD.GetChildByName(HOST_SQUAD_BUTTON_NAME, false));
	if (!bWanted)
	{
		if (Button != none && Button.bIsVisible)
		{
			Button.Hide();
		}
		return;
	}
	if (Button == none)
	{
		if (!HQPres.m_kAvengerHUD.bIsInited)
		{
			return;
		}
		Button = HQPres.m_kAvengerHUD.Spawn(class'UIButton', HQPres.m_kAvengerHUD);
		Button.InitButton(HOST_SQUAD_BUTTON_NAME, Repl(strSquadOpenButton, "%PLAYER", OtherName()), OnClientMissionButtonClicked);
		Button.AnchorTopCenter();
		Button.SetPosition(-JOIN_SQUAD_BUTTON_WIDTH / 2, JOIN_SQUAD_BUTTON_Y);
		Button.SetWidth(JOIN_SQUAD_BUTTON_WIDTH);
		Button.DisableNavigation();
		return;
	}
	if (!Button.bIsVisible)
	{
		Button.SetText(Repl(strSquadOpenButton, "%PLAYER", OtherName()));
		Button.Show();
	}
}

/// Host (the button at the top): out of wherever this player is, and to the client's mission.
function OnClientMissionButtonClicked(UIButton Button)
{
	local XComHQPresentationLayer HQPres;

	if (!bIsHost || ClientChosenMissionID == 0)
	{
		return;
	}
	Say("Session: opening squad select for " $ OtherName() $ "'s mission (the button at the top)");
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres != none && HQPres.ScreenStack != none && UIFacilityGrid(HQPres.ScreenStack.GetCurrentScreen()) == none
		&& UIStrategyMap(HQPres.ScreenStack.GetCurrentScreen()) == none)
	{
		HQPres.ClearUIToHUD();
	}
	OpenClientsMission();
	if (Button != none)
	{
		Button.Hide();
	}
}

/// Client (XComCoop_UISquadSelectListener): squad select opened before the guard saw the mission
/// chosen (the screen can come before MirrorGuard runs). Asks for XComHQ.MissionRef, which
/// PrepareTacticalBattle set. True when it asked; then squad select stays open.
function bool TryAskForMission()
{
	local XComGameState_HeadquartersXCom XComHQ;
	local int MissionID;

	if (bIsHost || bMissionAsked || bLocalMission || !bMirrorReady || !SendsRequestsToHost()
		|| !class'XComCoop_Config'.default.bClientMayStartMissions)
	{
		return false;
	}
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	if (XComHQ != none)
	{
		MissionID = XComHQ.MissionRef.ObjectID;
	}
	if (MissionID == 0 || !class'XComCoop_Requests'.static.IsMissionSite(MissionID))
	{
		return false;
	}
	// Choosing it is part of the mission; none of it goes to the host as a request.
	ExaminedUntil = `XCOMHISTORY.GetCurrentHistoryIndex();
	AskForMission(MissionID);
	return true;
}

/// Host: the client wants to lead a mission. Yes if nothing else is on (no mission of the host's
/// and none of the client's), the mission is there, needs no second player (chapter 7), and the
/// client's campaign is the host's as last sent (no update on its way). Then mirroring stops, time
/// stands still here, and the host's own actions from that index on are done again later.
function HandleMissionAsk(array<byte> RawParams)
{
	local XComGameState_MissionSite Mission;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_Skyranger Skyranger;
	local XComHQPresentationLayer HQPres;
	local array<byte> Params;
	local int MissionID, BaseIndex;
	local name Reason;

	if (!bIsHost || RawParams.Length == 0)
	{
		return;
	}
	MissionID = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	BaseIndex = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	if (bGeoscapeRequestWaiting)
	{
		// The client forgot it when it asked (AskForMission), whatever the answer.
		Say("Session: request " $ WaitingGeoscapeRequest.Id $ " that waited for the Geoscape is off: " $ OtherName() $ " chose a mission");
		ForgetGeoscapeWait();
	}
	Mission = XComGameState_MissionSite(`XCOMHISTORY.GetGameStateForObjectID(MissionID));
	XComHQ = class'XComCoop_Requests'.static.GetXComHQ();
	Skyranger = XComGameState_Skyranger(`XCOMHISTORY.GetGameStateForObjectID(XComHQ.SkyrangerRef.ObjectID));
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());

	if (!class'XComCoop_Config'.default.bClientMayStartMissions)
	{
		Reason = 'MissionHostOnly';
	}
	else if (SessionState != eCoopState_InCampaign || bClientLoading || !IsStrategyRunning())
	{
		Reason = 'HostNotReady';
	}
	else if (bClientMission || (Skyranger != none && Skyranger.SquadOnBoard)
		|| (HQPres != none && HQPres.ScreenStack != none && HQPres.ScreenStack.IsInStack(class'UISquadSelect')))
	{
		Reason = 'MissionInProgress';
	}
	else if (XComHQ.IsCurrentlyInFlight()
		|| (HQPres != none && HQPres.StrategyMap2D != none && HQPres.StrategyMap2D.m_eUIState == eSMS_Flight))
	{
		// Time stands still here during the client's mission, so a flight under way would hang.
		Reason = 'InFlight';
	}
	else if (Mission == none || !Mission.Available)
	{
		Reason = 'NotAvailable';
	}
	else if (class'XComCoop_Config'.default.MissionSourcesRequiringBothPlayers.Find(Mission.Source) != INDEX_NONE)
	{
		Reason = 'BothPlayersMission';
	}
	else if (bAwaitingMirrorAck || BaseIndex != MirrorAckIndex)
	{
		Reason = 'TryAgain';
	}

	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(Reason == '', Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Reason), Params);
	SendCommand(CMD_MISSION_ANSWER, Params);
	Say("Session: " $ OtherName() $ " asks to lead mission " $ MissionID $ " ("
		$ class'XComCoop_Requests'.static.PlaceName(MissionID) $ ") on index " $ BaseIndex $ " (last confirmed "
		$ MirrorAckIndex $ "): " $ (Reason == '' ? "yes" : "no, " $ Reason));
	if (Reason != '')
	{
		return;
	}
	bClientMission = true;
	ClientMissionID = MissionID;
	ClientMissionBaseIndex = BaseIndex;
	HostGeoscapeCheckedUntil = BaseIndex;
	MissionSquad.Length = 0;
	StopMirroring();
	class'XComCoop_Requests'.static.StopScanForFlight();
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.MirrorGuardSeconds, true, nameof(MissionWatch), self);
	ShowBanner(strMissionTitle, Repl(Repl(strMissionAskedHost, "%PLAYER", OtherName()),
		"%MISSION", class'XComCoop_Requests'.static.PlaceName(MissionID)), eUIState_Normal);
	NotifyChanged();
}

/// Client: the host's answer.
function HandleMissionAnswer(array<byte> RawParams)
{
	local array<byte> Params;
	local name Reason;
	local bool bOk;

	if (bIsHost || RawParams.Length == 0)
	{
		return;
	}
	bOk = class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	Reason = name(class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams));
	if (!bMissionAsked)
	{
		Say("Session: an answer about a mission that is off already (" $ (bOk ? "yes" : "no, " $ Reason) $ ")");
		if (bOk)
		{
			// The host would wait for a mission that will not come.
			Params.Length = 0;
			SendCommand(CMD_MISSION_CANCEL, Params);
		}
		return;
	}
	if (bOk)
	{
		BeginLocalMission();
	}
	else
	{
		CancelLocalMission(Reason, false);
		if (Reason == 'MissionInProgress' && bSquadSelectShared)
		{
			// The host is choosing the squad for a mission for both already: this player's side of it opens
			// (on 06.12.2026 the client opened the mission on its own Geoscape and got only a refusal).
			Say("Session: " $ OtherName() $ " is choosing the squad already; joining its squad select");
			ShowBanner(strSquadSelectTitle, Repl(strSquadSelectJoining, "%PLAYER", OtherName()), eUIState_Good);
			bSquadSelectDismissed = false;
			bSquadSelectNoticeShown = false;
		}
	}
}

/// Client: leads the mission. Its campaign is its own until the host takes it over: nothing is
/// undone, and time runs here (the Skyranger's flight).
function BeginLocalMission()
{
	bMissionAsked = false;
	bLocalMission = true;
	bTogetherAsked = false;
	RemoveWatchBanner();
	SetHudLine(SOLDIER_LINE_NAME, LOCK_BANNER_Y, "", eUIState_Normal);
	Say("Session: leading the mission; this campaign is our own until " $ OtherName() $ " takes it over");
	ShowBanner(strMissionTitle, Repl(strMissionYours, "%PLAYER", OtherName()), eUIState_Good);
	NotifyChanged();
}

/// Client: the mission is off (refused, no answer, or squad select closed). Back to the host's
/// campaign: squad select closes if it is open, and the own game states since SyncedIndex go,
/// without any of them going to the host as a request.
function CancelLocalMission(name Reason, bool bTellHost)
{
	local XComPresentationLayerBase Pres;
	local UISquadSelect SquadSelect;
	local array<byte> Params;

	if (bTellHost && class'XComCoop_Util'.static.IsConnected())
	{
		Params.Length = 0;
		SendCommand(CMD_MISSION_CANCEL, Params);
	}
	bMissionAsked = false;
	bLocalMission = false;
	bTogetherAsked = false;
	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres != none && Pres.ScreenStack != none)
	{
		SquadSelect = UISquadSelect(Pres.ScreenStack.GetFirstInstanceOf(class'UISquadSelect'));
		if (SquadSelect != none && !SquadSelect.bLaunched)
		{
			SquadSelect.CloseScreen();
		}
	}
	ExaminedUntil = `XCOMHISTORY.GetCurrentHistoryIndex();
	RollbackLocalChanges(true);
	RefreshStrategyView(false);
	ResetClientFlightUI();
	if (Reason != '')
	{
		ShowBanner(strMissionTitle, Repl(Repl(strMissionRefused, "%REASON", class'XComCoop_Requests'.static.ReasonText(Reason)),
			"%PLAYER", OtherName()), eUIState_Bad);
	}
	else
	{
		ShowBanner(strMissionTitle, Repl(strMissionCancelled, "%PLAYER", OtherName()), eUIState_Normal);
	}
	NotifyChanged();
}

/// Client (XComCoop_UISquadSelectListener): squad select closed. Backed out while leading (or
/// asking to lead) a mission: the mission is off. Launched: the Skyranger flies; OnPreMission
/// follows.
function OnSquadSelectRemoved(bool bLaunched)
{
	if (bIsHost && ClientChosenMissionID != 0)
	{
		// The client's mission had its squad select (launched, or backed out of).
		ClientChosenMissionID = 0;
		bClientChosenMissionWaits = false;
	}
	if (!bLaunched)
	{
		// Step 4: together or alone was chosen for that squad select; the next one starts at the default.
		bTogetherChoiceSet = false;
	}
	if (bIsHost && bSquadSelectShared)
	{
		// Step 6: the client's copy closes with this one. After a launch the client's soldiers stay
		// noted for the mission (SnapshotClientSquad); a mission that needs no flight has started
		// already by now, and this was done there (OnMissionStart).
		bSquadSelectShared = false;
		bClientSquadReady = false;
		if (bLaunched)
		{
			SnapshotClientSquad();
		}
		else
		{
			bClientUnitsPreset = false;
			PresetClientUnitIDs.Length = 0;
		}
		SendSquadSelect(false, bLaunched);
	}
	if (bIsHost || !(bLocalMission || bMissionAsked) || SessionState != eCoopState_InCampaign)
	{
		return;
	}
	if (bLaunched)
	{
		Say("Session: squad chosen, the Skyranger is on its way");
		if (bTogetherChoice)
		{
			// Step 4: if the walk to the Skyranger was over before the guard saw the launch (WatchTogetherLaunch).
			AskTogether();
		}
		return;
	}
	Say("Session: backed out of squad select; the mission is off");
	CancelLocalMission('', true);
}

/// Host: the client backed out of squad select. Mirroring again, from where the client is.
function HandleMissionCancel()
{
	if (!bIsHost || !bClientMission || SessionState != eCoopState_InCampaign)
	{
		return;
	}
	Say("Session: " $ OtherName() $ " backed out of the mission");
	ResetMissionFlags();
	StartMirroring();
	if (`XCOMHISTORY.GetCurrentHistoryIndex() > MirrorAckIndex)
	{
		bMirrorDirty = true;
		ScheduleMirrorSend();
	}
	NotifyChanged();
}

/// Client (OnPreMission): its mission loads now. Tells the host which soldiers go, and closes the
/// connection until it is back (as the host does for its own missions).
function ClientMissionLaunched()
{
	local array<byte> Params;

	ReadSquad(MissionSquad);
	if (class'XComCoop_Util'.static.IsConnected())
	{
		WriteSquad(MissionSquad, Params);
		SendCommand(CMD_MISSION_STARTED, Params);
	}
	Say("Session: our mission starts with " $ MissionSquad.Length $ " soldiers; the connection closes until we are back");
	StopMirroring();
	bLocalMission = true;
	SetState(eCoopState_ClientAway);
	GuardNetworkErrors();
	`XCOMNETMANAGER.Disconnect();
}

/// Host: the client's mission is loading. The soldiers on it are locked here; the server listens
/// again once the client has closed the connection (HandleConnectionClosed).
function HandleMissionStarted(array<byte> RawParams)
{
	if (!bIsHost || !bClientMission)
	{
		return;
	}
	ReadSquadParams(RawParams, MissionSquad);
	Say("Session: " $ OtherName() $ "'s mission started with " $ MissionSquad.Length $ " soldiers"
		$ (bTogetherPending ? " (in its own game after all, not together)" : ""));
	// Phase 5, step 4: its own launch was quicker than the question to start it here.
	bTogetherPending = false;
	class'XComCoop_Timers'.static.Cancel(nameof(TogetherGoTimeout), self);
	bClientLoading = true;
	SetState(eCoopState_ClientAway);
	ShowBanner(strMissionTitle, Repl(strMissionStartedHost, "%PLAYER", OtherName()), eUIState_Normal);
	NotifyChanged();
}

/// Client: back on the Avenger after its mission (or after loading a save during it). Saves first
/// (a failed connection attempt can send the game to the main menu), then joins the host again to
/// hand over the campaign with the mission's results.
function ReturnFromMission()
{
	local XComAutosaveMgr AutosaveMgr;
	local bool bWasReturning;

	if (bIsHost || SessionState != eCoopState_ClientAway)
	{
		return;
	}
	bWasReturning = bReturningFromMission;
	bReturningFromMission = true;
	Problems.Length = 0;
	Warnings.Length = 0;
	bCompatSent = false;
	ShowBanner(strMissionTitle, Repl(strMissionReturning, "%PLAYER", OtherName()), eUIState_Normal);
	AutosaveMgr = `AUTOSAVEMGR;
	if (!bWasReturning && class'XComCoop_Config'.default.bAutosaveAfterClientMission && AutosaveMgr != none && AutosaveMgr.AutosaveEnabled(false))
	{
		Say("Session: saving the campaign with the mission's results before joining " $ OtherName() $ " again");
		AutosaveMgr.DoAutosave(OnReturnSaved);
		// In case the save never reports back.
		class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.MissionAskTimeoutSeconds, false, nameof(ConnectAfterMission), self);
		return;
	}
	ConnectAfterMission();
}

function OnReturnSaved(bool bWasSuccessful)
{
	Say("Session: the save after the mission " $ (bWasSuccessful ? "is done" : "FAILED"));
	ConnectAfterMission();
}

/// Client: joins the host again after its mission (once: Connect changes the state).
function ConnectAfterMission()
{
	if (bIsHost || !bReturningFromMission || SessionState != eCoopState_ClientAway)
	{
		return;
	}
	class'XComCoop_Timers'.static.Cancel(nameof(ConnectAfterMission), self);
	Say("Session: joining " $ OtherName() $ " again with the mission's results");
	Connect();
}

/// Host: the client is back with its campaign. Reads what the host itself did since the client
/// split off, before the client's campaign replaces this one, and asks for the campaign.
function HandleMissionDone()
{
	local array<byte> Params;

	if (!bIsHost || !bClientMission || SessionState != eCoopState_Ready)
	{
		return;
	}
	BuildHostReplay();
	bAdoptingClientCampaign = true;
	ExpectedFingerprint = "";
	SetState(eCoopState_LoadingCampaign);
	Params.Length = 0;
	SendCommand(CMD_SEND_CAMPAIGN, Params);
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.CampaignTransferTimeoutSeconds, false, nameof(AdoptTimeout), self);
	ShowBanner(strMissionTitle, Repl(strAdoptingHost, "%PLAYER", OtherName()), eUIState_Normal);
	Notices.AddItem(Repl(strAdoptingHost, "%PLAYER", OtherName()));
	NotifyChanged();
}

/// Client: sends its whole campaign, with the mission's results, to the host.
function HandleSendCampaign()
{
	local array<byte> Params;

	if (bIsHost || !bReturningFromMission || SessionState != eCoopState_Ready)
	{
		return;
	}
	SentFingerprint = class'XComCoop_Util'.static.HistoryFingerprint(`XCOMHISTORY);
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(SentFingerprint, Params);
	SendCommand(CMD_CAMPAIGN, Params);
	CampaignSendTime = class'XComCoop_Util'.static.Now();
	`XCOMNETMANAGER.SendHistory(`XCOMHISTORY, `XEVENTMGR);
	Say("Session: campaign with the mission's results sent to " $ OtherName() $ ", index "
		$ `XCOMHISTORY.GetCurrentHistoryIndex() $ ", fingerprint " $ SentFingerprint);
	SetState(eCoopState_SendingCampaign);
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.CampaignTransferTimeoutSeconds, false, nameof(HandOverTimeout), self);
}

/// Client: the host never confirmed the campaign. This campaign has the mission's results; the
/// session ends, and the player can host co-op from it.
function HandOverTimeout()
{
	if (bIsHost || !bReturningFromMission || SessionState != eCoopState_SendingCampaign)
	{
		return;
	}
	Say("Session: " $ OtherName() $ " never confirmed the campaign with the mission's results");
	Problems.AddItem(Repl(strHandOverFailed, "%PLAYER", OtherName()));
	Leave(true);
}

/// Host: the client's campaign never arrived. Time runs again, and this campaign goes on without
/// the mission; the client has it and can host from it.
function AdoptTimeout()
{
	if (!bIsHost || !bAdoptingClientCampaign || SessionState != eCoopState_LoadingCampaign)
	{
		return;
	}
	Say("Session: the campaign with " $ OtherName() $ "'s mission never arrived");
	bAdoptingClientCampaign = false;
	HostReplay.Length = 0;
	HostReplayLost = 0;
	ResetMissionFlags();
	bClientLoading = false;
	Fail(Repl(strAdoptFailed, "%PLAYER", OtherName()));
}

/// Client: the host has the campaign and loads it now. Until the host's comes back (REJOIN), what
/// the player does is kept as requests, as while the host is on a mission.
function AfterCampaignHandedOver()
{
	bReturningFromMission = false;
	bLocalMission = false;
	MissionSquad.Length = 0;
	QueuedRequests.Length = 0;
	SyncedIndex = `XCOMHISTORY.GetCurrentHistoryIndex();
	ExaminedUntil = SyncedIndex;
	PendingUntil = 0;
	bMirrorReady = true;
	bHostInMission = true;
	SetState(eCoopState_HostAway);
	GuardNetworkErrors();
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.MirrorGuardSeconds, true, nameof(MirrorGuard), self);
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.ClientTimeFreezeSeconds, true, nameof(FreezeClientTime), self);
	ShowBanner(strMissionTitle, Repl(strAdoptingClient, "%PLAYER", OtherName()), eUIState_Normal);
	Notices.AddItem(Repl(strAdoptingClient, "%PLAYER", OtherName()));
	// The host listens again once it has loaded the campaign (FinishAdoption); found by itself.
	bClosedConnectionCleared = false;
	StartAutoRejoin();
	NotifyChanged();
}

/// Host: closes the connection and loads the client's campaign (EnterCampaign), as after its own
/// missions: a map load with the server up hung the host on 27.11.2026.
function AdoptClientCampaign()
{
	if (!bIsHost || !bAdoptingClientCampaign || SessionState != eCoopState_LoadingCampaign)
	{
		return;
	}
	Say("Session: closing the connection and loading the campaign with " $ OtherName() $ "'s mission");
	bHosting = false;
	bCompatSent = false;
	`XCOMNETMANAGER.Disconnect();
	EnterCampaign();
}

/// Host timer after loading the client's campaign: once the strategy game runs, the host's own
/// actions go again, then the server listens for the client.
function ReplayWhenReady()
{
	if (!bIsHost || !bAdoptingClientCampaign)
	{
		class'XComCoop_Timers'.static.Cancel(nameof(ReplayWhenReady), self);
		return;
	}
	if (!IsStrategyRunning())
	{
		return;
	}
	class'XComCoop_Timers'.static.Cancel(nameof(ReplayWhenReady), self);
	ReplayHostActions();
	FinishAdoption();
}

/// Host, before the client's campaign replaces this one: its own actions since the client split
/// off, as requests to do again on that campaign (ReplayHostActions). Left out: actions on the
/// mission's soldiers, on something made meanwhile, and on the Geoscape (time stood still). A
/// player action that is no request is lost; the summary says how many. What an action sets off
/// right after it (RequestFollowUpFrames: the staffing of all projects is recalculated after a
/// build) is done again with it and is not counted.
function BuildHostReplay()
{
	local XComGameStateHistory History;
	local XComGameState GameState;
	local CoopRequest Request;
	local string Why;
	local int Index, Last, LastRequestIndex;

	HostReplay.Length = 0;
	HostReplayLost = 0;
	History = `XCOMHISTORY;
	Last = History.GetCurrentHistoryIndex();
	for (Index = ClientMissionBaseIndex + 1; Index <= Last; Index++)
	{
		GameState = History.GetGameStateFromHistory(Index);
		if (GameState == none)
		{
			continue;
		}
		if (class'XComCoop_Requests'.static.Recognize(GameState, Index - 1, Request))
		{
			Why = "";
			if (class'XComCoop_Requests'.static.IsGeoscapeRequest(Request.Kind))
			{
				Why = "on the Geoscape";
			}
			else if (class'XComCoop_Requests'.static.InvolvesSoldiers(Request, MissionSquad))
			{
				Why = "a soldier on the mission";
			}
			else
			{
				class'XComCoop_Requests'.static.UseTemplatesForNewItems(Request, ClientMissionBaseIndex);
				if (class'XComCoop_Requests'.static.ReferencesNewObjects(Request, ClientMissionBaseIndex))
				{
					Why = "made meanwhile";
				}
			}
			if (Why == "")
			{
				HostReplay.AddItem(Request);
				LastRequestIndex = Index;
			}
			else
			{
				HostReplayLost++;
			}
			Say("Session: own change at index " $ Index $ ": " $ Request.Kind $ " " $ class'XComCoop_Requests'.static.Describe(Request)
				$ (Why == "" ? ", done again later" : ", cannot be carried over (" $ Why $ ")"));
		}
		else if (IsPlayerAction(GameState) && LastRequestIndex > 0
			&& Index - LastRequestIndex <= class'XComCoop_Config'.default.RequestFollowUpFrames)
		{
			Say("Session: own change at index " $ Index $ " comes with the one before it: "
				$ (GameState.GetContext() != none ? GameState.GetContext().SummaryString() : "?"));
		}
		else if (IsPlayerAction(GameState))
		{
			HostReplayLost++;
			Say("Session: own change at index " $ Index $ " cannot be carried over: "
				$ (GameState.GetContext() != none ? GameState.GetContext().SummaryString() : "?"));
		}
	}
	Say("Session: " $ HostReplay.Length $ " own changes to do again on " $ OtherName() $ "'s campaign, " $ HostReplayLost $ " lost");
}

/// Host, on the client's campaign: does its own actions from the time of the mission again.
function ReplayHostActions()
{
	local CoopRequest Request;
	local string Label;
	local name Reason;
	local int i, Done, Refused;

	for (i = 0; i < HostReplay.Length; i++)
	{
		Request = HostReplay[i];
		Reason = class'XComCoop_Requests'.static.Execute(Request, Label);
		if (Reason == '')
		{
			Done++;
		}
		else
		{
			Refused++;
		}
		Say("Session: own change again: " $ Request.Kind $ " " $ Label $ (Reason == '' ? ", done" : ", REFUSED: " $ Reason));
	}
	if (HostReplay.Length > 0 || HostReplayLost > 0)
	{
		ShowBanner(strMissionTitle, Repl(Repl(Repl(Repl(strReplaySummary, "%DONE", string(Done)), "%REFUSED", string(Refused)),
			"%LOST", string(HostReplayLost)), "%PLAYER", OtherName()), eUIState_Normal);
	}
	HostReplay.Length = 0;
	HostReplayLost = 0;
	RefreshHostView();
}

/// Host: the client's campaign is the host's now. Saves it (if autosave is on: it exists nowhere
/// else on this PC), then listens; the client joins again and gets it by itself.
function FinishAdoption()
{
	local XComAutosaveMgr AutosaveMgr;

	bAdoptingClientCampaign = false;
	ResetMissionFlags();
	bClientLoading = false;
	AutosaveMgr = `AUTOSAVEMGR;
	if (AutosaveMgr != none)
	{
		AutosaveMgr.DoAutosave();
	}
	if (!StartServer())
	{
		Fail(strServerFailed);
		return;
	}
	bHosting = true;
	bCompatSent = false;
	bResendOnRejoin = true;
	Notices.AddItem(Repl(strHostBack, "%PLAYER", OtherName()));
	Say("Session: the campaign with " $ OtherName() $ "'s mission is ours; waiting for " $ OtherName() $ " to join again");
	SetState(eCoopState_WaitingForPlayer);
}

/// Client while the host is away: the player's actions stay and wait as requests
/// (FlushQueuedRequests). One that cannot wait is undone, with what came after it: flying or
/// scanning (time stands still), a soldier on the mission, or something made meanwhile. Any other
/// action that is no request is undone too, as before.
///
/// What a kept action sets off in the same moment stays with it, as on the connected path
/// (RollbackLocalChanges): building an item or starting a project also recalculates the staffing
/// of all projects ("Handle PowerState/Staffing Change"), which looks like an action of its own.
/// It was undone with the notice that only the host can change the campaign, although the
/// action itself was kept (01.12.2026: "undone" after every build, research and Proving Ground
/// project, so the player built the same grenade six times).
function int KeepQueuedChanges()
{
	local XComGameStateHistory History;
	local XComGameState GameState;
	local CoopRequest Request;
	local int Index, Last, Cut, Count;
	local name Why;
	local bool bKeptOne;

	History = `XCOMHISTORY;
	Last = History.GetCurrentHistoryIndex();
	if (ExaminedUntil > Last)
	{
		ExaminedUntil = Last;
	}
	for (Index = Max(SyncedIndex, ExaminedUntil) + 1; Index <= Last; Index++)
	{
		GameState = History.GetGameStateFromHistory(Index);
		if (GameState == none)
		{
			continue;
		}
		if (class'XComCoop_Requests'.static.Recognize(GameState, Index - 1, Request))
		{
			Why = QueueBlocker(Request);
			if (Why != '')
			{
				Cut = Index;
				break;
			}
			Request.BaseIndex = SyncedIndex;
			QueuedRequests.AddItem(Request);
			bKeptOne = true;
			Say("Session: kept for when " $ OtherName() $ " is back: " $ Request.Kind $ " " $ class'XComCoop_Requests'.static.Describe(Request));
		}
		else if (IsPlayerAction(GameState))
		{
			if (bKeptOne)
			{
				`log("Session: kept with the action before it: "
					$ (GameState.GetContext() != none ? GameState.GetContext().SummaryString() : "?"),, 'XComCoop');
				continue;
			}
			Why = 'HostOnly';
			Cut = Index;
			break;
		}
	}
	if (Cut == 0)
	{
		ExaminedUntil = Last;
		return 0;
	}
	Count = Last - Cut + 1;
	History.ObliterateGameStatesFromHistory(Count);
	ExaminedUntil = Cut - 1;
	MirrorRolledBack += Count;
	`log("Session: dropped " $ Count $ " own game states while " $ OtherName() $ " is away (" $ Why $ "), back at index " $ (Cut - 1),, 'XComCoop');
	if (Why == 'HostOnly')
	{
		ShowUndoNotice();
	}
	else if (ShouldShowReason(Why))
	{
		ShowBanner(strActionLostTitle, Repl(Repl(strQueueBlocked, "%REASON", class'XComCoop_Requests'.static.ReasonText(Why)),
			"%PLAYER", OtherName()), eUIState_Warning);
	}
	RefreshStrategyView(false, false);
	return Count;
}

/// Why a request cannot wait for the host, or ''. An item made meanwhile is named by its kind
/// instead where the host can take its own (UseTemplatesForNewItems), before the check.
function name QueueBlocker(out CoopRequest Request)
{
	if (class'XComCoop_Requests'.static.IsGeoscapeRequest(Request.Kind))
	{
		return bConnectionLost ? 'NotConnected' : 'NotDuringMission';
	}
	if (class'XComCoop_Requests'.static.InvolvesSoldiers(Request, MissionSquad))
	{
		return 'SoldierOnMission';
	}
	class'XComCoop_Requests'.static.UseTemplatesForNewItems(Request, SyncedIndex);
	if (class'XComCoop_Requests'.static.ReferencesNewObjects(Request, SyncedIndex))
	{
		return 'MadeMeanwhile';
	}
	return '';
}

/// Client: the same reason for an undone or refused action is shown once every
/// ClientUndoNoticeSeconds. Trying to fly four times in five seconds gave four banners
/// (01.12.2026); the log still has each one.
function bool ShouldShowReason(name Why)
{
	local float Elapsed;

	// Now() starts again at 0 on every map, so a negative time counts as long ago.
	Elapsed = class'XComCoop_Util'.static.Now() - LastReasonNoticeAt;
	if (Why == LastReasonNotice && LastReasonNoticeAt > 0 && Elapsed >= 0
		&& Elapsed < class'XComCoop_Config'.default.ClientUndoNoticeSeconds)
	{
		return false;
	}
	LastReasonNotice = Why;
	LastReasonNoticeAt = class'XComCoop_Util'.static.Now();
	return true;
}

/// Client, joined again: sends the requests kept while the host was away, then CMD_QUEUE_DONE,
/// after which the host sends the campaign. Also after a first join, with nothing kept.
function FlushQueuedRequests()
{
	local CoopRequest Request;
	local array<byte> Params;
	local int i;

	FlushedIds.Length = 0;
	FlushedLabels.Length = 0;
	for (i = 0; i < QueuedRequests.Length; i++)
	{
		Request = QueuedRequests[i];
		FlushedLabels.AddItem(class'XComCoop_Requests'.static.Describe(Request));
		SendRequest(Request);
		FlushedIds.AddItem(Request.Id);
	}
	if (QueuedRequests.Length > 0)
	{
		Say("Session: sent " $ QueuedRequests.Length $ " changes kept while " $ OtherName() $ " was away");
	}
	QueuedRequests.Length = 0;
	Params.Length = 0;
	SendCommand(CMD_QUEUE_DONE, Params);
}

/// Client: what a kept request was, by the id it was sent with.
function string FlushedLabel(int Id)
{
	local int i;

	i = FlushedIds.Find(Id);
	return i != INDEX_NONE ? FlushedLabels[i] : "";
}

/// Client, once the campaign is back on screen: what the host refused of the kept changes.
function ShowPendingRefusals()
{
	local int i;

	for (i = 0; i < PendingRefusals.Length && i < 3; i++)
	{
		ShowBanner(strQueueRefusedTitle, PendingRefusals[i], eUIState_Bad);
	}
	PendingRefusals.Length = 0;
	FlushedIds.Length = 0;
	FlushedLabels.Length = 0;
}

/// Host: the client's kept changes are in; now the campaign goes out.
function HandleQueueDone()
{
	if (bIsHost && bClientMission && SessionState == eCoopState_Ready)
	{
		// Phase 4: the client joined from the main menu, without the mission it led (its game left
		// the campaign). The mission is off; this campaign goes out as it is.
		Say("Session: " $ OtherName() $ " is back without the mission's results; the campaign goes out as it is");
		ResetMissionFlags();
		bClientLoading = false;
		bResendOnRejoin = false;
		StartCampaign();
		return;
	}
	if (!bIsHost || !bWaitingForQueuedRequests)
	{
		return;
	}
	class'XComCoop_Timers'.static.Cancel(nameof(QueuedRequestsTimeout), self);
	Say("Session: " $ OtherName() $ "'s own changes are in; the campaign goes out");
	SendCampaignAfterQueue();
}

function QueuedRequestsTimeout()
{
	if (!bIsHost || !bWaitingForQueuedRequests)
	{
		return;
	}
	Say("Session: no end to " $ OtherName() $ "'s own changes; the campaign goes out anyway");
	SendCampaignAfterQueue();
}

function SendCampaignAfterQueue()
{
	bWaitingForQueuedRequests = false;
	bResendOnRejoin = false;
	StartCampaign();
}

// --- Phase 2: popups ---------------------------------------------------------------------------

/// Both (DLC hook DisplayQueuedDynamicPopup): a popup is being shown. The host passes it on,
/// except a question only for the one who clicked here (HostOnlyAlerts), and what a request of
/// the client's set off: the client's own game showed that one when its player did it, and it
/// came twice (DESIGN.md, phase 3, "Kjent"). The popups the client's game also makes by itself
/// (ClientHostOnlyAlerts) always go: the client closes its own.
function OnPopupShown(X2StrategyGameRulesetDataStructures.DynamicPropertySet PropertySet)
{
	local int i;

	if (bIsHost && !bClientMission && ClientAwayFromCampaign() && !IsAlertIn(PropertySet, class'XComCoop_Config'.default.HostOnlyAlerts))
	{
		KeepPopupForReturn(PropertySet);
		return;
	}
	// Phase 4: not while the client leads a mission; the campaign it comes back with replaces this.
	if (!bIsHost || SessionState != eCoopState_InCampaign || bClientLoading || bClientMission)
	{
		if (!bIsHost && IsWatching() && !bShowingHostPopup)
		{
			// For the log: the client's own game showed a popup (its game logic is held
			// still, so this should be rare).
			`log("Session: the client's own game showed the popup " $ PropertySet.PrimaryRoutingKey $ "/" $ PropertySet.SecondaryRoutingKey
				$ PopupDetails(PropertySet),, 'XComCoop');
		}
		return;
	}
	if (class'XComCoop_Util'.static.IsInTactical())
	{
		// Phase 5, step 1: the client only watches the mission, and the popups here are for the
		// Avenger and the Geoscape. In a mission the game shows its floating messages this way
		// (UIWorldMessage, for one when an ability gives ability points); on 02.12.2026 each of
		// them was too big for one command, and the game closed the connection (SendCommand).
		return;
	}
	if (IsAlertIn(PropertySet, class'XComCoop_Config'.default.HostOnlyAlerts))
	{
		`log("Session: the popup " $ PropertySet.SecondaryRoutingKey $ " is a question for the host only; not sent",, 'XComCoop');
		return;
	}
	if (!IsAlertIn(PropertySet, class'XComCoop_Config'.default.ClientHostOnlyAlerts))
	{
		i = ClientRequestPopups.Find(PopupSignature(PropertySet));
		if (bExecutingRequest || i != INDEX_NONE)
		{
			if (i != INDEX_NONE)
			{
				ClientRequestPopups.Remove(i, 1);
			}
			`log("Session: the popup " $ PropertySet.PrimaryRoutingKey $ "/" $ PropertySet.SecondaryRoutingKey
				$ " came from " $ OtherName() $ "'s own request; its game showed it already",, 'XComCoop');
			return;
		}
	}
	QueuePopupForClient(PropertySet);
}

/// A UIAlert popup whose name is in the list.
static function bool IsAlertIn(const out X2StrategyGameRulesetDataStructures.DynamicPropertySet PropertySet, array<name> Alerts)
{
	return PropertySet.PrimaryRoutingKey == 'UIAlert' && Alerts.Find(PropertySet.SecondaryRoutingKey) != INDEX_NONE;
}

/// A popup told apart by its keys and its properties' values: the same popup when it is
/// queued and when it is shown.
static function string PopupSignature(const out X2StrategyGameRulesetDataStructures.DynamicPropertySet PropertySet)
{
	local string Result;
	local int i;

	Result = PropertySet.PrimaryRoutingKey $ "/" $ PropertySet.SecondaryRoutingKey;
	for (i = 0; i < PropertySet.DynamicProperties.Length; i++)
	{
		Result $= "|" $ PropertySet.DynamicProperties[i].Key $ "=" $ PropertySet.DynamicProperties[i].ValueName
			$ "," $ PropertySet.DynamicProperties[i].ValueInt $ "," $ PropertySet.DynamicProperties[i].ValueString;
	}
	return Result;
}

/// Host: the popups waiting in the game's queue (XComHQ.QueuedDynamicPopups), as signatures.
static function array<string> QueuedPopupSignatures()
{
	local XComGameState_HeadquartersXCom XComHQ;
	local X2StrategyGameRulesetDataStructures.DynamicPropertySet PropertySet;
	local array<string> Result;
	local int i;

	XComHQ = XComGameState_HeadquartersXCom(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_HeadquartersXCom', true));
	if (XComHQ == none)
	{
		return Result;
	}
	for (i = 0; i < XComHQ.QueuedDynamicPopups.Length; i++)
	{
		// An array element cannot be passed as an out parameter; copy it first.
		PropertySet = XComHQ.QueuedDynamicPopups[i];
		Result.AddItem(PopupSignature(PropertySet));
	}
	return Result;
}

/// Host: the popups queued since QueuedBefore came from a request of the client's.
function NoteClientRequestPopups(array<string> QueuedBefore)
{
	local array<string> QueuedNow;
	local int i, j;

	QueuedNow = QueuedPopupSignatures();
	for (i = 0; i < QueuedNow.Length; i++)
	{
		j = QueuedBefore.Find(QueuedNow[i]);
		if (j != INDEX_NONE)
		{
			QueuedBefore.Remove(j, 1);
			continue;
		}
		if (ClientRequestPopups.Length >= MAX_POPUPS)
		{
			ClientRequestPopups.Remove(0, 1);
		}
		ClientRequestPopups.AddItem(QueuedNow[i]);
	}
}

/// Host (XComCoop_UIScreenForwarder): the game pushed one of its one-time screens by itself:
/// a faction met or more influence with it (bFlag), a Chosen met, or a class's intro movie
/// (ClassName). They are screens, not popups from the queue, so the client never saw them
/// (29.11.2026, the faction reveal). They go with the popups, in the same order.
function OnScreenShown(name ScreenName, int ObjectID, optional bool bFlag, optional name ClassName)
{
	local X2StrategyGameRulesetDataStructures.DynamicPropertySet PropertySet;
	local bool bAway;

	bAway = bIsHost && !bClientMission && ClientAwayFromCampaign();
	if (!bAway && (!bIsHost || SessionState != eCoopState_InCampaign || bClientLoading || bClientMission))
	{
		return;
	}
	// Shown on the client like a popup the game queues: idle on the Avenger or the Geoscape.
	class'X2StrategyGameRulesetDataStructures'.static.BuildDynamicPropertySet(PropertySet, SCREEN_ROUTING_KEY, ScreenName, none,
		false, true, true, false);
	class'X2StrategyGameRulesetDataStructures'.static.AddDynamicIntProperty(PropertySet, 'ObjectID', ObjectID);
	class'X2StrategyGameRulesetDataStructures'.static.AddDynamicBoolProperty(PropertySet, 'bFlag', bFlag);
	class'X2StrategyGameRulesetDataStructures'.static.AddDynamicNameProperty(PropertySet, 'ClassName', ClassName);
	if (bAway)
	{
		KeepPopupForReturn(PropertySet);
		return;
	}
	QueuePopupForClient(PropertySet);
}

/// Host, on the Avenger or the Geoscape: the client is in the session but not in the campaign right now
/// (its game lost the connection, crashed or loads the campaign), and comes back to it.
function bool ClientAwayFromCampaign()
{
	if (!bIsHost || !IsActive() || !class'XComCoop_Util'.static.IsInStrategy() || !class'XComCoop_Config'.default.bClientGetsPopupsAfterReturn)
	{
		return false;
	}
	if (SessionState == eCoopState_InCampaign)
	{
		return bClientLoading;
	}
	return SessionState == eCoopState_WaitingForPlayer || SessionState == eCoopState_Checking || SessionState == eCoopState_Ready
		|| SessionState == eCoopState_SendingCampaign;
}

/// Host: a popup (or one of the screens that go with them) shown here while the client was away; it gets
/// them when it is on the Avenger again (SendPopupsKeptForReturn). On 06.12.2026 the client's game had
/// crashed when the host's game announced a retaliation, and the client never saw it.
function KeepPopupForReturn(const out X2StrategyGameRulesetDataStructures.DynamicPropertySet PropertySet)
{
	if (PopupsWhileAway.Length >= MAX_POPUPS)
	{
		PopupsWhileAway.Remove(0, 1);
		PopupsWhileAwayTimes.Remove(0, 1);
	}
	PopupsWhileAway.AddItem(PropertySet);
	PopupsWhileAwayTimes.AddItem(class'XComCoop_Util'.static.Now());
	`log("Session: popup " $ PropertySet.PrimaryRoutingKey $ "/" $ PropertySet.SecondaryRoutingKey $ " shown here while " $ OtherName()
		$ " is away (state " $ StateName() $ "); it gets it when it is back",, 'XComCoop');
}

/// Host (HandleArrived, on the Avenger): the popups shown here while the client was away, at most
/// ClientAwayPopupSeconds old, in the order they came.
function SendPopupsKeptForReturn()
{
	local X2StrategyGameRulesetDataStructures.DynamicPropertySet PropertySet;
	local float Age;
	local int i;

	for (i = 0; i < PopupsWhileAway.Length; i++)
	{
		// Now() starts again on every map: one from before a map change is too old.
		Age = class'XComCoop_Util'.static.Now() - PopupsWhileAwayTimes[i];
		if (Age < 0 || Age > class'XComCoop_Config'.default.ClientAwayPopupSeconds)
		{
			continue;
		}
		// An array element cannot be passed as an out parameter; copy it first.
		PropertySet = PopupsWhileAway[i];
		QueuePopupForClient(PropertySet);
	}
	PopupsWhileAway.Length = 0;
	PopupsWhileAwayTimes.Length = 0;
}

/// Host: sends a shown popup (or screen) once the changes it belongs to have gone out.
function QueuePopupForClient(const out X2StrategyGameRulesetDataStructures.DynamicPropertySet PropertySet)
{
	local CoopPopupData Popup;

	// The popup belongs to the changes up to now. The client shows it once they have arrived:
	// a popup is a short command and overtook the bigger update with its changes (28.11.2026,
	// a new point of interest showed 0 days because it was not in the client's campaign yet).
	Popup.HostIndex = `XCOMHISTORY.GetCurrentHistoryIndex();
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Popup.HostIndex, Popup.Data);
	WritePopup(PropertySet, Popup.Data);
	if (PopupsToSend.Length >= MAX_POPUPS)
	{
		PopupsToSend.Remove(0, 1);
	}
	PopupsToSend.AddItem(Popup);
	`log("Session: popup " $ PropertySet.PrimaryRoutingKey $ "/" $ PropertySet.SecondaryRoutingKey $ " queued for " $ OtherName()
		$ " at index " $ Popup.HostIndex $ ", " $ Popup.Data.Length $ " bytes" $ PopupDetails(PropertySet),, 'XComCoop');

	// The changes that led to the popup go first; MirrorSend or HandleMirrorAck sends it then.
	if (bMirrorDirty || bAwaitingMirrorAck || class'XComCoop_Timers'.static.IsScheduled(nameof(MirrorSend), self))
	{
		return;
	}
	SendPopups();
}

function SendPopups()
{
	local int i;

	if (!class'XComCoop_Util'.static.IsConnected())
	{
		return;
	}
	for (i = 0; i < PopupsToSend.Length; i++)
	{
		SendCommand(CMD_POPUP, PopupsToSend[i].Data);
	}
	PopupsToSend.Length = 0;
}

/// Client: a popup from the host; shown by ShowPendingPopups. First comes the host's history
/// index it belongs to, then the popup itself (WritePopup).
function HandlePopup(array<byte> RawParams)
{
	local CoopPopupData Popup;

	if (bIsHost || SessionState != eCoopState_InCampaign || RawParams.Length == 0)
	{
		return;
	}
	Popup.HostIndex = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	Popup.Data = RawParams;
	if (PopupsToShow.Length >= MAX_POPUPS)
	{
		PopupsToShow.Remove(0, 1);
	}
	PopupsToShow.AddItem(Popup);
}

/// Client: shows waiting popups the way the game shows its queued ones: only when the
/// game says it fits (XComPresentationLayerBase.IsPropertySetApplicableForDisplay), and only
/// once the update with the changes it belongs to has arrived (its HostIndex). In order: a
/// popup waits for the ones before it. Buttons only close the popup here; the host's game
/// handles what they do.
function ShowPendingPopups()
{
	local X2StrategyGameRulesetDataStructures.DynamicPropertySet PropertySet;
	local XComPresentationLayerBase Pres;
	local array<byte> Data;
	local bool bShown;
	local int i;

	if (PopupsToShow.Length == 0 || !bMirrorReady)
	{
		return;
	}
	if (ClientPostMissionScreensUp())
	{
		// On 06.12.2026 the client's game stopped answering, and then crashed, right after the host's game
		// showed a captured soldier and a new bond after a mission; the bond's popup comes at once, also
		// over the report and its scene here. Whether that was the cause is not known (the client's log
		// was not at hand). On the host they come after its own report and loot screen; here too now.
		return;
	}
	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres == none)
	{
		return;
	}
	for (i = 0; i < PopupsToShow.Length; i++)
	{
		if (PopupsToShow[i].HostIndex > SyncedIndex)
		{
			// Its changes are still on the way, and so are those of the popups after it.
			break;
		}
		Data = PopupsToShow[i].Data;
		if (!ReadPopup(Data, PropertySet))
		{
			PopupsToShow.Remove(i, 1);
			i--;
			continue;
		}
		if (PropertySet.PrimaryRoutingKey == SCREEN_ROUTING_KEY)
		{
			bShown = ShowHostScreen(XComHQPresentationLayer(Pres), PropertySet);
		}
		else
		{
			// The same button handler as on the host (a delegate cannot be sent).
			class'XComCoop_PopupCallbacks'.static.SetCallback(XComHQPresentationLayer(Pres), PropertySet);
			class'X2StrategyGameRulesetDataStructures'.static.AddDynamicBoolProperty(PropertySet, HOST_POPUP_KEY, true);
			// OnPopupShown tells the client's own popups from these.
			bShowingHostPopup = true;
			bShown = Pres.DisplayDynamicPopupImmediate(PropertySet);
			bShowingHostPopup = false;
		}
		if (bShown)
		{
			`log("Session: showed the host's popup " $ PropertySet.PrimaryRoutingKey $ "/" $ PropertySet.SecondaryRoutingKey
				$ " (host index " $ PopupsToShow[i].HostIndex $ ", here " $ SyncedIndex $ ")" $ PopupDetails(PropertySet),, 'XComCoop');
			PopupsToShow.Remove(i, 1);
			i--;
		}
	}
}

/// Client: one of the host's one-time screens (OnScreenShown), when the game would show a
/// queued popup (idle on the Avenger or the Geoscape). The copies here only show and close:
/// the host's game already did what the screen sets off. True when it is done with: shown, or
/// dropped because the campaign here lacks the object.
function bool ShowHostScreen(XComHQPresentationLayer HQPres, const out X2StrategyGameRulesetDataStructures.DynamicPropertySet PropertySet)
{
	local XComCoop_UIFactionPopup FactionPopup;
	local XComCoop_UIChosenEncountered ChosenScreen;
	local XComCoop_UIStrategyPolicy PolicyScreen;
	local XComCoop_UIAdventOperations DarkEventsScreen;
	local XComGameStateHistory History;
	local StateObjectReference Ref;

	if (HQPres == none || HQPres.ScreenStack == none || !HQPres.IsPropertySetApplicableForDisplay(PropertySet))
	{
		return false;
	}
	// The end of the month, in the host's order: the report, the Chosen, the Dark Events, then
	// the orders (below). Each copy only closes; the next one comes from the host.
	switch (PropertySet.SecondaryRoutingKey)
	{
	case 'UIResistanceReport':
		if (HQPres.ScreenStack.GetFirstInstanceOf(class'UIResistanceReport') == none)
		{
			HQPres.ScreenStack.Push(HQPres.Spawn(class'XComCoop_UIResistanceReport', HQPres), HQPres.Get3DMovie());
		}
		return true;
	case 'UIResistanceReport_ChosenEvents':
		if (HQPres.ScreenStack.GetFirstInstanceOf(class'UIResistanceReport_ChosenEvents') == none)
		{
			HQPres.ScreenStack.Push(HQPres.Spawn(class'XComCoop_UIResistanceReport_ChosenEvents', HQPres));
		}
		return true;
	case 'UIAdventOperations':
		if (HQPres.ScreenStack.GetFirstInstanceOf(class'UIAdventOperations') == none)
		{
			DarkEventsScreen = HQPres.Spawn(class'XComCoop_UIAdventOperations', HQPres);
			DarkEventsScreen.bResistanceReport = true;
			HQPres.ScreenStack.Push(DarkEventsScreen);
		}
		return true;
	}
	if (PropertySet.SecondaryRoutingKey == 'UIStrategyPolicy')
	{
		// Only while the host still has them open (CMD_ORDERS); otherwise it is too late.
		if (bHostOrdersOpen && HQPres.ScreenStack.GetFirstInstanceOf(class'UIStrategyPolicy') == none)
		{
			PolicyScreen = HQPres.Spawn(class'XComCoop_UIStrategyPolicy', HQPres);
			PolicyScreen.bResistanceReport = true;
			HQPres.ScreenStack.Push(PolicyScreen);
		}
		else
		{
			`log("Session: the host's Resistance Orders are closed already, or open here; not opening them",, 'XComCoop');
		}
		return true;
	}
	History = `XCOMHISTORY;
	Ref.ObjectID = class'X2StrategyGameRulesetDataStructures'.static.GetDynamicIntProperty(PropertySet, 'ObjectID');
	switch (PropertySet.SecondaryRoutingKey)
	{
	case 'UIFactionPopup':
		if (XComGameState_ResistanceFaction(History.GetGameStateForObjectID(Ref.ObjectID)) != none)
		{
			FactionPopup = HQPres.Spawn(class'XComCoop_UIFactionPopup', HQPres);
			FactionPopup.FactionRef = Ref;
			FactionPopup.bInfluenceIncreased = class'X2StrategyGameRulesetDataStructures'.static.GetDynamicBoolProperty(PropertySet, 'bFlag');
			HQPres.ScreenStack.Push(FactionPopup);
			return true;
		}
		break;
	case 'UIChosenEncountered':
		if (XComGameState_AdventChosen(History.GetGameStateForObjectID(Ref.ObjectID)) != none)
		{
			ChosenScreen = HQPres.Spawn(class'XComCoop_UIChosenEncountered', HQPres);
			ChosenScreen.ChosenRef = Ref;
			HQPres.ScreenStack.Push(ChosenScreen);
			return true;
		}
		break;
	case 'UISoldierIntroCinematic':
		if (!class'XComCoop_Config'.default.bClientShowsClassMovies)
		{
			`log("Session: skipped the host's class movie (bClientShowsClassMovies=false)",, 'XComCoop');
			return true;
		}
		if (XComGameState_Unit(History.GetGameStateForObjectID(Ref.ObjectID)) != none)
		{
			// Without a callback: on the host the promotion screen or the faction popup follows,
			// and the faction popup comes here on its own.
			HQPres.UISoldierIntroCinematic(class'X2StrategyGameRulesetDataStructures'.static.GetDynamicNameProperty(PropertySet, 'ClassName'), Ref, true);
			return true;
		}
		break;
	}
	`log("Session: dropped the host's screen " $ PropertySet.SecondaryRoutingKey $ ": object " $ Ref.ObjectID
		$ " is not in the campaign here",, 'XComCoop');
	return true;
}

// --- Phase 3: Resistance Orders -------------------------------------------------------------

/// Host (XComCoop_UIScreenForwarder): the Resistance Orders opened the way that allows changes,
/// at the end of the month (UIAdventOperations; the console command TestPolicyScreen does the
/// same). The client gets the same screen. What it changes there comes as requests
/// (XComCoop_Requests.ChangeCard) until the host is done; the host's Continue puts all of the
/// orders into play.
function OnOrdersOpened()
{
	if (!bIsHost || SessionState != eCoopState_InCampaign || bClientLoading || bClientMission)
	{
		return;
	}
	SendOrders(true);
	OnScreenShown('UIStrategyPolicy', 0);
}

/// Host: the orders screen closed.
function OnOrdersClosed()
{
	if (!bIsHost || SessionState != eCoopState_InCampaign)
	{
		return;
	}
	SendOrders(false);
}

function SendOrders(bool bOpen)
{
	local array<byte> Params;

	if (!class'XComCoop_Util'.static.IsConnected())
	{
		return;
	}
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(bOpen, Params);
	SendCommand(CMD_ORDERS, Params);
	`log("Session: told " $ OtherName() $ " that the Resistance Orders are " $ (bOpen ? "open" : "closed"),, 'XComCoop');
}

/// Client: the host's Resistance Orders opened or closed. When they close, the copy here
/// closes too: changes made after that would come too late.
function HandleOrders(array<byte> RawParams)
{
	local XComPresentationLayerBase Pres;
	local UIScreen Screen;

	if (bIsHost || RawParams.Length == 0)
	{
		return;
	}
	bHostOrdersOpen = class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	`log("Session: " $ OtherName() $ "'s Resistance Orders are " $ (bHostOrdersOpen ? "open" : "closed"),, 'XComCoop');
	if (bHostOrdersOpen)
	{
		return;
	}
	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres == none || Pres.ScreenStack == none)
	{
		return;
	}
	Screen = Pres.ScreenStack.GetFirstInstanceOf(class'XComCoop_UIStrategyPolicy');
	if (Screen != none)
	{
		Screen.CloseScreen();
		Pres.NotifyBanner(strOrdersTitle, class'UIUtilities_Image'.const.EventQueue_Resistance,
			Repl(strOrdersClosed, "%PLAYER", OtherName()), "", eUIState_Normal);
	}
}

// --- Phase 3, step 4: the soft lock on soldiers ---------------------------------------------------
//
// DESIGN.md, chapter 3: a soldier being edited gets a soft lock, so the other player sees that it
// is in use. Each side tells the other which soldier its player has open in the Armory or the
// customization screens (CMD_LOCK). Whoever opens the same one gets a line at the top and a
// notice. Nothing is refused for it: what both change goes through the host, first come, first
// served. Only dismissing a soldier the host has open is refused (XComCoop_Requests.DismissSoldier).

/// Both, on the mirroring timers (MirrorClock, MirrorGuard). A soldier left open without anything
/// happening (opened, another screen, changed) for SoldierSoftLockTimeoutSeconds no longer counts.
function UpdateSoftLock()
{
	local XComPresentationLayerBase Pres;
	local XComGameState_Unit Unit;
	local string Signature;
	local float Idle;
	local int OpenID, Wanted;

	if (SessionState != eCoopState_InCampaign || bClientLoading || (!bIsHost && !bMirrorReady) || !class'XComCoop_Util'.static.IsConnected())
	{
		return;
	}
	OpenID = class'XComCoop_Requests'.static.OpenSoldierID();
	Signature = string(OpenID);
	if (OpenID != 0)
	{
		Unit = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(OpenID));
		if (Unit != none && Unit.GetParentGameState() != none)
		{
			Signature $= "/" $ Unit.GetParentGameState().HistoryIndex;
		}
		Pres = class'XComCoop_Util'.static.GetPres();
		if (Pres != none && Pres.ScreenStack != none && Pres.ScreenStack.GetCurrentScreen() != none)
		{
			Signature $= "/" $ Pres.ScreenStack.GetCurrentScreen().Class.Name;
		}
	}
	// Now() starts again at 0 on every map, so a negative time counts as something new.
	Idle = class'XComCoop_Util'.static.Now() - LockActiveSince;
	if (Signature != LockSignature || Idle < 0)
	{
		LockSignature = Signature;
		LockActiveSince = class'XComCoop_Util'.static.Now();
		Idle = 0;
	}
	Wanted = OpenID;
	if (OpenID != 0 && Idle > class'XComCoop_Config'.default.SoldierSoftLockTimeoutSeconds)
	{
		Wanted = 0;
	}
	if (Wanted != LockSentID)
	{
		SendLock(Wanted);
	}
	UpdateLockBanner(OpenID);
}

function SendLock(int UnitID)
{
	local array<byte> Params;

	LockSentID = UnitID;
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(UnitID, Params);
	SendCommand(CMD_LOCK, Params);
	`log("Session: told " $ OtherName() $ " which soldier is open here: "
		$ (UnitID != 0 ? class'XComCoop_Requests'.static.UnitName(UnitID) $ " (" $ UnitID $ ")" : "none"),, 'XComCoop');
}

/// Both: the soldier the other player has open now (0: none).
function HandleLock(array<byte> RawParams)
{
	if (RawParams.Length == 0)
	{
		return;
	}
	OtherLockID = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	`log("Session: " $ OtherName() $ " has open: "
		$ (OtherLockID != 0 ? class'XComCoop_Requests'.static.UnitName(OtherLockID) $ " (" $ OtherLockID $ ")" : "no soldier"),, 'XComCoop');
	UpdateLockBanner(class'XComCoop_Requests'.static.OpenSoldierID());
}

/// Both: while this player has the soldier open that the other player has open too, a line at
/// the top of the Avenger HUD, and once a notice. The line belongs to the HUD and is looked up by
/// name; the session keeps no reference to it.
function UpdateLockBanner(int OpenID)
{
	local XComHQPresentationLayer HQPres;
	local UIText Banner;
	local string Text, Who;

	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres == none || HQPres.m_kAvengerHUD == none)
	{
		return;
	}
	Banner = UIText(HQPres.m_kAvengerHUD.GetChildByName(LOCK_BANNER_NAME, false));
	if (OpenID == 0 || OpenID != OtherLockID)
	{
		if (Banner != none)
		{
			Banner.Remove();
		}
		LockNoticeShownFor = 0;
		return;
	}
	Who = class'XComCoop_Requests'.static.UnitName(OpenID);
	Text = Repl(Repl(strLockBanner, "%PLAYER", OtherName()), "%SOLDIER", Who);
	Text = class'UIUtilities_Text'.static.AlignCenter(class'UIUtilities_Text'.static.GetColoredText(Text, eUIState_Warning));
	if (Banner == none)
	{
		Banner = HQPres.m_kAvengerHUD.Spawn(class'UIText', HQPres.m_kAvengerHUD);
		Banner.InitText(LOCK_BANNER_NAME);
		Banner.AnchorTopCenter();
		Banner.SetWidth(WATCH_BANNER_WIDTH);
		Banner.SetPosition(-WATCH_BANNER_WIDTH / 2, LOCK_BANNER_Y);
		Banner.SetHtmlText(Text);
	}
	else if (Banner.HtmlText != Text)
	{
		Banner.SetHtmlText(Text);
	}
	if (LockNoticeShownFor != OpenID)
	{
		LockNoticeShownFor = OpenID;
		HQPres.NotifyBanner(strLockTitle, class'UIUtilities_Image'.const.EventQueue_Resistance,
			Repl(Repl(strLockNotice, "%PLAYER", OtherName()), "%SOLDIER", Who), "", eUIState_Warning);
	}
}

function RemoveLockBanner()
{
	local XComHQPresentationLayer HQPres;
	local UIPanel Banner;

	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres == none || HQPres.m_kAvengerHUD == none)
	{
		return;
	}
	Banner = HQPres.m_kAvengerHUD.GetChildByName(LOCK_BANNER_NAME, false);
	if (Banner != none)
	{
		Banner.Remove();
	}
}

/// For the log, on both sides: the game time here, and for a point of interest the hours of
/// scanning left (27.11.2026 a new one showed 5 days on the host and 0 on the client).
static function string PopupDetails(const out X2StrategyGameRulesetDataStructures.DynamicPropertySet PropertySet)
{
	local XComGameState_PointOfInterest POIState;
	local X2StrategyGameRulesetDataStructures.TDateTime Now;
	local string Result;
	local int POIID;

	Now = class'XComGameState_GeoscapeEntity'.static.GetCurrentTime();
	Result = " (time " $ Now.m_iYear $ "-" $ Now.m_iMonth $ "-" $ Now.m_iDay $ " " $ int(Now.m_fTime) $ "s";
	POIID = class'X2StrategyGameRulesetDataStructures'.static.GetDynamicIntProperty(PropertySet, 'POIRef');
	if (POIID > 0)
	{
		POIState = XComGameState_PointOfInterest(`XCOMHISTORY.GetGameStateForObjectID(POIID));
		Result $= POIState == none
			? ", POI " $ POIID $ " not in the history"
			: ", POI " $ POIID $ " scan hours left " $ POIState.GetNumScanHoursRemaining() $ " complete=" $ POIState.IsScanComplete();
	}
	return Result $ ")";
}

/// CMD_POPUP wire format, after the host's history index (OnPopupShown): routing keys,
/// display flags, then the properties (recursive). The callback cannot be sent; the client
/// looks it up by the popup's name (XComCoop_PopupCallbacks).
static function WritePopup(const out X2StrategyGameRulesetDataStructures.DynamicPropertySet PropertySet, out array<byte> Data)
{
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(PropertySet.PrimaryRoutingKey), Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(PropertySet.SecondaryRoutingKey), Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(PropertySet.bDisplayImmediate, Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(PropertySet.bDisplayOnAvengerSideViewIdle, Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(PropertySet.bDisplayOnGeoscapeIdle, Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(PropertySet.bDisplayInTacticalIdle, Data);
	WriteProperties(PropertySet.DynamicProperties, Data);
}

static function WriteProperties(const out array<X2StrategyGameRulesetDataStructures.DynamicProperty> Properties, out array<byte> Data)
{
	local array<X2StrategyGameRulesetDataStructures.DynamicProperty> Nested;
	local int i;

	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Properties.Length, Data);
	for (i = 0; i < Properties.Length; i++)
	{
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Properties[i].Key), Data);
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Properties[i].ValueName), Data);
		class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Properties[i].ValueInt, Data);
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Properties[i].ValueFloat), Data);
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(Properties[i].ValueString, Data);
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Properties[i].ValueVector.X), Data);
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Properties[i].ValueVector.Y), Data);
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Properties[i].ValueVector.Z), Data);
		// An array element cannot be passed as an out parameter; copy it first.
		Nested = Properties[i].ValueArray;
		WriteProperties(Nested, Data);
	}
}

/// Reads what WritePopup wrote. Data is consumed. False if the data is cut short.
static function bool ReadPopup(out array<byte> Data, out X2StrategyGameRulesetDataStructures.DynamicPropertySet PropertySet)
{
	local X2StrategyGameRulesetDataStructures.DynamicPropertySet Empty;

	PropertySet = Empty;
	if (Data.Length == 0) return false;
	PropertySet.PrimaryRoutingKey = name(class'XComGameStateNetworkManager'.static.GetCommandParam_String(Data));
	if (Data.Length == 0) return false;
	PropertySet.SecondaryRoutingKey = name(class'XComGameStateNetworkManager'.static.GetCommandParam_String(Data));
	if (Data.Length == 0) return false;
	PropertySet.bDisplayImmediate = class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(Data);
	if (Data.Length == 0) return false;
	PropertySet.bDisplayOnAvengerSideViewIdle = class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(Data);
	if (Data.Length == 0) return false;
	PropertySet.bDisplayOnGeoscapeIdle = class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(Data);
	if (Data.Length == 0) return false;
	PropertySet.bDisplayInTacticalIdle = class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(Data);
	return ReadProperties(Data, PropertySet.DynamicProperties);
}

static function bool ReadProperties(out array<byte> Data, out array<X2StrategyGameRulesetDataStructures.DynamicProperty> Properties)
{
	local X2StrategyGameRulesetDataStructures.DynamicProperty Property;
	local array<X2StrategyGameRulesetDataStructures.DynamicProperty> Nested;
	local int Count, i;

	Properties.Length = 0;
	if (Data.Length == 0) return false;
	Count = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Data);
	for (i = 0; i < Count; i++)
	{
		if (Data.Length == 0) return false;
		Property.Key = name(class'XComGameStateNetworkManager'.static.GetCommandParam_String(Data));
		Property.ValueName = name(class'XComGameStateNetworkManager'.static.GetCommandParam_String(Data));
		Property.ValueInt = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Data);
		Property.ValueFloat = float(class'XComGameStateNetworkManager'.static.GetCommandParam_String(Data));
		Property.ValueString = class'XComGameStateNetworkManager'.static.GetCommandParam_String(Data);
		Property.ValueVector.X = float(class'XComGameStateNetworkManager'.static.GetCommandParam_String(Data));
		Property.ValueVector.Y = float(class'XComGameStateNetworkManager'.static.GetCommandParam_String(Data));
		Property.ValueVector.Z = float(class'XComGameStateNetworkManager'.static.GetCommandParam_String(Data));
		if (!ReadProperties(Data, Nested))
		{
			return false;
		}
		Property.ValueArray = Nested;
		Properties.AddItem(Property);
	}
	return true;
}

// --- Phase 2: "watching" banner on the client --------------------------------------------------

/// Client: a line at the top of the Avenger HUD so it is clear this is the host's campaign.
/// The banner belongs to the HUD screen and is looked up by name; the session keeps no
/// reference to it.
function UpdateWatchBanner()
{
	local XComHQPresentationLayer HQPres;
	local UIText Banner;
	local string Text;

	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres == none || HQPres.m_kAvengerHUD == none)
	{
		return;
	}
	if (bConnectionLost)
	{
		Text = Repl(strWatchBannerLost, "%PLAYER", OtherName());
	}
	else
	{
		Text = Repl(bHostInMission ? strWatchBannerMission : strWatchBanner, "%PLAYER", OtherName());
	}
	Text = class'UIUtilities_Text'.static.AlignCenter(class'UIUtilities_Text'.static.GetColoredText(Text, eUIState_Warning));
	Banner = UIText(HQPres.m_kAvengerHUD.GetChildByName(WATCH_BANNER_NAME, false));
	if (Banner == none)
	{
		if (!HQPres.m_kAvengerHUD.bIsInited)
		{
			// The HUD is still being made (the Avenger is loading); a line put on it now may never show.
			return;
		}
		Banner = HQPres.m_kAvengerHUD.Spawn(class'UIText', HQPres.m_kAvengerHUD);
		Banner.InitText(WATCH_BANNER_NAME);
		Banner.AnchorTopCenter();
		Banner.SetWidth(WATCH_BANNER_WIDTH);
		Banner.SetPosition(-WATCH_BANNER_WIDTH / 2, WATCH_BANNER_Y);
		Banner.SetHtmlText(Text);
		WatchBannerWaits = 0;
		`log("Session: the line that says whose campaign this is, is on the Avenger's HUD",, 'XComCoop');
		return;
	}
	if (!Banner.bIsInited)
	{
		// On 05.12.2026 the line was missing after the client came back from a mission, while everything
		// else worked; why is not known. A line that never comes to life is taken off and made again.
		WatchBannerWaits++;
		if (WatchBannerWaits >= WATCH_BANNER_MAX_WAITS)
		{
			`log("Session: the line that says whose campaign this is never came up; making it again",, 'XComCoop');
			WatchBannerWaits = 0;
			Banner.Remove();
		}
		return;
	}
	WatchBannerWaits = 0;
	if (Banner.HtmlText != Text)
	{
		Banner.SetHtmlText(Text);
	}
	if (!Banner.bIsVisible)
	{
		Banner.Show();
	}
}

function RemoveWatchBanner()
{
	local XComHQPresentationLayer HQPres;
	local UIPanel Banner;

	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	if (HQPres == none || HQPres.m_kAvengerHUD == none)
	{
		return;
	}
	Banner = HQPres.m_kAvengerHUD.GetChildByName(WATCH_BANNER_NAME, false);
	if (Banner != none)
	{
		Banner.Remove();
	}
}

/// Client: redraws the screen on top of the stack, at most once every
/// OpenScreenRefreshSeconds (the guard timer catches up on a skipped one). Each screen
/// type has its own redraw function; the ones listed cover the main strategy screens
/// through inheritance. Other screens show changes when they are opened again.
function RefreshOpenScreen()
{
	local XComPresentationLayerBase Pres;
	local UIScreen Screen;
	local float Elapsed;

	// Now() starts again at 0 on every map, so a negative time counts as long ago.
	Elapsed = class'XComCoop_Util'.static.Now() - LastScreenRefresh;
	if (!bScreenRefreshPending || (Elapsed >= 0 && Elapsed < class'XComCoop_Config'.default.OpenScreenRefreshSeconds))
	{
		return;
	}
	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres == none || Pres.ScreenStack == none)
	{
		return;
	}
	bScreenRefreshPending = false;
	LastScreenRefresh = class'XComCoop_Util'.static.Now();
	Screen = Pres.ScreenStack.GetCurrentScreen();
	if (XComHQPresentationLayer(Pres) != none)
	{
		RefreshHUD(XComHQPresentationLayer(Pres), Screen);
	}

	// The inventory screens under the top one too: a popup on top (the host's "item received"
	// for the client's Black Market buy) left the storage below with the old list (01.12.2026).
	RefreshInventoriesBelow(Pres, Screen);

	// Research, Proving Ground, Black Market, class choice, Engineering builds, storage
	if (UIInventory(Screen) != none)
	{
		RefreshInventoryScreen(UIInventory(Screen));
	}
	// Phase 5, step 6: the copy of the host's squad select: the squad as the host has it now.
	else if (XComCoop_UISquadSelect(Screen) != none)
	{
		XComCoop_UISquadSelect(Screen).RefreshFromCampaign();
	}
	else if (UIArmory_Loadout(Screen) != none)
	{
		RefreshLoadoutScreen(UIArmory_Loadout(Screen));
	}
	else if (UIArmory(Screen) != none)
	{
		UIArmory(Screen).PopulateData();
		RefreshArmoryPawn(UIArmory(Screen));
	}
	// Customization: the other player's change to the same soldier, at once.
	else if (UICustomize(Screen) != none)
	{
		RefreshCustomizeScreen(UICustomize(Screen));
	}
	else if (UIPersonnel(Screen) != none)
	{
		UIPersonnel(Screen).RefreshData();
	}
	// Labs, Power Core, Infirmary and the other rooms
	else if (UIFacility(Screen) != none)
	{
		UIFacility(Screen).RealizeFacility();
	}
	else if (UIResistance(Screen) != none)
	{
		UIResistance(Screen).UpdateData();
	}
	// The Resistance Orders, also the other player's cards; not while a card is being dragged.
	else if (UIStrategyPolicy(Screen) != none && !UIStrategyPolicy(Screen).bDragging)
	{
		UIStrategyPolicy(Screen).RefreshAllDecks();
	}
	// The Dark Events, also one the other player revealed.
	else if (UIAdventOperations(Screen) != none)
	{
		UIAdventOperations(Screen).BuildScreen();
	}
	// Covert actions: the soldiers the other player put in the slots, and the action once it has started.
	// On 06.12.2026 the host's screen kept showing empty slots while the client chose its soldiers.
	else if (UICovertActions(Screen) != none)
	{
		UICovertActions(Screen).UpdateData();
	}
}

/// Both (phase 3, step 4): the loadout screen's lists, and the soldier's figure with what it
/// carries when it looks different (the other player equipped something). Not when only the
/// version changed: the client's own change, replaced by the host's identical one, made the
/// soldier stand in a T-pose for a moment (01.12.2026). A new figure on every redraw would also
/// flicker while the host scans.
function RefreshLoadoutScreen(UIArmory_Loadout Screen)
{
	local XComGameState_Unit Unit;
	local string Signature;

	Unit = Screen.GetUnit();
	if (Unit == none)
	{
		return;
	}
	Signature = UnitLookSignature(Unit);
	Screen.UpdateData(Signature != LastLoadoutSignature && SignatureUnit(Signature) == SignatureUnit(LastLoadoutSignature));
	LastLoadoutSignature = Signature;
}

/// Both: the soldier's figure in the other Armory screens (the soldier's main menu, promotion),
/// which only drew a weapon change when the soldier was opened again (01.12.2026).
function RefreshArmoryPawn(UIArmory Screen)
{
	local XComGameState_Unit Unit;
	local string Signature;

	// This one shows a weapon, not the soldier.
	if (UIArmory_WeaponUpgrade(Screen) != none)
	{
		return;
	}
	Unit = Screen.GetUnit();
	if (Unit == none || Screen.ActorPawn == none)
	{
		return;
	}
	Signature = UnitLookSignature(Unit);
	// Another soldier than last time: the screen drew it itself when the player switched.
	if (Signature != LastLoadoutSignature && SignatureUnit(Signature) == SignatureUnit(LastLoadoutSignature))
	{
		Screen.ReleasePawn(true);
		Screen.CreateSoldierPawn();
	}
	LastLoadoutSignature = Signature;
}

/// The soldier a UnitLookSignature is about.
static function string SignatureUnit(string Signature)
{
	local int Slash;

	Slash = InStr(Signature, "/");
	return Slash < 0 ? Signature : Left(Signature, Slash);
}

/// Both: the customization screens change the soldier's object in place while the player
/// browses, and keep the one they started with (XComCharacterCustomization.Unit). A change of the
/// other player's to the same soldier came as a new object and was not shown, and leaving the
/// screen would have saved the old look over it. When it differs, the customization goes on
/// with the newest object: Refresh with that object as the "previous" one saves nothing, then
/// draws the figure again.
function RefreshCustomizeScreen(UICustomize Screen)
{
	local XComCharacterCustomization CustomizeManager;
	local XComGameState_Unit Latest;

	CustomizeManager = Screen.Movie.Pres.GetCustomizeManager();
	if (CustomizeManager == none || CustomizeManager.Unit == none)
	{
		return;
	}
	Latest = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(CustomizeManager.UnitRef.ObjectID));
	if (Latest == none || Latest == CustomizeManager.Unit)
	{
		return;
	}
	if (UnitLookSignature(Latest) == UnitLookSignature(CustomizeManager.Unit))
	{
		return;
	}
	Say("Session: " $ class'XComCoop_Requests'.static.UnitName(Latest.ObjectID) $ " was changed by " $ OtherName()
		$ " while being customized here; showing that");
	CustomizeManager.Refresh(Latest, Latest);
	Screen.UpdateData();
}

/// Both: what of a soldier shows on screen: the look, the names and what it carries (with the
/// weapons' upgrades). Equal for two versions that look the same.
static function string UnitLookSignature(XComGameState_Unit Unit)
{
	local array<XComGameState_Item> Items;
	local array<name> Upgrades;
	local array<string> Values;
	local string Result;
	local int i, j;

	Result = string(Unit.ObjectID) $ "/" $ Unit.GetRank() $ "/" $ Unit.GetSoldierClassTemplateName()
		$ "/" $ Unit.SafeGetCharacterFirstName() $ "/" $ Unit.SafeGetCharacterLastName() $ "/" $ Unit.SafeGetCharacterNickName()
		$ "/" $ Unit.GetCountry();
	class'XComCoop_Requests'.static.AppearanceToValues(Unit.kAppearance, Values);
	for (i = 0; i < Values.Length; i++)
	{
		Result $= "," $ Values[i];
	}
	Items = Unit.GetAllInventoryItems();
	for (i = 0; i < Items.Length; i++)
	{
		Result $= "|" $ int(Items[i].InventorySlot) $ ":" $ Items[i].GetMyTemplateName();
		Upgrades = Items[i].GetMyWeaponUpgradeTemplateNames();
		for (j = 0; j < Upgrades.Length; j++)
		{
			Result $= "+" $ Upgrades[j];
		}
	}
	return Result;
}

/// Both: remembers how the soldier open in the Armory looks before a change from the other
/// player comes in, so the figure is only drawn again if that change shows.
function NoteDrawnSoldier()
{
	local XComPresentationLayerBase Pres;
	local UIArmory Screen;
	local XComGameState_Unit Unit;

	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres == none || Pres.ScreenStack == none)
	{
		return;
	}
	Screen = UIArmory(Pres.ScreenStack.GetCurrentScreen());
	if (Screen == none)
	{
		return;
	}
	Unit = Screen.GetUnit();
	if (Unit != none)
	{
		LastLoadoutSignature = UnitLookSignature(Unit);
	}
}

/// Both: the inventory-style screens below the top one get the HQ as it is now, too.
function RefreshInventoriesBelow(XComPresentationLayerBase Pres, UIScreen Top)
{
	local int i;

	for (i = 0; i < Pres.ScreenStack.Screens.Length; i++)
	{
		if (Pres.ScreenStack.Screens[i] != Top && UIInventory(Pres.ScreenStack.Screens[i]) != none)
		{
			RefreshInventoryScreen(UIInventory(Pres.ScreenStack.Screens[i]));
		}
	}
}

/// Both: the inventory-style screens read the HQ once, when they open (UIInventory.XComHQ),
/// and build their lists from it, so PopulateData alone drew the old lists again (28.11.2026,
/// the host's storage did not show the item the client had made until it was opened again).
/// Each gets the HQ as it is now and builds its list again; the row the player had stays
/// selected.
function RefreshInventoryScreen(UIInventory Screen)
{
	local UISimpleCommodityScreen CommodityScreen;
	local UIInventory_BuildItems BuildScreen;
	local int Selected;

	Selected = Screen.List != none ? Screen.List.SelectedIndex : INDEX_NONE;
	Screen.XComHQ = class'UIUtilities_Strategy'.static.GetXComHQ(true);
	CommodityScreen = UISimpleCommodityScreen(Screen);
	BuildScreen = UIInventory_BuildItems(Screen);
	if (UIBlackMarket_Buy(Screen) != none)
	{
		// Not its GetItems: that changes the campaign (tech rushes) and closes the screen when
		// nothing is left. This is the list it reads.
		CommodityScreen.arrItems = UIBlackMarket_Buy(Screen).GetMarket().GetForSaleList();
		CommodityScreen.PopulateData();
	}
	else if (UIChooseResearch(Screen) != none || UIChooseProject(Screen) != none || UIChooseClass(Screen) != none)
	{
		// Their GetItems only read the campaign.
		CommodityScreen.GetItems();
		CommodityScreen.PopulateData();
	}
	else if (BuildScreen != none && BuildScreen.SelectedTab != INDEX_NONE)
	{
		BuildScreen.PopulateGameData();
		BuildScreen.SwitchTab(BuildScreen.SelectedTab, true);
	}
	else
	{
		Screen.PopulateData();
	}
	if (Selected > 0 && Screen.List != none && Selected < Screen.List.ItemCount)
	{
		Screen.List.SetSelectedIndex(Selected);
	}
}

/// Client: the parts of the Avenger HUD that the game only redraws when a screen gets focus
/// (UIStrategyScreenListener) or when its own code changed something. The same calls, for
/// the screen the player looks at: the event list (research, builds, ...), the to-do icons,
/// the objectives, the shortcut bar and its open list, and on the Geoscape its HUD (doom
/// meter, dark events) and the mission tray.
function RefreshHUD(XComHQPresentationLayer HQPres, UIScreen Screen)
{
	local UIAvengerHUD AvengerHUD;
	local UIStrategyMap StrategyMap;
	local XComGameState_HeadquartersAlien AlienHQ;
	local string MissionTray;

	AvengerHUD = HQPres.m_kAvengerHUD;
	if (AvengerHUD == none || Screen == none)
	{
		return;
	}
	StrategyMap = UIStrategyMap(Screen);
	if (UIFacilityGrid(Screen) != none)
	{
		AvengerHUD.ShowEventQueue(false);
		AvengerHUD.ToDoWidget.UpdateCategories();
		RefreshObjectives(HQPres);
	}
	else if (StrategyMap != none)
	{
		AlienHQ = XComGameState_HeadquartersAlien(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_HeadquartersAlien', true));
		if (AlienHQ != none && AlienHQ.bHasSeenDoomMeter)
		{
			// Also shows the event list, expanded, as on the host.
			StrategyMap.StrategyMapHUD.UpdateData();
		}
		else
		{
			// UpdateData would write "doom meter seen", which the client then rolls back, and
			// again on the next redraw. The host's own Geoscape sets it soon enough.
			AvengerHUD.ShowEventQueue(true);
		}
		AvengerHUD.ToDoWidget.UpdateCategories();
		RefreshObjectives(HQPres);
		// The mission tray animates in and the dark events button is built anew on every
		// call, so both only when their missions, scan sites or dark events changed.
		MissionTray = MissionTraySignature(AlienHQ);
		if (MissionTray != LastMissionTray)
		{
			LastMissionTray = MissionTray;
			StrategyMap.UpdateMissions();
			StrategyMap.UpdateDarkEvents();
		}
	}
	if (AvengerHUD.Shortcuts != none && AvengerHUD.Shortcuts.bIsVisible)
	{
		AvengerHUD.Shortcuts.UpdateCategories();
		if (AvengerHUD.Shortcuts.List != none && AvengerHUD.Shortcuts.List.bIsVisible && AvengerHUD.Shortcuts.CurrentCategory >= 0)
		{
			// Rebuilds the open list (keeps the selection), as entering a room does.
			AvengerHUD.Shortcuts.ShowList(AvengerHUD.Shortcuts.CurrentCategory);
		}
	}
}

/// The objectives list on the Avenger and the Geoscape, unless the game is busy with
/// something that hides it (UIStrategyScreenListener.RealizeObjectives).
static function RefreshObjectives(XComHQPresentationLayer HQPres)
{
	local XComGameState_ObjectivesList ObjectiveList;

	if (HQPres.m_kAvengerHUD.Objectives == none || HQPres.NonInterruptiveEventsOccurring())
	{
		return;
	}
	foreach `XCOMHISTORY.IterateByClassType(class'XComGameState_ObjectivesList', ObjectiveList)
	{
		break;
	}
	HQPres.m_kAvengerHUD.Objectives.RefreshObjectivesDisplay(ObjectiveList);
}

/// The available missions and scan sites, as UIStrategyMap.UpdateMissions lists them, and
/// the dark events in play.
static function string MissionTraySignature(XComGameState_HeadquartersAlien AlienHQ)
{
	local XComGameState_MissionSite Mission;
	local XComGameState_HeadquartersXCom XComHQ;
	local array<XComGameState_ScanningSite> ScanSites;
	local string Signature;
	local int i;

	foreach `XCOMHISTORY.IterateByClassType(class'XComGameState_MissionSite', Mission)
	{
		if (Mission.Available)
		{
			Signature $= "m" $ Mission.ObjectID;
		}
	}
	XComHQ = XComGameState_HeadquartersXCom(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_HeadquartersXCom', true));
	if (XComHQ != none)
	{
		ScanSites = XComHQ.GetAvailableScanningSites();
		for (i = 0; i < ScanSites.Length; i++)
		{
			Signature $= "s" $ ScanSites[i].ObjectID;
		}
	}
	if (AlienHQ != none)
	{
		for (i = 0; i < AlienHQ.ActiveDarkEvents.Length; i++)
		{
			Signature $= "d" $ AlienHQ.ActiveDarkEvents[i].ObjectID;
		}
	}
	return Signature;
}

/// True when the strategy game has finished loading and runs normally.
static function bool IsStrategyRunning()
{
	local XComHeadquartersGame HQGame;

	HQGame = XComHeadquartersGame(class'WorldInfo'.static.GetWorldInfo().Game);
	return HQGame != none && HQGame.GetGameCore() != none && HQGame.GetGameCore().IsInState('Headquarters');
}

// --- SessionState ----------------------------------------------------------------------------

function SetState(ECoopSessionState NewState)
{
	SessionState = NewState;
	if (NewState != eCoopState_SendingCampaign && CampaignParts.Length > 0)
	{
		// The copy to send lost parts again from is kept only while the whole campaign or mission is on its way.
		CampaignParts.Length = 0;
		PartsQueuedUpTo = 0;
	}
	if (NewState != eCoopState_InCampaign && (bGeoscapeRequestWaiting || ClientWaitingRequestId != 0))
	{
		// A flight or scan that waited for the host's Geoscape only goes while both are in the campaign.
		Say("Session: nothing waits for the Geoscape any more");
		ForgetGeoscapeWait();
	}
	Say("Session: state " $ StateName());
	NotifyChanged();
}

function string StateName()
{
	return string(GetEnum(Enum'ECoopSessionState', SessionState));
}

function string OtherName()
{
	return OtherPlayerName != "" ? class'XComCoop_Util'.static.DisplayName(OtherPlayerName) : strSomeone;
}

function Fail(string Reason)
{
	Problems.AddItem(Reason);
	SetState(eCoopState_Failed);
}

function Reset()
{
	local UniqueNetId EmptyId;

	SessionState = eCoopState_Idle;
	// The session is over (AddNetDelegates turns them on again for the next).
	SetNetLog(false);
	CampaignParts.Length = 0;
	CampaignRepairRounds = 0;
	CampaignRepairUpTo = 0;
	PartsQueuedUpTo = 0;
	RepairAsks = 0;
	RepairAskedWait = 0;
	bIsHost = false;
	bHosting = false;
	bCompatSent = false;
	HostId = EmptyId;
	bOverIP = false;
	HostAddress = "";
	OtherPlayerName = "";
	Problems.Length = 0;
	Warnings.Length = 0;
	Notices.Length = 0;
	ConnectAttemptsLeft = 0;
	SentFingerprint = "";
	CampaignSendTime = 0;
	ExpectedFingerprint = "";
	ReceivedFingerprint = "";
	ReceivedHistoryIndex = 0;
	CampaignSentIndex = 0;
	bClientLoading = false;
	bMirrorDirty = false;
	bAwaitingMirrorAck = false;
	MirrorSendTime = 0;
	MirrorSentFingerprint = "";
	MirrorSent = 0;
	MirrorResyncs = 0;
	SyncedIndex = 0;
	bMirrorReady = false;
	MirrorReceived = 0;
	MirrorRolledBack = 0;
	ClockYear = 0;
	ClockMonth = 0;
	ClockDay = 0;
	ClockSecond = 0;
	ClockScale = 0;
	bShowingHostScan = false;
	bScanSoundPlayed = false;
	ClockReceivedAt = 0;
	ShownClock.m_iYear = 0;
	bHaveHostClock = false;
	MoversInFlight.Length = 0;
	MoverTracks.Length = 0;
	bMoverPlayback = false;
	MoverPlaybackTime = 0;
	MoverNewestHostTime = 0;
	PopupsToSend.Length = 0;
	PopupsToShow.Length = 0;
	bHostInMission = false;
	bResendOnRejoin = false;
	bResendWhenReady = false;
	bShowingHostPopup = false;
	bLoggedGeoscapeFreeze = false;
	RoomMapsSwappedTo.Length = 0;
	bHostOrdersOpen = false;
	bExecutingRequest = false;
	ClientRequestPopups.Length = 0;
	FlightRequestedAt = 0;
	LockSentID = 0;
	LockSignature = "";
	LockActiveSince = 0;
	OtherLockID = 0;
	LockNoticeShownFor = 0;
	LastLoadoutSignature = "";
	MissionSquad.Length = 0;
	bClientMission = false;
	ClientMissionBaseIndex = 0;
	ClientMissionID = 0;
	MirrorAckIndex = 0;
	bAdoptingClientCampaign = false;
	HostReplay.Length = 0;
	HostReplayLost = 0;
	bWaitingForQueuedRequests = false;
	HostGeoscapeCheckedUntil = 0;
	LastHeardAt = 0;
	bSilenceLogged = false;
	HistoryWaitSeconds = 0;
	bTakingDownDead = false;
	bQuietConnecting = false;
	QuietAttemptsLeft = 0;
	bClosedConnectionCleared = false;
	bConnectionLost = false;
	bOtherSaidBye = false;
	bClosedUnderReview = false;
	ClosedNoticedAt = 0;
	bClosedSilenceSeen = false;
	bHostAloneSeen = false;
	bClosedSeen = false;
	LastClosedIdx = 0;
	LastClosedAt = 0;
	StrayConnectionsClosed = 0;
	StateBeforeChecking = eCoopState_Idle;
	SendingCommand = "";
	SendingCommandBytes = 0;
	PartTransfersSent = 0;
	PartTransfer = 0;
	PartCommand = "";
	PartNext = -1;
	PartBuffer.Length = 0;
	bShowingHostFlight = false;
	HeldProjectIDs.Length = 0;
	HeldProjectVersions.Length = 0;
	HeldProjectHours.Length = 0;
	bMissionAsked = false;
	MissionAskedAt = 0;
	bLocalMission = false;
	bReturningFromMission = false;
	QueuedRequests.Length = 0;
	PendingRefusals.Length = 0;
	FlushedIds.Length = 0;
	FlushedLabels.Length = 0;
	RequestsSent = 0;
	RequestsDone = 0;
	PendingUntil = 0;
	PendingSince = 0;
	LastRequestSentAt = 0;
	ExaminedUntil = 0;
	bScreenRefreshPending = false;
	LastScreenRefresh = 0;
	LastMissionTray = "";
	LastUndoNotice = 0;
	LastReasonNotice = '';
	LastReasonNoticeAt = 0;
	bGeoscapeRequestWaiting = false;
	WaitingGeoscapeText = "";
	GeoscapeFreeSince = 0;
	LastGeoscapeRequestId = 0;
	LastGeoscapeRequestText = "";
	ClientWaitingRequestId = 0;
	ClientWaitingText = "";
	bMissionEnded = false;
	ClientUnitIDs.Length = 0;
	OwnedUnitIDs.Length = 0;
	LentToMeIDs.Length = 0;
	LentFromMeIDs.Length = 0;
	HostVoices.Length = 0;
	OwnVoiceKeys.Length = 0;
	OwnVoicePaths.Length = 0;
	OwnVoiceTimes.Length = 0;
	OrdersSent = 0;
	bOrderPending = false;
	OrderSentAt = 0;
	OrderSourceID = 0;
	OrderResultIndex = 0;
	TurnScanSize = 0;
	bTurnScanXCom = false;
	MoveResetUnitID = 0;
	bTacticalHosting = false;
	bMissionOverSent = false;
	bHostMissionLink = false;
	bWatchRequested = false;
	bWatchMapPending = false;
	bHostNoSkyranger = false;
	bHostNoAfterAction = false;
	bHostNoDropIn = false;
	bDropInShown = false;
	ClearDropHold();
	bHostHoldsDrop = false;
	bDropGoHeard = false;
	bDropReadySent = false;
	IncomingUpdate = 0;
	UpdateRepairAsks = 0;
	KeptUpdate = 0;
	UpdateClientHas = 0;
	bSkyrangerRide = false;
	bSkyrangerReturn = false;
	bSkyrangerScenePending = false;
	bClientSummaryShown = false;
	bLossDue = false;
	bHostSquadReady = false;
	bAfterActionPending = false;
	AfterActionSquad.Length = 0;
	ClientHasIndex = 0;
	bFrameSyncFailed = false;
	bLastSendWasFrames = false;
	bFramesSinceFullHistory = false;
	bMirrorSendWaiting = false;
	bCampaignSendWaiting = false;
	HistoryBusySince = 0;
	bMirrorHeldForSilence = false;
	FrameSyncCount = 0;
	FrameSyncGot = 0;
	bFrameSyncBroken = false;
	WatchTickMs = 0;
	bTacticalWatch = false;
	bWatchingTactical = false;
	bReceivingMirror = false;
	bMissionOverHeard = false;
	EndScanIndex = 0;
	bEndFrameIn = false;
	bWatchOverShown = false;
	WatchOwnStates = 0;
	OrderQueue.Length = 0;
	PanelPickID = 0;
	bHostEndTurnVote = false;
	bClientEndTurnVote = false;
	VoteTurn = 0;
	bEndingTurnNow = false;
	TacticalTickTime = 0;
	TurnScanCount = 0;
	bTogetherChoice = false;
	bTogetherChoiceSet = false;
	bTogetherMission = false;
	bClientStartedMission = false;
	bJoinHostMission = false;
	MissionStartedAt = 0;
	bClientArrivedInMission = false;
	bTogetherAsked = false;
	bTogetherPending = false;
	TogetherMissionID = 0;
	TogetherSquad.Length = 0;
	bLaunchingForClient = false;
	bEnterCampaignPending = false;
	BorrowedUnitIDs.Length = 0;
	LentToClientIDs.Length = 0;
	HostVoiceKeys.Length = 0;
	LentToHostIDs.Length = 0;
	bHostHadOwnOnMap = false;
	QuietPendingFrom = 0;
	bHackChoiceWaiting = false;
	bSquadSelectShared = false;
	SharedSquadMissionID = 0;
	ClientSquadSlots.Length = 0;
	SquadSelectHostIndex = 0;
	bSquadSelectDismissed = false;
	bSquadSelectNoticeShown = false;
	bClientSquadReady = false;
	PresetClientUnitIDs.Length = 0;
	bClientUnitsPreset = false;
	bClientUnitsAssigned = false;
	bSquadSlotsLocked = false;
	bSharedSquadAsked = false;
	ClientChosenMissionID = 0;
	bClientChosenMissionWaits = false;
	bSharedChosenByClient = false;
	// Not bInteractionAdded and the Global* values: the tick that outlives maps is added once per game.
}

function NotifyChanged()
{
	ChangeCount++;
}

static function Say(string Msg)
{
	class'XComCoop_Util'.static.Say(Msg);
}
