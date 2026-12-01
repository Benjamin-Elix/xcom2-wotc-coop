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
};

// Remote commands. Not the same names as the phase 0 tests.
const CMD_COMPAT = "XComCoopLobbyCompat";
const CMD_CAMPAIGN = "XComCoopCampaign";            // host -> client: fingerprint of what follows
const CMD_CAMPAIGN_ACK = "XComCoopCampaignAck";     // client -> host: fingerprint of what arrived
const CMD_ARRIVED = "XComCoopArrived";              // client -> host: on the Avenger, in sync, mirroring can start
const CMD_MIRROR = "XComCoopMirror";                // host -> client: changes follow, drop your own now
const CMD_MIRROR_ACK = "XComCoopMirrorAck";         // client -> host: history index and fingerprint after the changes
const CMD_CLOCK = "XComCoopClock";                  // host -> client: the Geoscape clock (year, month, day, second, time scale)
const CMD_MOVE = "XComCoopMove";                    // host -> client: position of a flying airship (id, host time in ms, x, y, z, pitch, yaw, roll)
const CMD_POPUP = "XComCoopPopup";                  // host -> client: a popup the host was shown (its history index, then the DynamicPropertySet)
const CMD_HOST_MISSION = "XComCoopHostMission";     // host -> client: the host went on a mission
const CMD_REQUEST = "XComCoopRequest";              // client -> host: something the player did, for the host to do (XComCoop_Requests.Write)
const CMD_REQUEST_RESULT = "XComCoopRequestResult"; // host -> client: request id, done, the reason if not, the host's history index after it
const CMD_ORDERS = "XComCoopOrders";                // host -> client: the Resistance Orders are open for changes (end of the month), or closed again
const CMD_LOCK = "XComCoopLock";                    // both ways: the soldier this player has open in the Armory, 0 = none (the soft lock)

// An invite is a Steam chat message that starts with this. The rest is text for a person,
// for when the message also shows up in the friend's Steam chat.
const INVITE_PREFIX = "[XComCoop invite]";

// How many popups wait at most on either side (a safety cap, not a gameplay value).
const MAX_POPUPS = 20;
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
// The soft lock's line, under the watch banner (UpdateLockBanner).
const LOCK_BANNER_NAME = 'XComCoopLockBanner';
const LOCK_BANNER_Y = 34;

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

// Enters strategy the way a normal save load does (see XComCoop_StrategyStartTest).
const STRATEGY_LOAD_COMMAND = "open Avenger_Root?game=XComGame.XComHeadQuartersGame?LoadingSave";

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
var int ExaminedUntil;              // client: own states up to this index were logged and checked for requests

