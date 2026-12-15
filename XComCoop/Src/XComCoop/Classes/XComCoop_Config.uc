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
var config int              MaxCommandBytes;            // see XComCoop_Session.SendCommand
var config float            ConnectRetrySeconds;
var config int              ConnectAttempts;
var config float            ServerRestartDelaySeconds;
var config bool             bAllowSteamRelay;           // see XComCoop_Util.SetSteamRelay
var config array<string>    NetLogNames;                // see XComCoop_Session.SetNetLog
var config string           LocalTestAddress;           // CoopJoinLocal without an address: this PC
var config float            HeartbeatIntervalSeconds;   // see XComCoop_Session.Heartbeat
var config float            HeartbeatSilenceLogSeconds;
var config float            HostSilenceTimeoutSeconds;  // client: see XComCoop_Session.WatchHostLink
var config float            MissionOverSilenceSeconds;  // client: see XComCoop_Session.WatchHostLink
var config float            ClosedConnectionReviewSeconds; // see XComCoop_Session.StartClosedReview, WatchHostConnections
var config bool             bClientRejoinsByItself;     // see XComCoop_Session.AutoRejoin, EnterLostConnection
var config float            RejoinRetrySeconds;
var config int              RejoinConnectAttempts;
var config float            CompatAnswerTimeoutSeconds; // see XComCoop_Session.CompatAnswerTimeout
var config float            DisconnectTimeoutSeconds;
var config float            ReconnectWindowSeconds;     // 0 = no limit
var config float            CampaignLoadDelaySeconds;
var config float            MirrorSendDelaySeconds;
var config float            MirrorSendDelayTacticalSeconds; // phase 5: see XComCoop_Session.ScheduleMirrorSend
var config float            MirrorAckTimeoutSeconds;
var config float            MirrorBusyMaxSeconds;       // phase 5: see XComCoop_Session.HistoryBeingBuilt
var config float            MirrorHoldSilenceSeconds;   // phase 5: see XComCoop_Session.OtherSideSilent
var config bool             bHostKeepsMissionOpenOnSummary; // phase 5: see XComCoop_Session.OnMissionSummaryShown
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
var config bool             bGeoscapeRequestsWait;      // phase 3: see XComCoop_Session.WaitForGeoscape
var config float            GeoscapeWaitSettleSeconds;
var config bool             bClientMayStartMissions;    // phase 4: see XComCoop_Session.AskForMission
var config bool             bClientActsWhileHostAway;   // phase 4: see XComCoop_Session.KeepQueuedChanges
var config bool             bFreezeTimeDuringClientMission;  // phase 4: see XComCoop_Session.ShouldFreezeGeoscape
var config bool             bAutosaveAfterClientMission;     // phase 4: see XComCoop_Session.ReturnFromMission
var config float            MissionAskTimeoutSeconds;
var config float            CampaignTransferTimeoutSeconds;
var config float            CampaignProgressLogSeconds; // see XComCoop_Session.ProgressLogDue
var config float            CampaignRepairAfterSeconds; // client: see XComCoop_Session.AskForMissingParts
var config int              CampaignRepairParts;        // host: see XComCoop_Session.SendMissingParts
var config int              MaxPartsInFlight;           // host: see XComCoop_Session.HoldBackParts
var config float            QueuedRequestsWaitSeconds;
var config int              RequestFollowUpFrames;      // phase 4: see XComCoop_Session.BuildHostReplay
var config bool             bHostListensDuringMission;  // phase 5, step 1: see XComCoop_Session.StartMissionServer
var config bool             bWatchAsStandardLoad;       // phase 5, step 1: see XComCoop_Session.OpenTacticalWatch
var config bool             bWatcherGetsSoldiers;       // phase 5, step 2: see XComCoop_Session.AssignClientUnits
var config float            OrderTimeoutSeconds;        // phase 5, step 2: see XComCoop_Session.ClientMayGiveOrders
var config float            OrderQueueSeconds;          // phase 5, step 2: see XComCoop_Session.ProcessOrderQueue
var config bool             bHostKeepsOffClientSoldiers; // phase 5, step 2: see XComCoop_Session.GuardHostSelection
var config bool             bSharedEndTurn;             // phase 5, step 3: see XComCoop_Session.OnPreBuildContext
var config float            TacticalTickSeconds;        // phase 5, step 3: see XComCoop_Session.TacticalFrame
var config bool             bMissionsTogetherByDefault; // phase 5, step 4: see XComCoop_Session.OnSquadSelectOpened
var config float            TogetherStartWaitSeconds;   // phase 5, step 4: see XComCoop_Session.ClientUnitsReserved
var config float            TogetherGoTimeoutSeconds;   // phase 5, step 4: see XComCoop_Session.HandleTogetherAsk
var config bool             bLeaveMissionBeforeCampaign; // phase 5, step 5: see XComCoop_Session.LeaveMissionForCampaign
var config bool             bSharedSquadSelect;         // phase 5, step 6: see XComCoop_Session.ShareSquadSelect
var config array<name>      WholeSquadPerPlayerMissions; // phase 5: see XComCoop_Session.ClientPlacesForSquad
var config bool             bHostLocksClientSquadSlots; // phase 5, step 6: see XComCoop_Session.SquadSelectTick
var config bool             bBothReadyToLaunch;         // phase 5: see XComCoop_Session.HostLaunchGateActive
var config float            LaunchCountdownSeconds;     // phase 5: see XComCoop_Session.StartLaunchCountdown
var config bool             bSquadPlaceNames;           // phase 5: see XComCoop_Session.SquadPlaceTag
var config bool             bClientMissionsShared;      // phase 5: see XComCoop_Session.AskSharedSquadSelect
var config float            ClientMissionOpenCheckSeconds;
var config float            ClientMissionOpenSettleSeconds;
var config float            ClientMissionOpenMaxSeconds;
var config bool             bJoinSquadButton;           // phase 5: see XComCoop_Session.UpdateJoinSquadButton
var config float            SquadSelectCloseSeconds;    // phase 5, step 6: see XComCoop_UISquadSelect.CloseScreen
var config bool             bClientWalksToSkyranger;    // phase 5: see XComCoop_UISquadSelect.CloseForLaunch
var config float            SquadSelectLaunchCloseSeconds;
var config bool             bFollowSkyrangerFlight;     // phase 5: see XComCoop_Session.FollowSkyrangerFlight
var config float            SkyrangerFlightZoom;
var config bool             bClientMissionImage;        // phase 5: see XComCoop_UIDropShipBriefing
var config float            SquadSelectWalkupSeconds;   // phase 5, step 6: see XComCoop_UISquadSelect.EnsureShown
var config bool             bClientGuardsMatinees;      // phase 5: see XComCoop_WatchReplayMgr.GuardActions
var config bool             bClientFreesStuckMatinees;  // phase 5: see XComCoop_WatchReplayMgr.GuardActions
var config float            MatineeCheckSeconds;        // phase 5: see XComCoop_WatchReplayMgr.GuardActions
var config bool             bClientStreamsUnitFilms;    // phase 5: see XComCoop_WatchReplayMgr.FramesWaitForFilms
var config float            UnitFilmWaitSeconds;
var config bool             bClientGetsMissionVoices;   // phase 5: see XComCoop_Session.ForwardMissionVoices
var config float            MissionVoiceGraceSeconds;
var config float            MissionVoiceMaxWaitSeconds;
var config float            MissionVoiceDedupeSeconds;
var config bool             bQuietOtherPlayersActions;  // phase 5: see XComCoop_Session.QuietOtherPlayersActions
var config bool             bClientOrdersWhileHostActs; // phase 5: see XComCoop_Session.FramesKeepOrders
var config bool             bClientOrdersDuringMoves;   // phase 5: see XComCoop_WatchReplayMgr.IsShownForOrders
var config bool             bOtherPlayersShotsDontBlock; // phase 5: see XComCoop_Templates, XComCoop_Action_Fire
var config bool             bPlayersActSideBySide;      // phase 5: see XComCoop_Session.ShowSideBySide
var config bool             bFrameSync;                 // phase 5, a trial: see XComCoop_Session.MirrorSend
var config bool             bOwnerDecidesHacks;         // phase 5: see XComCoop_Session.SubmitHackChoice, HideOtherPlayersHack
var config bool             bOtherPlayersLootWindowCloses; // phase 5: see XComCoop_UILootListener
var config float            OtherPlayersLootCloseSeconds; // phase 5: see XComCoop_UILootListener
var config bool             bClientRidesSkyranger;      // phase 5: see XComCoop_Session.RideSkyranger
var config bool             bSkyrangerBriefing;         // phase 5: see XComCoop_Session.TrySkyrangerScene
var config bool             bSkyrangerVoice;            // phase 5: see XComCoop_Session.PlaySkyrangerVoice
var config float            SkyrangerLeaveSeconds;      // phase 5: see XComCoop_Session.LeaveForSkyranger
var config bool             bClientGetsDropIn;          // phase 5: see XComCoop_WatchReplayMgr, state DropIn
var config float            DropInStreamSeconds;        // phase 5: see XComCoop_WatchReplayMgr, state DropIn
var config float            DropInMaxSeconds;           // phase 5: see XComCoop_WatchReplayMgr, state DropIn
var config bool             bSyncDropIn;                // phase 5: see XComCoop_Session, "the drop from the Skyranger for both"
var config float            DropInHoldSeconds;          // phase 5: see XComCoop_Session.TickDropHold
var config float            DropInGoWaitSeconds;        // phase 5: see XComCoop_WatchReplayMgr.TickDropIn
var config float            SkyrangerSceneDelaySeconds; // phase 5: see XComCoop_Session.TrySkyrangerScene
var config float            SkyrangerWaitSeconds;       // phase 5: see XComCoop_Session.WatchOwnTransition
var config bool             bClientGetsAfterAction;     // phase 5: see XComCoop_Session.TryShowAfterAction
var config bool             bClientGetsLootScreen;      // phase 5: see XComCoop_Session.ShowClientLoot
var config bool             bClientGetsMissedFilms;     // phase 5: see XComCoop_Session.WatchMissedFilms
var config bool             bClientPlaysMissionMovies;  // phase 5: see XComCoop_Session.PlayMissionMovie
var config bool             bClientGetsPopupsAfterReturn; // see XComCoop_Session.KeepPopupForReturn
var config float            ClientAwayPopupSeconds;     // see XComCoop_Session.SendPopupsKeptForReturn
var config bool             bClientGetsMissionSummary;  // phase 5: see XComCoop_Session.ShowClientSummary
var config bool             bClientRidesHome;           // phase 5: see XComCoop_Session.RideHome
var config bool             bHostListensOnArrival;      // phase 5: see XComCoop_Session.ListenWhenAvengerRuns
var config bool             bClientGetsLoss;            // phase 5: see XComCoop_Session.NoteLossDue
var config int              AfterActionSearchFrames;    // phase 5: see XComCoop_Session.FindAfterActionFrame
var config float            AfterActionWaitSeconds;     // phase 5: see XComCoop_Session.TryShowAfterAction
var config float            AfterActionSceneSeconds;    // phase 5: see XComCoop_UIAfterAction.ShowWithoutTheFilm
var config float            MapCheckSeconds;            // see XComCoop_Session.GlobalTick
var config float            TransitionMapWaitSeconds;   // client: see XComCoop_Session.WatchOwnTransition
var config float            TransitionMapArriveSeconds; // client: see XComCoop_Session.WatchOwnTransition

