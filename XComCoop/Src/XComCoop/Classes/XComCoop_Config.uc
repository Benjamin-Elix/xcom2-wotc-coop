//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_Config.uc
//  PURPOSE: All tunable values for the co-op mod. Values live in Config/XComCoop.ini
//           (config(Coop) maps to XComCoop.ini). Read them via
//           class'XComCoop_Config'.default.<Name>. Never hardcode these numbers elsewhere.
//---------------------------------------------------------------------------------------
class XComCoop_Config extends Object config(Coop);

struct RapidDeploymentTier
{
	var int ExtraSoldiers;
	var int RequiredRank;   // 3 = Sergeant, 6 = Major
	var int SupplyCost;
};

// --- Network and connection ---
var config int              ProtocolVersion;
var config int              MaxPlayers;
var config bool             bRequireIdenticalModList;
var config array<string>    ModsIgnoredInCompatCheck;   // DLCNames
var config int              NetPort;
var config float            ConnectRetrySeconds;
var config int              ConnectAttempts;
var config float            ServerRestartDelaySeconds;
var config bool             bAllowSteamRelay;           // see XComCoop_Util.SetSteamRelay
var config string           LocalTestAddress;           // CoopJoinLocal without an address: this PC
var config float            HeartbeatIntervalSeconds;
var config float            DisconnectTimeoutSeconds;
var config float            ReconnectWindowSeconds;     // 0 = no limit
var config float            CampaignLoadDelaySeconds;
var config float            MirrorSendDelaySeconds;
var config float            MirrorAckTimeoutSeconds;
var config float            MirrorGuardSeconds;
var config int              MirrorMaxResyncs;
var config float            MirrorClockSeconds;
var config float            ClientClockLeadSeconds;
var config float            MirrorMoverSeconds;
var config float            MoverInterpDelaySeconds;
var config float            MoverCatchUpRate;
var config float            MoverIdleSeconds;
var config float            OpenScreenRefreshSeconds;
var config bool             bClientSyncsRoomMaps;       // phase 2: see XComCoop_Session.SyncRoomMaps
var config bool             bClientShowsClassMovies;    // phase 2: see XComCoop_Session.ShowHostScreen
var config array<name>      ClientHostOnlyAlerts;       // phase 2: see XComCoop_UIAlertListener
var config array<name>      HostOnlyAlerts;             // phase 3: see XComCoop_Session.OnPopupShown
var config float            ClientTimeFreezeSeconds;
var config array<name>      ClientActionClasses;        // see XComCoop_Session.IsPlayerAction
var config array<string>    ClientAutomaticChanges;     // ChangeInfo of changes the game makes by itself
var config float            ClientUndoNoticeSeconds;
var config bool             bClientRequestsToHost;      // phase 3: see XComCoop_Requests
var config bool             bClientKeepsSentActions;    // phase 3: see XComCoop_Session.RollbackLocalChanges
var config float            ClientActionHoldSeconds;

// --- User interface ---
var config float            MainMenuButtonCheckSeconds;
var config float            LobbyRefreshSeconds;

// --- Strategy and Avenger ---
var config float            SoldierSoftLockTimeoutSeconds;  // phase 3: see XComCoop_Session.UpdateSoftLock
var config int              MaxConcurrentMissions;

// --- Tactical co-op ---
var config bool             bExtraSoldierToMissionStarter;
var config bool             bTransferUnitsOnDisconnect;

// --- Join in progress ---
var config bool             bAllowJoinInProgress;
var config int              JoinBaseSoldiers;
var config int              JoinDelayTurns;
var config int              MaxJoinsPerMission;
var config bool             bBlockJoinDuringEvac;
var config int              JoinCostSupplies;
var config int              JoinCostIntel;
var config float            AdventReinforcementsPerJoinedSoldier;
var config int              HotDropTurnReduction;
var config array<RapidDeploymentTier> RapidDeploymentTiers;

// --- Campaign ---
var config bool             bAllowIronman;
var config bool             bEnablePings;
var config array<name>      MissionSourcesRequiringBothPlayers;

// --- Phase 0 tests (remove when phase 0 is done) ---
var config int              TestNetPort;
var config float            TestConnectRetrySeconds;
var config int              TestConnectAttempts;