var bool bHostInMission;            // both: the host is on a mission; the client waits for the results
var bool bResendOnRejoin;           // host: the client had the campaign; send it again by itself when it is back
var bool bScreenRefreshPending;     // client: the open screen should be redrawn
var float LastScreenRefresh;        // client, Util.Now() of the last redraw
var string LastMissionTray;         // client: missions and scan sites last shown on the Geoscape
var float LastUndoNotice;           // client, Util.Now() when "only the host can change" was shown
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
var string LastLoadoutSignature;    // both: the soldier and its last change when the loadout screen was last redrawn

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

	if (bNetDelegatesAdded)
	{
		return;
	}
	bNetDelegatesAdded = true;
	NetMgr = `XCOMNETMANAGER;
	NetMgr.AddReceiveRemoteCommandDelegate(HandleRemoteCommand);
	NetMgr.AddReceiveHistoryDelegate(HandleReceiveHistory);
	NetMgr.AddReceivePartialHistoryDelegate(HandleReceivePartialHistory);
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

	if (bKeepProblems)
	{
		KeptProblems = Problems;
		KeptWarnings = Warnings;
	}

	StopMirroring();

	// Set the state first, so the connection-closed callback knows this was on purpose.
	SessionState = eCoopState_Idle;
	ConnectAttemptsLeft = 0;
	// The game's own network error handling comes back with the end of the session.
	GuardNetworkErrors();

	NetMgr = `XCOMNETMANAGER;
	if (NetMgr.HasServerConnection() || NetMgr.HasClientConnection())
	{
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

/// Host: listens again after the other player left (see HandleConnectionClosed).
function RestartServer()
{
	if (!bIsHost || !bHosting || SessionState != eCoopState_WaitingForPlayer)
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
	local string Error, Mode, AddressHost;
	local int AddressPort;

	NetMgr = `XCOMNETMANAGER;
	if (NetMgr.HasServerConnection() || NetMgr.HasClientConnection())
	{
		NetMgr.Disconnect();
	}
	AddNetDelegates();
	ClientURL.Port = class'XComCoop_Config'.default.NetPort;
	if (bOverIP)
	{
		AddressPort = ClientURL.Port;
		SplitAddress(HostAddress, AddressHost, AddressPort);
		ClientURL.Host = AddressHost;
		ClientURL.Port = AddressPort;
		Mode = "over IP";
	}
	else
	{
		// Straight to the host's own Steam ID. That only works because nobody makes a Steam
		// lobby (see Host), and with Steam's relay on (see XComCoop_Util.SetSteamRelay).
		class'XComCoop_Util'.static.SetSteamRelay(class'XComCoop_Config'.default.bAllowSteamRelay);
		ClientURL.Host = class'XComCoop_Util'.static.IdToSteamAddress(HostId);
		ClientURL.Op.AddItem("steamsockets");
		Mode = "relay=" $ class'XComCoop_Config'.default.bAllowSteamRelay;
	}
	SetState(eCoopState_Connecting);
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
	if (bIsHost || SessionState != eCoopState_Connecting)
	{
		return;
	}
	Say("Session: connected to the host");
	SetState(eCoopState_Checking);
	SendCompat();
}

function HandleAcceptedConnection(int ConnectionIdx)
{
	Say("Session: the other player connected");
	if (bIsHost && SessionState == eCoopState_WaitingForPlayer)
	{
		// The client sends its compatibility info first; we answer when it arrives.
		SetState(eCoopState_Checking);
	}
}

function HandleConnectionClosed(int ConnectionIdx)
{
	Say("Session: connection closed in state " $ StateName());
	if (bIsHost)
	{
		switch (SessionState)
		{
		case eCoopState_Checking:
		case eCoopState_Ready:
		case eCoopState_SendingCampaign:
		case eCoopState_InCampaign:
			// Keep the lobby open so the host can invite again. The state changes first and the
			// server starts again later: StartServer disconnects, the game then reports this
			// closed connection once more, and calling it from here looped until the game
			// crashed (22.11.2026, when the host quit the game). The timer also never fires
			// while the game shuts down.
			// A client that had the campaign gets it again by itself when it is back.
			bResendOnRejoin = bResendOnRejoin || SessionState == eCoopState_InCampaign || SessionState == eCoopState_SendingCampaign;
			StopMirroring();
			Notices.AddItem(Repl(strPlayerLeft, "%PLAYER", OtherName()));
			OtherPlayerName = "";
			bCompatSent = false;
			SetState(eCoopState_WaitingForPlayer);
			class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.ServerRestartDelaySeconds, false, nameof(RestartServer), self);
			break;
		default:
			break;
		}
		return;
	}

	switch (SessionState)
	{
	case eCoopState_Checking:
	case eCoopState_Ready:
		Problems.AddItem(strConnectionLost);
		Leave(true);
		break;
	case eCoopState_LoadingCampaign:
		if (ReceivedFingerprint == "")
		{
			// Lost before the campaign arrived: nothing to load.
			Problems.AddItem(strConnectionLost);
			Leave(true);
		}
		else
		{
			// We have the campaign; load it anyway and report the lost connection.
			Notices.AddItem(strConnectionLostLoading);
			NotifyChanged();
		}
		break;
	case eCoopState_InCampaign:
		// Nothing more will come. The campaign on screen is the host's; on its own it is only
		// a copy, so the player goes back to the main menu (after a dialog that says why).
		// The state changes first, so nothing here runs twice.
		StopMirroring();
		Problems.AddItem(strConnectionLost);
		SetState(eCoopState_Failed);
		ShowLostDialog();
		break;
	case eCoopState_HostAway:
		// Expected: the host closes the connection for its mission. Wait on the Avenger.
		Notices.AddItem(Repl(strHostAwayClosed, "%PLAYER", OtherName()));
		NotifyChanged();
		break;
	default:
		break;
	}
}

/// Client: true while the campaign on screen is the host's (loading it or watching it).
function bool IsWatching()
{
	return !bIsHost
		&& (SessionState == eCoopState_InCampaign || SessionState == eCoopState_LoadingCampaign || SessionState == eCoopState_HostAway)
		&& class'XComCoop_Util'.static.IsInStrategy();
}

/// Client, watching: its Geoscape must not run time or game logic of its own; only the host
/// runs the campaign (X2EventListener_XComCoop). Asked in every frame in which time would pass.
function bool ShouldFreezeGeoscape()
{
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

function HandleRemoteCommand(string Command, array<byte> RawParams)
{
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
	else if (Command == CMD_ARRIVED)
	{
		HandleArrived(RawParams);
	}
	else if (Command == CMD_MIRROR)
	{
		HandleMirrorCommand();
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
		HandleHostMission();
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
}

// --- Compatibility check ---------------------------------------------------------------------

function HandleCompatCommand(array<byte> RawParams)
{
	// The client's info can arrive before the host has seen the accepted connection.
	if (bIsHost && SessionState == eCoopState_WaitingForPlayer)
	{
		SetState(eCoopState_Checking);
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
	local array<byte> Data;

	class'XComCoop_CompatInfo'.static.BuildLocal().WriteBytes(Data);
	`XCOMNETMANAGER.SendRemoteCommand(CMD_COMPAT, Data);
	bCompatSent = true;
	Say("Session: sent compatibility info (" $ Data.Length $ " bytes)");
}

function CheckCompat(array<byte> Data)
{
	local XComCoop_CompatInfo RemoteInfo;
	local array<string> NewProblems, NewWarnings;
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
		if (bIsHost && bResendOnRejoin && CanStartCampaign(Reason))
		{
			// The client is back (after a mission or a lost connection): no START CO-OP needed.
			bResendOnRejoin = false;
			Say("Session: " $ OtherName() $ " is back, the campaign goes out again by itself");
			StartCampaign();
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
/// client back in sync after a mismatch.
function SendCampaign()
{
	local XComGameStateNetworkManager NetMgr;
	local array<byte> Params;

	NetMgr = `XCOMNETMANAGER;
	bClientLoading = true;
	bAwaitingMirrorAck = false;
	bMirrorDirty = false;
	SentFingerprint = class'XComCoop_Util'.static.HistoryFingerprint(`XCOMHISTORY);
	CampaignSentIndex = `XCOMHISTORY.GetCurrentHistoryIndex();
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(SentFingerprint, Params);
	NetMgr.SendRemoteCommand(CMD_CAMPAIGN, Params);
	CampaignSendTime = class'XComCoop_Util'.static.Now();
	NetMgr.SendHistory(`XCOMHISTORY, `XEVENTMGR);
	Say("Session: campaign sent to " $ OtherName() $ ", index " $ CampaignSentIndex $ ", fingerprint " $ SentFingerprint);
	SetState(eCoopState_SendingCampaign);
}

/// Client: the host announces the campaign that follows (the first time, or again to get
/// back in sync).
function HandleCampaignCommand(array<byte> RawParams)
{
	if (bIsHost || (SessionState != eCoopState_Ready && SessionState != eCoopState_InCampaign))
	{
		return;
	}
	StopMirroring();
	bHostInMission = false;
	ExpectedFingerprint = class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams);
	Say("Session: the host is sending the campaign: " $ ExpectedFingerprint);
	SetState(eCoopState_LoadingCampaign);
}

/// Client: the campaign arrived. The network manager has already put it in XCOMHISTORY.
function HandleReceiveHistory(XComGameStateHistory InHistory, X2EventManager EventManager)
{
	local array<byte> Params;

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
	`XCOMNETMANAGER.SendRemoteCommand(CMD_CAMPAIGN_ACK, Params);

	if (SessionState != eCoopState_LoadingCampaign)
	{
		SetState(eCoopState_LoadingCampaign);
	}
	else
	{
		NotifyChanged();
	}

	// Give the confirmation a moment to go out before the map load.
	class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.CampaignLoadDelaySeconds, false, nameof(EnterCampaign), self);
}

/// Client: loads the Avenger from the received campaign, as if loading a save.
function EnterCampaign()
{
	local PlayerController PC;

	if (bIsHost || SessionState != eCoopState_LoadingCampaign)
	{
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
		if (SessionState == eCoopState_InCampaign || SessionState == eCoopState_SendingCampaign)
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
	if (SessionState != eCoopState_LoadingCampaign)
	{
		return;
	}
	Notices.AddItem(Repl(strArrivedClient, "%PLAYER", OtherName()));
	SyncedIndex = ReceivedHistoryIndex;
	ExaminedUntil = ReceivedHistoryIndex;
	PendingUntil = 0;
	bMirrorReady = false;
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

	if (!bIsHost || SessionState != eCoopState_SendingCampaign)
	{
		return;
	}
	Fp = class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams);
	Seconds = class'XComCoop_Util'.static.FormatSeconds(class'XComCoop_Util'.static.Now() - CampaignSendTime);
	Say("Session: " $ OtherName() $ " confirmed the campaign after " $ Seconds $ " s (round trip)");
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
	Say("Session: " $ OtherName() $ " is on the Avenger, the connection survived the map load. fingerprint " $ Fp);
	if (Fp != SentFingerprint)
	{
		Say("Session: " $ OtherName() $ " arrived with another campaign: " $ class'XComCoop_Util'.static.DescribeDifference(SentFingerprint, Fp));
		Resync();
		return;
	}
	Notices.AddItem(Repl(strClientArrived, "%PLAYER", OtherName()));
	bClientLoading = false;
	StartMirroring();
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

/// Host: send after a short delay, so a burst of game states goes out as one update.
function ScheduleMirrorSend()
{
	if (!class'XComCoop_Timers'.static.IsScheduled(nameof(MirrorSend), self))
	{
		class'XComCoop_Timers'.static.Schedule(class'XComCoop_Config'.default.MirrorSendDelaySeconds, false, nameof(MirrorSend), self);
	}
}

/// Host: tells the client to drop its own game states, then sends the frames it lacks.
function MirrorSend()
{
	local XComGameStateNetworkManager NetMgr;
	local array<byte> Params;

	if (!bIsHost || SessionState != eCoopState_InCampaign || bClientLoading || !bMirrorDirty || !class'XComCoop_Util'.static.IsConnected())
	{
		return;
	}
	if (bAwaitingMirrorAck)
	{
		if (class'XComCoop_Util'.static.Now() - MirrorSendTime < class'XComCoop_Config'.default.MirrorAckTimeoutSeconds)
		{
			// HandleMirrorAck sends again when the answer comes.
			return;
		}
		Say("Session: no answer to update " $ MirrorSent $ ", sending the next one anyway");
	}

	NetMgr = `XCOMNETMANAGER;
	bMirrorDirty = false;
	bAwaitingMirrorAck = true;
	MirrorSendTime = class'XComCoop_Util'.static.Now();
	MirrorSentFingerprint = class'XComCoop_Util'.static.HistoryFingerprint(`XCOMHISTORY);
	MirrorSent++;
	Params.Length = 0;
	NetMgr.SendRemoteCommand(CMD_MIRROR, Params);
	NetMgr.SendPartialHistory(`XCOMHISTORY, `XEVENTMGR);
	// Popups shown since the last update go after the changes they belong to.
	SendPopups();
	`log("Session: update " $ MirrorSent $ " sent, index " $ `XCOMHISTORY.GetCurrentHistoryIndex() $ ", fingerprint " $ MirrorSentFingerprint,, 'XComCoop');
	NotifyChanged();
}