// --- User interface ---
var config float            MainMenuButtonCheckSeconds;
var config float            LobbyRefreshSeconds;
var config float            TacticalPanelRefreshSeconds; // phase 5: see XComCoop_UITacticalPanel
var config bool             bClientGetsStoryFilms;      // see XComCoop_Session.WatchStoryFilms
var config bool             bClientShowsHostScan;       // phase 5: see XComCoop_Session.FreezeClientTime
var config bool             bHostScansInBackground;     // phase 5: see XComCoop_Session.StartBackgroundScan
var config bool             bHostFliesInBackground;     // phase 5: see XComCoop_Session.FlyInBackground
var config float            BackgroundTakeoffSeconds;
var config float            BackgroundLandingSeconds;
var config bool             bTacticalPanel;             // phase 5: see XComCoop_Session.EnsureTacticalPanel
var config bool             bClientUsesGameKeys;        // phase 5: see XComCoop_Session.OnTacticalHudInput
var config float            SquadSelectPanelRefreshSeconds; // phase 5, step 6: see XComCoop_UISquadSelectPanel

// --- Strategy and Avenger ---
var config float            SoldierSoftLockTimeoutSeconds;  // phase 3: see XComCoop_Session.UpdateSoftLock
var config int              MaxConcurrentMissions;

// --- Tactical co-op ---
var config bool             bExtraSoldierToMissionStarter;
var config bool             bTransferUnitsOnDisconnect;
var config bool             bLendSoldiers;              // phase 5: see XComCoop_Session.UpdateLentUnits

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