/// Host: the client applied an update. A different fingerprint means the campaigns drifted
/// apart, so the whole campaign goes out again.
function HandleMirrorAck(array<byte> RawParams)
{
	local int ClientIndex;
	local string Fp;

	if (!bIsHost || SessionState != eCoopState_InCampaign)
	{
		return;
	}
	ClientIndex = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	Fp = class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams);
	bAwaitingMirrorAck = false;
	if (Fp != MirrorSentFingerprint)
	{
		Say("Session: update " $ MirrorSent $ " DIFFERS on " $ OtherName() $ " (index " $ ClientIndex $ "): "
			$ class'XComCoop_Util'.static.DescribeDifference(MirrorSentFingerprint, Fp));
		Resync();
		return;
	}
	`log("Session: update " $ MirrorSent $ " confirmed after "
		$ class'XComCoop_Util'.static.FormatSeconds(class'XComCoop_Util'.static.Now() - MirrorSendTime) $ " s, client index " $ ClientIndex,, 'XComCoop');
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
function HandleMirrorCommand()
{
	if (bIsHost || SessionState != eCoopState_InCampaign || !bMirrorReady)
	{
		return;
	}
	RollbackLocalChanges(true);
}

/// Client: the host's changes are in XCOMHISTORY now. Show them and confirm.
function HandleReceivePartialHistory(XComGameStateHistory InHistory, X2EventManager EventManager)
{
	local array<byte> Params;
	local string Fp;
	local int Index;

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
	RefreshStrategyView(true);

	Fp = class'XComCoop_Util'.static.HistoryFingerprint(`XCOMHISTORY);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Index, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(Fp, Params);
	`XCOMNETMANAGER.SendRemoteCommand(CMD_MIRROR_ACK, Params);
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
	UpdateWatchBanner();
	RefreshOpenScreen();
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
		`XCOMNETMANAGER.SendRemoteCommand(CMD_ARRIVED, Params);
		Say("Session: on the Avenger and in sync with the host, index " $ SyncedIndex $ ". fingerprint " $ Fp);
		EnsureGeoscapeListener();
		NotifyChanged();
		return;
	}
	RollbackLocalChanges();
	ResetClientFlightUI();
	EnsureGeoscapeListener();
	// Rooms changed while the Geoscape was open are swapped once the Avenger is back.
	SyncRoomMaps();
	UpdateSoftLock();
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

	if (!IsWatching())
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
	if (Request.Kind == 'FlyTo' || Request.Kind == 'MakeContact' || Request.Kind == 'BuildOutpost')
	{
		// The client's own flight that follows is undone without the undo notice (ResetClientFlightUI).
		FlightRequestedAt = class'XComCoop_Util'.static.Now();
	}
	class'XComCoop_Requests'.static.Write(Request, Params);
	`XCOMNETMANAGER.SendRemoteCommand(CMD_REQUEST, Params);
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

/// Client: the host could not do what the player did, and why.
function ShowRequestRefused(name Reason)
{
	local XComPresentationLayerBase Pres;

	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres == none || Pres.m_kEventNotices == none)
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
	UpdateSoftLock();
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
	`XCOMNETMANAGER.SendRemoteCommand(CMD_CLOCK, Params);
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
/// X2EventListener_XComCoop; this keeps the time scale at PAUSED as well, so the Geoscape's
/// buttons and checks (IsPaused, IsScanning) say that time stands still.
function FreezeClientTime()
{
	local XComHQPresentationLayer HQPres;
	local XGGeoscape Geoscape;
	local CoopRequest Request;
	local bool bScanPressed;

	if (bIsHost || (SessionState != eCoopState_InCampaign && SessionState != eCoopState_HostAway))
	{
		return;
	}
	HQPres = XComHQPresentationLayer(class'XComCoop_Util'.static.GetPres());
	Geoscape = GetGeoscape();
	if (Geoscape != none && Geoscape.m_fTimeScale != class'XGGeoscape'.const.PAUSED)
	{
		// Scanning is the one speed only the player's scan button sets here.
		bScanPressed = Geoscape.IsScanning();
		Geoscape.m_fTimeScale = class'XGGeoscape'.const.PAUSED;
		if (bScanPressed)
		{
			`log("Session: the client pressed scan; only the host runs time",, 'XComCoop');
			if (HQPres != none && HQPres.StrategyMap2D != none)
			{
				// The scan button would still offer to stop the scan.
				HQPres.StrategyMap2D.UpdateButtonHelp();
			}
			// Phase 3: the host starts the scan if its Geoscape is open, and its clock comes back
			// here. Only the start: see XComCoop_Requests.ScanRequest.
			if (bMirrorReady && SendsRequestsToHost() && class'XComCoop_Requests'.static.ScanRequest(SyncedIndex, Request))
			{
				SendRequest(Request);
			}
			else
			{
				ShowUndoNotice();
			}
		}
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
	if (bIsHost || (SessionState != eCoopState_InCampaign && SessionState != eCoopState_HostAway) || !class'XComCoop_Util'.static.IsInStrategy())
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

	bIgnore = !bIsHost && (SessionState == eCoopState_LoadingCampaign || SessionState == eCoopState_InCampaign
		|| SessionState == eCoopState_HostAway);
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

	if (!bIsHost || SessionState != eCoopState_InCampaign || bClientLoading || !class'XComCoop_Util'.static.IsConnected())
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
	`XCOMNETMANAGER.SendRemoteCommand(CMD_MOVE, Params);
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
	local array<byte> Params;
	local array<string> QueuedBefore;
	local name Reason;
	local string Label;
	local int IndexBefore, IndexAfter;

	if (!bIsHost || !class'XComCoop_Requests'.static.Read(RawParams, Request))
	{
		return;
	}
	IndexBefore = `XCOMHISTORY.GetCurrentHistoryIndex();
	if (SessionState != eCoopState_InCampaign || bClientLoading || !IsStrategyRunning())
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
		bExecutingRequest = true;
		Reason = class'XComCoop_Requests'.static.Execute(Request, Label);
		bExecutingRequest = false;
		NoteClientRequestPopups(QueuedBefore);
	}
	IndexAfter = `XCOMHISTORY.GetCurrentHistoryIndex();
	Say("Session: request " $ Request.Id $ " from " $ OtherName() $ ": " $ Request.Kind $ " " $ Label
		$ ", built on index " $ Request.BaseIndex $ ", here " $ IndexBefore $ " -> " $ IndexAfter
		$ (Reason == '' ? ", done" : ", REFUSED: " $ Reason));

	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Request.Id, Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(Reason == '', Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Reason), Params);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(IndexAfter, Params);
	`XCOMNETMANAGER.SendRemoteCommand(CMD_REQUEST_RESULT, Params);

	if (Reason == '')
	{
		RequestsDone++;
		ShowClientActionNotice(Repl(class'XComCoop_Requests'.static.DoneText(Request.Kind, Label), "%PLAYER", OtherName()));
		RefreshHostView();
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

	if (bIsHost || SessionState != eCoopState_InCampaign || RawParams.Length == 0)
	{
		return;
	}
	Id = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	bDone = class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(RawParams);
	Reason = name(class'XComGameStateNetworkManager'.static.GetCommandParam_String(RawParams));
	HostIndex = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(RawParams);
	Say("Session: " $ OtherName() $ (bDone ? " did request " $ Id $ "; its campaign is at index " $ HostIndex $ ", here " $ SyncedIndex
		: " REFUSED request " $ Id $ ": " $ Reason));
	if (!bDone)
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

/// Host (DLC hook OnPreMission): tells the client, then closes the connection and the server
/// for the mission. The state changes first, so the closed-connection callback leaves it be.
function OnMissionStart()
{
	local array<byte> Params;

	if (!bIsHost || !bHosting)
	{
		return;
	}
	// For the log: on 27.11.2026 the host's mission never finished loading while the server
	// ran. netmode 0 = standalone, 2 = listen server.
	Say("Session: the host went on a mission. netmode=" $ int(class'WorldInfo'.static.GetWorldInfo().NetMode)
		$ " server=" $ `XCOMNETMANAGER.HasServerConnection() $ " connections=" $ `XCOMNETMANAGER.HasConnections());
	bResendOnRejoin = bResendOnRejoin || SessionState == eCoopState_InCampaign || SessionState == eCoopState_SendingCampaign;
	StopMirroring();
	bClientLoading = true;
	bHostInMission = true;
	if (class'XComCoop_Util'.static.IsConnected())
	{
		Params.Length = 0;
		`XCOMNETMANAGER.SendRemoteCommand(CMD_HOST_MISSION, Params);
	}
	SetState(eCoopState_HostAway);
	bHosting = false;
	`XCOMNETMANAGER.Disconnect();
	Say("Session: connection closed for the mission; it opens again on the Avenger. netmode="
		$ int(class'WorldInfo'.static.GetWorldInfo().NetMode));
}

/// Host (DLC hook OnExitPostMissionSequence): back on the Avenger after the mission.
function OnBackFromMission()
{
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

/// Client: the host went on a mission. The client stays on the Avenger and keeps its copy as
/// it is (the guard still drops its own changes) until it rejoins.
function HandleHostMission()
{
	if (bIsHost || SessionState != eCoopState_InCampaign)
	{
		return;
	}
	bHostInMission = true;
	Notices.AddItem(Repl(strHostOnMission, "%PLAYER", OtherName()));
	Say("Session: " $ OtherName() $ " is on a mission");
	SetState(eCoopState_HostAway);
	// The host closes the connection right after this message; at once, before the game hears it.
	GuardNetworkErrors();
}

/// Client, while the host is away: connects to the host again (same address or Steam ID).
/// When it gets through, the host sends the campaign with the mission's results. If the host
/// does not answer, the game returns to the main menu by itself, where JOIN works again.
function Rejoin()
{
	if (bIsHost || SessionState != eCoopState_HostAway)
	{
		return;
	}
	Say("Session: joining " $ OtherName() $ " again");
	StopMirroring();
	Problems.Length = 0;
	Warnings.Length = 0;
	bHostInMission = false;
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

// --- Phase 2: popups ---------------------------------------------------------------------------

/// Both (DLC hook DisplayQueuedDynamicPopup): a popup is being shown. The host passes it on,
/// except a question only for the one who clicked here (HostOnlyAlerts), and what a request of
/// the client's set off: the client's own game showed that one when its player did it, and it
/// came twice (DESIGN.md, phase 3, "Kjent"). The popups the client's game also makes by itself
/// (ClientHostOnlyAlerts) always go: the client closes its own.
function OnPopupShown(X2StrategyGameRulesetDataStructures.DynamicPropertySet PropertySet)
{
	local int i;

	if (!bIsHost || SessionState != eCoopState_InCampaign || bClientLoading)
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

	if (!bIsHost || SessionState != eCoopState_InCampaign || bClientLoading)
	{
		return;
	}
	// Shown on the client like a popup the game queues: idle on the Avenger or the Geoscape.
	class'X2StrategyGameRulesetDataStructures'.static.BuildDynamicPropertySet(PropertySet, SCREEN_ROUTING_KEY, ScreenName, none,
		false, true, true, false);
	class'X2StrategyGameRulesetDataStructures'.static.AddDynamicIntProperty(PropertySet, 'ObjectID', ObjectID);
	class'X2StrategyGameRulesetDataStructures'.static.AddDynamicBoolProperty(PropertySet, 'bFlag', bFlag);
	class'X2StrategyGameRulesetDataStructures'.static.AddDynamicNameProperty(PropertySet, 'ClassName', ClassName);
	QueuePopupForClient(PropertySet);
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
		$ " at index " $ Popup.HostIndex $ PopupDetails(PropertySet),, 'XComCoop');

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
		`XCOMNETMANAGER.SendRemoteCommand(CMD_POPUP, PopupsToSend[i].Data);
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
	if (!bIsHost || SessionState != eCoopState_InCampaign || bClientLoading)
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
	`XCOMNETMANAGER.SendRemoteCommand(CMD_ORDERS, Params);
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
	`XCOMNETMANAGER.SendRemoteCommand(CMD_LOCK, Params);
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
	Text = Repl(bHostInMission ? strWatchBannerMission : strWatchBanner, "%PLAYER", OtherName());
	Text = class'UIUtilities_Text'.static.AlignCenter(class'UIUtilities_Text'.static.GetColoredText(Text, eUIState_Warning));
	Banner = UIText(HQPres.m_kAvengerHUD.GetChildByName(WATCH_BANNER_NAME, false));
	if (Banner == none)
	{
		Banner = HQPres.m_kAvengerHUD.Spawn(class'UIText', HQPres.m_kAvengerHUD);
		Banner.InitText(WATCH_BANNER_NAME);
		Banner.AnchorTopCenter();
		Banner.SetWidth(WATCH_BANNER_WIDTH);
		Banner.SetPosition(-WATCH_BANNER_WIDTH / 2, WATCH_BANNER_Y);
		Banner.SetHtmlText(Text);
	}
	else if (Banner.HtmlText != Text)
	{
		Banner.SetHtmlText(Text);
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

	// Research, Proving Ground, Black Market, class choice, Engineering builds, storage
	if (UIInventory(Screen) != none)
	{
		RefreshInventoryScreen(UIInventory(Screen));
	}
	else if (UIArmory_Loadout(Screen) != none)
	{
		RefreshLoadoutScreen(UIArmory_Loadout(Screen));
	}
	else if (UIArmory(Screen) != none)
	{
		UIArmory(Screen).PopulateData();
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
}

/// Both (phase 3, step 4): the loadout screen's lists, and the soldier's figure with what it
/// carries when the soldier changed (the other player equipped something). A new figure on
/// every redraw would flicker while the host scans.
function RefreshLoadoutScreen(UIArmory_Loadout Screen)
{
	local XComGameState_Unit Unit;
	local string Signature;

	Unit = Screen.GetUnit();
	if (Unit == none)
	{
		return;
	}
	Signature = string(Unit.ObjectID);
	if (Unit.GetParentGameState() != none)
	{
		Signature $= "/" $ Unit.GetParentGameState().HistoryIndex;
	}
	Screen.UpdateData(Signature != LastLoadoutSignature);
	LastLoadoutSignature = Signature;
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
	RequestsSent = 0;
	RequestsDone = 0;
	PendingUntil = 0;
	PendingSince = 0;
	ExaminedUntil = 0;
	bScreenRefreshPending = false;
	LastScreenRefresh = 0;
	LastMissionTray = "";
	LastUndoNotice = 0;
}

function NotifyChanged()
{
	ChangeCount++;
}

static function Say(string Msg)
{
	class'XComCoop_Util'.static.Say(Msg);
}
