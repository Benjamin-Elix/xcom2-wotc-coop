//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_WatchReplayMgr.uc
//  PURPOSE: Phase 5: the host's mission on the client.
//
//           Step 1, watching: the host's game states arrive over the network (Session, partial
//           history) and are played here as they come, the way the game's multiplayer shows the
//           other player's turn (XComMPReplayMgr, PlayingReplay): each new frame is stepped through
//           (XComReplayMgr.StepReplayForward: world data, visibility, visualization). The session
//           puts it in the GRI's place when the mission has loaded (Session.OnTacticalLoaded); with
//           a replay running, the game's own ruleset goes to PerformingReplay and runs no rules.
//
//           Step 2, giving orders: while a replay runs, the ruleset throws away every action the
//           player's HUD submits (X2GameRuleset.SubmitGameStateContext: AddNewStatesAllowed is
//           false), with one exception made for the game's tutorial: with bInTutorial set, the
//           action goes to XComTutorialMgr(GRI.ReplayMgr).HandleSubmittedGameStateContext instead.
//           That is the only place a mod can catch an action before it is done here, with this
//           game's dice (the ruleset class cannot be replaced: XComTacticalGame.GetGameRulesetClass).
//           So this class is an XComTutorialMgr, and the tutorial flag is on while the player
//           may give an order (the state WaitForPlayerInput, the name the game asks for in
//           XComTacticalController.PerformPath). The order goes to the host (Session.SubmitOrder),
//           which does it; the result comes back with the host's next update and is played here.
//
//           Nothing of the tutorial itself is used: not its PostBeginPlay (it loads the tutorial's
//           marker meshes) and not its StartReplay (it looks for the tutorial's start frame).
//           What a tutorial manager switches off stays off in the game's own code: its ways to
//           change soldier (Tab, clicking one) and the key that ends the turn. The session takes
//           those keys from the tactical HUD and does both itself (Session.OnTacticalHudInput);
//           clicking a soldier still does nothing. Waypoints and zip mode are off while the flag
//           is up. An evacuation is put in with the flag down (StepHostFrames): built with it up,
//           it shows the tutorial's closing film and nothing else.
//
//           Not XComMPReplayMgr: that one registers a delegate on the network manager, which
//           lives for the whole game, and only clears it in Destroyed. That reference from a
//           lasting object to an actor would keep the map from being cleaned up (CLAUDE.md).
//
//           While a replay plays, the game selects every soldier whose move it shows, and every
//           selection takes the cameras from all actions that run or wait. The tutorial flag stops
//           that, so it is also on while watching whenever such a move or a film waits
//           (GuardActions):
//           - A pod reveal's film stands still without its camera until its time is up. On
//             03.12.2026 that froze the client's picture for some ten seconds when a soldier's
//             move woke a pod.
//           - A move of the host's soldier took this player's selection, cursor and camera to that
//             soldier; a move of this player's own lost the camera that follows it.
//
//           Each player's soldiers take only that player's camera (04.12.2026): what the host's
//           soldiers were ordered to do is shown without a camera (StepHostFrames,
//           Session.QuietOtherPlayersActions), the player goes on giving orders while frames with
//           nothing else arrive (WaitForPlayerInput), and may give orders again as soon as nothing
//           of its own is being shown (IsShownForOrders).
//
//           The end of the mission: the host says that its mission is over while it builds the
//           game state that ends the battle, so the word is here before the mission's last frames
//           (the shot that won it). The replay goes on until that game state has been shown, or
//           until nothing more can come because the connection is closed (StopWhenCaughtUp,
//           Watching). Before 04.12.2026 it stopped as soon as nothing was left to show, which
//           could be before those frames had arrived.
//---------------------------------------------------------------------------------------
class XComCoop_WatchReplayMgr extends XComTutorialMgr;

// The host's mission is over, or the connection to it is gone: no orders any more, and the replay
// ends once the last of it has been shown.
var bool bStopWhenCaughtUp;
// Nothing more can come from the host (the connection is closed): what is here is the last of it.
var bool bLastFramesIn;
// An order went to the host from inside the HUD's own call; the state changes on the next tick.
var bool bOrderGiven;
// The player may give orders (the state WaitForPlayerInput); the tutorial flag is on for that.
var bool bCommanding;
// The tutorial flag is on because a film waits or plays, or a soldier's move waits to begin (GuardActions).
var bool bActionGuard;
// A film waits or plays with its camera (GuardActions): the player watches it.
var bool bFilmWaits;
// Everything still being shown leaves the camera alone: the host's soldiers at work, or what the
// player has already turned away from (GuardActions).
var bool bOnlyQuietLeft;
// Seconds since GuardActions last looked.
var float GuardCheckTime;
// The frame the player's ability bar was last drawn for while orders are given (WaitForPlayerInput).
var int HudDrawnFrame;
// The drop from the Skyranger (TickDropIn): on, seconds since it began, and whether its actions are in for showing.
var bool bDropInActive;
var float DropInSeconds;
var bool bDropInBuilt;
var float DropInBuiltAt;
var float DropGoWaitFrom;           // DropInSeconds when the film was in and the drop began to wait for the host's word; -1 = not waiting
// The films of the kinds of units that came with the host's frames (StreamUnitFilms): the kinds looked
// at, the film maps asked for, those not loaded yet, how far the frames have been looked through, and
// how long the frames have waited for the films.
var array<name> FilmKindsSeen;
var array<string> FilmMapsAsked;
var array<string> FilmMapsLoading;
var int FilmsScannedTo;
var float FilmWaitSeconds;

simulated event PostBeginPlay()
{
	super(XComReplayMgr).PostBeginPlay();
}

/// As XComMPReplayMgr.StartReplay: from this frame on, without visualizing the frame itself (the
/// load has just shown it).
simulated event StartReplay(int SessionStartStateIndex)
{
	local XComGameStateHistory History;

	History = `XCOMHISTORY;
	StepForwardStopFrame = History.GetNumGameStates() - 1;
	StepBackwardStopFrame = SessionStartStateIndex;

	SetInputState();
	bInReplay = true;
	CurrentHistoryFrame = SessionStartStateIndex;
	History.SetCurrentHistoryIndex(CurrentHistoryFrame);

	// move the camera to its initial start location, if this mission has a fixed orientation
	class'X2Action_InitCamera'.static.InitCamera();

	StepReplayForward();
}

/// Watching: the camera can move, no soldier is under control (as the other player's turn in
/// the game's multiplayer).
simulated function SetInputState()
{
	local XComTacticalController TacticalController;

	TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	if (TacticalController != none)
	{
		TacticalController.SetInputState('Multiplayer_Inactive', true);
	}
}

/// From the newest frame on: what the host does from now on is shown as it arrives.
simulated function StartWatching()
{
	bStopWhenCaughtUp = false;
	bLastFramesIn = false;
	bOrderGiven = false;
	bCommanding = false;
	bActionGuard = false;
	bFilmWaits = false;
	bOnlyQuietLeft = false;
	// The units on the map when it loaded had their films streamed in by the game's own load.
	FilmKindsSeen.Length = 0;
	FilmMapsAsked.Length = 0;
	FilmMapsLoading.Length = 0;
	FilmWaitSeconds = 0;
	FilmsScannedTo = `XCOMHISTORY.GetNumGameStates() - 1;
	StartReplay(`XCOMHISTORY.GetNumGameStates() - 1);
	// The mission's first turn: the drop from the Skyranger first, as in the host's game. Done in the state
	// Watching (TickDropIn): in a state of its own (build 161111Z) it never ran, for a reason not found;
	// the log of 06.12.2026 has the film's map streamed in and nothing after.
	bDropInActive = false;
	DropGoWaitFrom = -1;
	if (class'XComCoop_Session'.static.Get().ClientWantsDropIn() && StreamDropInMaps())
	{
		bDropInActive = true;
		DropInSeconds = 0;
		bDropInBuilt = false;
		DropInBuiltAt = 0;
		// As for any film: the game selects no soldier meanwhile (GuardActions).
		bActionGuard = true;
		SetTutorialFlag();
	}
	else
	{
		// A host whose mission waits for this game's drop need not wait for one that will not come.
		class'XComCoop_Session'.static.Get().SendDropReady("no drop from the Skyranger here");
	}
	GotoState('Watching');
}

// --- The drop from the Skyranger ---------------------------------------------------------------------
//
// See XComCoop_DropInContext for why the client's game does not show it by itself.

/// Streams in the map that holds the film of the drop, the way the game does when a mission begins
/// (X2TacticalGameRuleset.AddDropshipStreamingCinematicMaps): on the squad's spawn point, facing the
/// objective. False when this mission has no such film, or the loaded map does not know the spawn point.
simulated function bool StreamDropInMaps()
{
	local XComTacticalMissionManager MissionManager;
	local XComParcelManager ParcelManager;
	local MissionIntroDefinition MissionIntro;
	local XComTacticalMissionManager.AdditionalMissionIntroPackageMapping Additional;
	local LevelStreaming Level;
	local Vector Toward;
	local Rotator Facing;

	MissionManager = `TACTICALMISSIONMGR;
	ParcelManager = `PARCELMGR;
	if (MissionManager == none || ParcelManager == none || ParcelManager.SoldierSpawn == none)
	{
		`log("XComCoop_WatchReplayMgr: no spawn point on this map; no drop from the Skyranger",, 'XComCoop');
		return false;
	}
	MissionIntro = MissionManager.GetActiveMissionIntroDefinition();
	if (MissionIntro.MatineePackage == "" || MissionIntro.MatineeSequences.Length == 0)
	{
		return false;
	}
	if (ParcelManager.ObjectiveParcel != none)
	{
		Toward = ParcelManager.ObjectiveParcel.Location - ParcelManager.SoldierSpawn.Location;
		Toward.Z = 0;
		Facing = Rotator(Toward);
	}
	Level = `MAPS.AddStreamingMap(MissionIntro.MatineePackage, ParcelManager.SoldierSpawn.Location, Facing, false);
	if (Level != none)
	{
		Level.bForceNoDupe = true;
	}
	foreach MissionManager.AdditionalMissionIntroPackages(Additional)
	{
		if (Additional.OriginalIntroMatineePackage == MissionIntro.MatineePackage)
		{
			Level = `MAPS.AddStreamingMap(Additional.AdditionalIntroMatineePackage, ParcelManager.SoldierSpawn.Location, Facing, false);
			if (Level != none)
			{
				Level.bForceNoDupe = true;
			}
		}
	}
	`log("XComCoop_WatchReplayMgr: streaming " $ MissionIntro.MatineePackage $ " for the drop from the Skyranger",, 'XComCoop');
	return true;
}

/// Has the film's actions built and puts them in for showing, after everything that is being shown:
/// what the game's visualization manager does with a frame of the history
/// (XComGameStateVisualizationMgr.BuildVisualizationFrame), done here for a context that is in no
/// frame. It needs the manager's tree to hang them on; with none (nothing has been shown since the
/// load) the manager is first asked to bring the units in line with the frame on screen, which makes
/// one. False when the actions could not be put in.
simulated function bool BuildDropIn()
{
	local XComGameStateVisualizationMgr VisMgr;
	local XComGameState Frame;
	local XComCoop_DropInContext Context;
	local X2Action Tree;
	local array<X2Action> Added;

	VisMgr = `XCOMVISUALIZATIONMGR;
	Frame = `XCOMHISTORY.GetGameStateFromHistory(CurrentHistoryFrame, eReturnType_Reference);
	if (VisMgr == none || Frame == none || VisMgr.BuildVisTree != none)
	{
		return false;
	}
	if (VisMgr.VisualizationTree == none)
	{
		VisMgr.BuildVisualizationFrame(CurrentHistoryFrame, Added, true);
	}
	Tree = VisMgr.VisualizationTree;
	if (Tree == none)
	{
		`log("XComCoop_WatchReplayMgr: nothing to put the drop from the Skyranger after; left out",, 'XComCoop');
		return false;
	}
	Context = XComCoop_DropInContext(class'XComCoop_DropInContext'.static.CreateXComGameStateContext());
	Context.VisualizerReplaySyncSetState(Frame);
	Context.ContextBuildVisualizationFrame();
	if (VisMgr.BuildVisTree == none)
	{
		return false;
	}
	Context.MergeIntoVisualizationTree(VisMgr.BuildVisTree, Tree);
	VisMgr.CheckStartBuildTree();
	VisMgr.BuildVisTree = none;
	return true;
}

/// The drop is over, or was left out: the HUD back (the film's first action hides it, and in the
/// host's game the mission's first turn brings it back), the screen out of black, and on with the mission.
simulated function EndDropIn(string Why)
{
	local XComTacticalController TacticalController;
	local XComPresentationLayer TacticalPres;

	`log("XComCoop_WatchReplayMgr: the drop from the Skyranger: " $ Why $ " after "
		$ class'XComCoop_Util'.static.FormatSeconds(DropInSeconds) $ " s",, 'XComCoop');
	// Left out before it began: the host's mission need not wait for it.
	class'XComCoop_Session'.static.Get().SendDropReady("the drop was left out here");
	TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	if (TacticalController != none)
	{
		TacticalController.ClientSetCameraFade(false);
		TacticalPres = XComPresentationLayer(TacticalController.Pres);
		if (TacticalPres != none)
		{
			TacticalPres.HUDShow();
		}
	}
	bDropInActive = false;
	bActionGuard = false;
	SetTutorialFlag();
}

/// Watching, every frame while the drop from the Skyranger is on: the film's map streamed in, then its
/// actions put in for showing, then the film played. The host's frames that come meanwhile wait in the
/// history (the session confirms them as always) and are put in when the film is over. Two limits, so
/// that a film that does not come or does not end cannot hold the mission: DropInStreamSeconds for its
/// map to be streamed in, DropInMaxSeconds for all of it.
simulated function TickDropIn(float DeltaTime)
{
	if (DropInSeconds == 0)
	{
		`log("XComCoop_WatchReplayMgr: the drop from the Skyranger waits for its film to be streamed in",, 'XComCoop');
	}
	DropInSeconds += DeltaTime;
	if (!bDropInBuilt)
	{
		if (!`MAPS.IsStreamingComplete())
		{
			if (DropInSeconds >= class'XComCoop_Config'.default.DropInStreamSeconds)
			{
				EndDropIn("its map was not streamed in; left out");
			}
			return;
		}
		// The host's mission may wait for this game before its own drop (Session, "the drop from the
		// Skyranger for both"): this game is ready, and drops at the host's word, so both drop together.
		class'XComCoop_Session'.static.Get().SendDropReady("the film is in");
		if (class'XComCoop_Session'.static.Get().DropWaitsForHost())
		{
			if (DropGoWaitFrom < 0)
			{
				DropGoWaitFrom = DropInSeconds;
				`log("XComCoop_WatchReplayMgr: the drop from the Skyranger waits for the host's word",, 'XComCoop');
			}
			if (DropInSeconds - DropGoWaitFrom < class'XComCoop_Config'.default.DropInGoWaitSeconds)
			{
				return;
			}
			`log("XComCoop_WatchReplayMgr: no word from the host after "
				$ class'XComCoop_Util'.static.FormatSeconds(DropInSeconds - DropGoWaitFrom) $ " s; dropping now",, 'XComCoop');
		}
		if (!BuildDropIn())
		{
			EndDropIn("could not be put in for showing; left out");
			return;
		}
		bDropInBuilt = true;
		DropInBuiltAt = DropInSeconds;
		class'XComCoop_Session'.static.Get().NoteDropInStarted();
		return;
	}
	if (!class'XComGameStateVisualizationMgr'.static.VisualizerBusy())
	{
		// Not in the first moments: its first action may not have begun yet.
		if (DropInSeconds - DropInBuiltAt >= class'XComCoop_Config'.default.MatineeCheckSeconds)
		{
			EndDropIn("shown");
		}
	}
	else if (DropInSeconds >= class'XComCoop_Config'.default.DropInMaxSeconds)
	{
		EndDropIn("still playing; the mission goes on");
	}
}

/// The host's mission is over: show the rest of it, then stop. With bNoMoreFrames the connection is
/// closed, so what has arrived is all there will be; without it the mission's last frames may still
/// be on their way (Watching waits for the game state that ends the battle).
simulated function StopWhenCaughtUp(optional bool bNoMoreFrames)
{
	bStopWhenCaughtUp = true;
	if (bNoMoreFrames)
	{
		bLastFramesIn = true;
	}
}

/// Stops at once: the campaign after the mission is about to replace this history.
simulated function StopNow()
{
	GotoState('WatchOver');
}

simulated function int GetFrame()
{
	return CurrentHistoryFrame;
}

/// True when every frame that has arrived is in for showing, and nothing that is still being shown
/// is this player's to watch: nothing at all, or only the host's soldiers at work (GuardActions).
/// Before 04.12.2026 the player waited for everything the host did.
simulated function bool IsShownForOrders()
{
	if (CurrentHistoryFrame < `XCOMHISTORY.GetNumGameStates() - 1)
	{
		return false;
	}
	if (!class'XComGameStateVisualizationMgr'.static.VisualizerBusy())
	{
		return true;
	}
	if (bDropInActive || !class'XComCoop_Session'.static.Get().KeepsOrdersWhileHostActs())
	{
		return false;
	}
	if (bOnlyQuietLeft)
	{
		return true;
	}
	// The game lets its own player act while moves play, and holds the player back only for what blocks
	// it (a shot, a film, a pod that wakes: XComGameStateVisualizationMgr.VisualizerBlockingAbilityActivation,
	// which the HUD asks). The same here from 06.12.2026, when the client's player could not move a second
	// soldier before the first had stopped. The soldier that is still moving is left alone
	// (XComCoop_Session.NextOwnedUnitWithActions).
	return class'XComCoop_Config'.default.bClientOrdersDuringMoves && !bFilmWaits
		&& !`XCOMVISUALIZATIONMGR.VisualizerBlockingAbilityActivation();
}

simulated function bool IsCommanding()
{
	return IsInState('WaitForPlayerInput');
}

/// This game's own game states after Frame are being taken out of the history
/// (Session.DropOwnWatchStates); the replay goes on from Frame.
simulated function RewindTo(int Frame)
{
	if (CurrentHistoryFrame > Frame)
	{
		CurrentHistoryFrame = Frame;
		`XCOMHISTORY.SetCurrentHistoryIndex(Frame);
	}
}

// --- Putting the host's frames in ------------------------------------------------------------------

/// The tutorial flag: on while the player may give orders, and while a move or a film waits that
/// the game must not select a soldier for (GuardActions).
simulated function SetTutorialFlag()
{
	bInTutorial = bCommanding || bActionGuard;
}

/// Puts the frames that have arrived in for showing, in both states.
simulated function StepHostFrames()
{
	local XComTacticalController TacticalController;
	local int From;

	From = CurrentHistoryFrame;
	StepForwardStopFrame = `XCOMHISTORY.GetNumGameStates() - 1;
	// The game's flag for "the player picked a soldier while something was being shown". With it up,
	// the player's own camera stays where it stood when a camera of an action hands back to it
	// (X2Camera_FollowMouseCursor.Activated); with it down it goes on from where that camera looked,
	// which is with this player's own soldier after that soldier's move or shot. The game takes the
	// flag down when everything has been shown (XComTacticalController.OnVisualizationIdle), but not
	// in a game that runs no turn, as here: until 05.12.2026 it was put up here while orders were
	// given and then stayed up for the rest of the mission.
	TacticalController = XComTacticalController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	if (TacticalController != none)
	{
		TacticalController.bManuallySwitchedUnitsWhileVisualizerBusy = false;
	}
	// The frames' first actions run while they are put in (XComReplayMgr.StepReplayForward ticks the
	// visualization twice), and a move that begins in a replay without the tutorial flag selects its
	// soldier (X2Action_MoveBegin.Init): that takes the cameras from everything being shown, the one
	// that follows this player's own soldier too, and puts the other player's soldier under this
	// player's cursor. So the flag is up while the frames go in. Except for an evacuation: built with
	// the flag up it shows the tutorial's closing film and nothing else
	// (X2Ability_DefaultAbilitySet.EvacAbility_BuildVisualization).
	bInTutorial = !class'XComCoop_Session'.static.Get().FramesHaveEvacuation(From + 1, StepForwardStopFrame);
	StepReplayForward();
	SetTutorialFlag();
	// Before any of it plays: what the host's soldiers were ordered to do leaves this player's
	// camera alone, and a film or a move among the new frames is looked at.
	class'XComCoop_Session'.static.Get().QuietOtherPlayersActions(From);
	GuardActions();
}

// --- Films of units made during the mission ---------------------------------------------------------
//
// The game streams in the films of a kind of unit when such a unit is made (XComGameState_Unit.
// PostCreateInit: AddStreamingCinematicMaps), and those of every unit on the map when a mission loads
// (X2TacticalGameRuleset.AddCharacterStreamingCinematicMaps). A unit made during the mission is made in
// the host's game; this game only gets its game state, so its films were never streamed in here. The
// client's log of 06.12.2026 has "No matinees found for prefix CIN_ChosenAssassinM1_Reveal": the
// Chosen's reveal is such a film, and it is the film that opens the screen with the Chosen's strengths
// and weaknesses (X2Action_RevealAIBegin.OnRemoteEvent: CIN_ChosenRevealUIStart). The client's player
// saw neither. So before frames go in, the films of every kind of unit in them are streamed in here,
// and the frames wait until they are loaded, for at most UnitFilmWaitSeconds.
//
// Read from the game's code and that line in the log; not yet seen running (built 06.12.2026).

/// True while the frames that have arrived wait for the films of their units.
simulated function bool FramesWaitForFilms(float DeltaTime)
{
	local int Last, i;

	if (!class'XComCoop_Config'.default.bClientStreamsUnitFilms)
	{
		return false;
	}
	Last = `XCOMHISTORY.GetNumGameStates() - 1;
	if (FilmsScannedTo < Last)
	{
		StreamUnitFilms(Max(FilmsScannedTo, CurrentHistoryFrame) + 1, Last);
		FilmsScannedTo = Last;
	}
	for (i = FilmMapsLoading.Length - 1; i >= 0; i--)
	{
		if (class'XComMapManager'.static.IsLevelLoaded(name(FilmMapsLoading[i]), true))
		{
			`log("XComCoop_WatchReplayMgr: the film map " $ FilmMapsLoading[i] $ " is in, after " $ FilmWaitSeconds $ " s",, 'XComCoop');
			FilmMapsLoading.Remove(i, 1);
		}
	}
	if (FilmMapsLoading.Length == 0)
	{
		return false;
	}
	FilmWaitSeconds += DeltaTime;
	if (FilmWaitSeconds >= class'XComCoop_Config'.default.UnitFilmWaitSeconds)
	{
		`log("XComCoop_WatchReplayMgr: WARNING the film maps " $ JoinMaps(FilmMapsLoading) $ " are not in after " $ FilmWaitSeconds
			$ " s; the frames go in without them",, 'XComCoop');
		FilmMapsLoading.Length = 0;
		return false;
	}
	return true;
}

/// Streams in the films of every kind of unit in frames FromFrame to ToFrame that has not been looked
/// at yet (FramesWaitForFilms).
simulated function StreamUnitFilms(int FromFrame, int ToFrame)
{
	local XComGameStateHistory History;
	local XComGameState GameState;
	local XComGameState_Unit UnitState;
	local X2CharacterTemplate Template;
	local string MapName;
	local int i;

	History = `XCOMHISTORY;
	for (i = FromFrame; i <= ToFrame; i++)
	{
		GameState = History.GetGameStateFromHistory(i);
		if (GameState == none)
		{
			continue;
		}
		foreach GameState.IterateByClassType(class'XComGameState_Unit', UnitState)
		{
			if (FilmKindsSeen.Find(UnitState.GetMyTemplateName()) != INDEX_NONE)
			{
				continue;
			}
			FilmKindsSeen.AddItem(UnitState.GetMyTemplateName());
			Template = UnitState.GetMyTemplate();
			if (Template == none)
			{
				continue;
			}
			foreach Template.strMatineePackages(MapName)
			{
				if (MapName == "" || FilmMapsAsked.Find(MapName) != INDEX_NONE)
				{
					continue;
				}
				FilmMapsAsked.AddItem(MapName);
				if (class'XComMapManager'.static.IsLevelLoaded(name(MapName)))
				{
					continue;
				}
				if (FilmMapsLoading.Length == 0)
				{
					FilmWaitSeconds = 0;
				}
				// As the game itself does it (XComGameState_Unit.AddStreamingCinematicMaps).
				`MAPS.AddStreamingMap(MapName, , , false).bForceNoDupe = true;
				FilmMapsLoading.AddItem(MapName);
				`log("XComCoop_WatchReplayMgr: streaming in " $ MapName $ ", the films of " $ UnitState.GetMyTemplateName()
					$ " (frame " $ i $ "); the frames wait for it",, 'XComCoop');
			}
		}
	}
}

static function string JoinMaps(const out array<string> Maps)
{
	local string Joined;
	local int i;

	for (i = 0; i < Maps.Length; i++)
	{
		Joined $= (i > 0 ? ", " : "") $ Maps[i];
	}
	return Joined;
}

// --- The actions being shown -----------------------------------------------------------------------

/// Looks at every action that runs or waits. Right after frames are put in, and every
/// MatineeCheckSeconds while something is being shown.
///
/// While a replay plays, the game selects every soldier whose move it shows (X2Action_MoveBegin.Init:
/// in a replay that is not the tutorial), and every selection tells all actions that run or wait to
/// let go of their cameras (XComTacticalController.Visualizer_SelectUnit,
/// XComGameStateVisualizationMgr.HandleNewUnitSelection).
/// - Films: a film is only moved on while it has its camera (X2Action_PlayMatinee.Tick), so the
///   reveal of a pod that a soldier's move woke stood still until the action's time was up: the
///   film's length and fifteen seconds more. While a film waits or plays, the tutorial flag is on
///   and the game leaves the selection alone (bClientGuardsMatinees). A film that has lost its
///   camera all the same is ended at once (bClientFreesStuckMatinees).
/// - Moves: the selection itself takes this player's soldier, cursor and camera to the mover. While
///   a move of a soldier waits to begin, the flag is on as well (bQuietOtherPlayersActions). With it
///   this player's own soldier keeps the camera that follows its move, as in the host's game.
/// What else the flag changes for those seconds: zip mode is off, and the soldiers' remarks when the
/// game is not in English.
///
/// And it notes whether anything is left that this player has to watch (bOnlyQuietLeft): an action
/// that may still take the camera, or a film.
simulated function GuardActions()
{
	local XComCoop_Session Session;
	local X2Action Action;
	local X2Action_PlayMatinee Film;
	local X2Action_MoveBegin Move;
	local bool bMove, bHack, bLoud, bWanted;

	Session = class'XComCoop_Session'.static.Get();
	GuardCheckTime = 0;
	bFilmWaits = false;
	foreach DynamicActors(class'X2Action', Action)
	{
		if (Action.bCompleted)
		{
			continue;
		}
		// The hacking screen of this player's own soldier takes the player's input only with the flag
		// up; in a plain replay it starts the hack by itself (UIHackingScreen.StartScaryComputerLoopAkEvent).
		if (Session.IsOwnHack(Action))
		{
			bHack = true;
		}
		Film = X2Action_PlayMatinee(Action);
		if (Film != none)
		{
			bLoud = true;
			if (Film.bNewUnitSelected && Film.Matinees.Length > 0 && Film.IsInState('Executing'))
			{
				// Its camera is gone (or was never made), and nothing moves the film on.
				if (class'XComCoop_Config'.default.bClientFreesStuckMatinees && !Film.IsImmediateMode())
				{
					`log("XComCoop_WatchReplayMgr: " $ Film.Class.Name $ " plays a film without its camera (a soldier was selected meanwhile); ending it now",, 'XComCoop');
					Film.ForceImmediateTimeout();
				}
				continue;
			}
			bFilmWaits = true;
			continue;
		}
		if (!Action.bNewUnitSelected)
		{
			// It may still take the camera: this player's own soldier, the enemy, the mission.
			bLoud = true;
		}
		Move = X2Action_MoveBegin(Action);
		if (Move != none && Move.IsInState('WaitingToStart') && ReplaySelectsMover(Move))
		{
			bMove = true;
		}
	}
	bOnlyQuietLeft = !bLoud;
	bWanted = bHack || (bFilmWaits && class'XComCoop_Config'.default.bClientGuardsMatinees)
		|| (bMove && class'XComCoop_Config'.default.bQuietOtherPlayersActions);
	if (bWanted != bActionGuard)
	{
		bActionGuard = bWanted;
		SetTutorialFlag();
		`log("XComCoop_WatchReplayMgr: " $ (bWanted ? ((bHack ? "this player's own hack" : (bFilmWaits ? "a film" : "a soldier's move"))
			$ " waits or plays; the game selects no soldier for the moves shown meanwhile") : "no film, move or hack waits any more"),, 'XComCoop');
	}
}

/// Would the game select this move's soldier when the move begins? Every mover the AI does not
/// control (X2Action_MoveBegin.Init); a GREMLIN cannot be selected.
simulated function bool ReplaySelectsMover(X2Action_MoveBegin Move)
{
	local XGUnit Mover;
	local XComGameState_Unit UnitState;

	Mover = XGUnit(Move.Metadata.VisualizeActor);
	if (Mover == none)
	{
		return false;
	}
	UnitState = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(Mover.ObjectID));
	return UnitState != none && !UnitState.ControllingPlayerIsAI() && !UnitState.GetMyTemplate().bIsCosmetic;
}

/// Nothing is being shown, so no film or move is left either.
simulated function EndActionGuard()
{
	bFilmWaits = false;
	bOnlyQuietLeft = true;
	if (bActionGuard)
	{
		bActionGuard = false;
		SetTutorialFlag();
		`log("XComCoop_WatchReplayMgr: no film or move waits any more",, 'XComCoop');
	}
}

// --- What the game asks its tutorial -----------------------------------------------------------
//
// Only asked while bInTutorial is set: while orders are given, and while a film or a move waits
// (GuardActions).

/// The tutorial shows only the ability it wants next. Here every ability goes; the game asks
/// this by name for the two it would otherwise hide (the grenade icon, the evac button), and for
/// the tutorial's highlight on an icon, which is not wanted.
simulated function bool IsNextAbility(name TemplateName)
{
	return TemplateName == 'ThrowGrenade' || TemplateName == 'PlaceEvacZone';
}

/// The tutorial's highlight on the target it wants; not wanted.
simulated function bool IsTarget(int ObjectID)
{
	return false;
}

/// An action the player's HUD submitted, outside the state that takes orders: not now. Except what
/// the hacking screen of this player's own soldier submits when the player starts the hack: that
/// goes to the host whenever it comes (Session.SubmitHackChoice).
simulated function bool HandleSubmittedGameStateContext(XComGameStateContext SubmittedContext)
{
	return class'XComCoop_Session'.static.Get().SubmitHackChoice(SubmittedContext);
}

// The tutorial watches the visualization for the end of its own battle; this replay ends when
// the host says so.
event OnVisualizationBlockComplete(XComGameState AssociatedGameState)
{
}

/// An action from the ability bar was not sent (one order at a time, or it was not this player's to
/// give). The bar closes its targeting and plays the confirm sound for whatever it submits, unless
/// this flag says the tutorial did not take it (UITacticalHUD_AbilityContainer.ConfirmAbility, as
/// XComTutorialMgr does); then the targeting stays open. Not for a plain move: that does not come
/// from the bar (XComTacticalController.PerformPath), and the flag would wait there for the next ability.
simulated function KeepTargetingOpen(XComGameStateContext SubmittedContext)
{
	local XComGameStateContext_Ability Ability;
	local XComPlayerController LocalController;
	local XComPresentationLayer TacticalPres;

	Ability = XComGameStateContext_Ability(SubmittedContext);
	if (Ability == none || Ability.InputContext.AbilityTemplateName == 'StandardMove')
	{
		return;
	}
	LocalController = XComPlayerController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	if (LocalController == none)
	{
		return;
	}
	TacticalPres = XComPresentationLayer(LocalController.Pres);
	if (TacticalPres != none && TacticalPres.GetTacticalHUD() != none && TacticalPres.GetTacticalHUD().m_kAbilityHUD != none)
	{
		TacticalPres.GetTacticalHUD().m_kAbilityHUD.bTutorialMgrInvalidSubmission = true;
	}
}

// --- States -------------------------------------------------------------------------------------

state Watching
{
	event BeginState(Name PreviousStateName)
	{
		bOrderGiven = false;
		GuardCheckTime = 0;
	}

	event Tick(float DeltaTime)
	{
		if (bDropInActive)
		{
			TickDropIn(DeltaTime);
			return;
		}
		if (CurrentHistoryFrame < `XCOMHISTORY.GetNumGameStates() - 1)
		{
			if (!FramesWaitForFilms(DeltaTime))
			{
				StepHostFrames();
			}
			return;
		}
		if (!class'XComGameStateVisualizationMgr'.static.VisualizerBusy())
		{
			EndActionGuard();
			// Everything that has arrived has been shown. That is the end of the mission only when
			// nothing more can come, or the game state that ends the battle was among it: the host's
			// word that the mission is over is here before its last frames.
			if (bStopWhenCaughtUp && (bLastFramesIn || class'XComCoop_Session'.static.Get().MissionEndFrameIn()))
			{
				GotoState('WatchOver');
				return;
			}
		}
		else
		{
			GuardCheckTime += DeltaTime;
			if (GuardCheckTime >= class'XComCoop_Config'.default.MatineeCheckSeconds)
			{
				GuardActions();
			}
		}
		// The session asks IsShownForOrders: everything is in, and nothing of this player's own is
		// being shown any more.
		if (!bStopWhenCaughtUp && class'XComCoop_Session'.static.Get().ClientMayGiveOrders())
		{
			GotoState('WaitForPlayerInput');
		}
	}

Begin:
}

/// The player may give orders, one at a time. The name is the game's: XComTacticalController.
/// PerformPath only moves a soldier while the tutorial manager is in a state called this. The state
/// of the same name in XComTutorialMgr is replaced whole, its state code too (the label below).
state WaitForPlayerInput
{
	event BeginState(Name PreviousStateName)
	{
		bOrderGiven = false;
		bCommanding = true;
		SetTutorialFlag();
		bIsTutorialAllowingControls = true;
		class'XComCoop_Session'.static.Get().OnOrderModeBegan();
		// That drew the ability bar for this frame.
		HudDrawnFrame = CurrentHistoryFrame;
	}

	event EndState(Name NextStateName)
	{
		bCommanding = false;
		// It stays up while a film or a move waits (GuardActions).
		SetTutorialFlag();
		bIsTutorialAllowingControls = false;
		class'XComCoop_Session'.static.Get().OnOrderModeEnded();
		// No soldier under control while the host's frames play.
		SetInputState();
	}

	event Tick(float DeltaTime)
	{
		local XComCoop_Session Session;
		local int Last, From;

		Session = class'XComCoop_Session'.static.Get();
		// The order just given (its result is this player's to watch), or anything else that ends the
		// player's say: back to watching.
		if (bOrderGiven || Session.ClientMustStopOrders())
		{
			GotoState('Watching');
			return;
		}
		// The button that fires under an open aim: the game greys it out while the tutorial flag is up.
		Session.KeepShotButtonEnabled();
		// A soldier of the player's that was still on its way when the orders began, once it has arrived.
		Session.TickOrderMode();
		Last = `XCOMHISTORY.GetNumGameStates() - 1;
		if (CurrentHistoryFrame < Last)
		{
			// Frames from the host. With nothing in them but the host's own soldiers at work, they are
			// put in here and play while the player goes on giving orders. Anything else is watched
			// first (the enemy, a pod that wakes, the turn), as everything was before 04.12.2026.
			if (!Session.FramesKeepOrders(CurrentHistoryFrame + 1, Last))
			{
				GotoState('Watching');
				return;
			}
			if (FramesWaitForFilms(DeltaTime))
			{
				return;
			}
			From = CurrentHistoryFrame;
			StepHostFrames();
			// A frame of the mission's script goes in with the orders on; what it shows is known now.
			if (bFilmWaits || Session.ScriptShowsSomething(From) || !Session.OnFramesInOrderMode())
			{
				GotoState('Watching');
			}
			return;
		}
		if (class'XComGameStateVisualizationMgr'.static.VisualizerBusy())
		{
			GuardCheckTime += DeltaTime;
			if (GuardCheckTime >= class'XComCoop_Config'.default.MatineeCheckSeconds)
			{
				GuardActions();
				if (bFilmWaits)
				{
					GotoState('Watching');
				}
			}
		}
		else if (HudDrawnFrame != CurrentHistoryFrame)
		{
			// Frames went in while orders were given (the host's own soldiers at work), and all of it has
			// been shown now: the ability bar and the targets as the campaign is now. The game's own
			// redraw at this point does not run here (Session.OnOrderModeBegan says why). Not under an
			// aim that is open; then it is asked again until the aim is closed.
			if (Session.RefreshHudForOtherPlayer())
			{
				HudDrawnFrame = CurrentHistoryFrame;
			}
		}
	}

	/// The HUD submitted an action (a move, a shot, any ability). It is not done here: the host does
	/// it. True tells the HUD it went through, so it closes its targeting.
	simulated function bool HandleSubmittedGameStateContext(XComGameStateContext SubmittedContext)
	{
		// The hacking screen finalizing this player's own hack: never an order.
		if (class'XComCoop_Session'.static.Get().SubmitHackChoice(SubmittedContext))
		{
			return true;
		}
		// One at a time; after an order the state changes on the next tick.
		if (!bOrderGiven && class'XComCoop_Session'.static.Get().SubmitOrder(SubmittedContext))
		{
			bOrderGiven = true;
			return true;
		}
		KeepTargetingOpen(SubmittedContext);
		return false;
	}

Begin:
}

state WatchOver
{
	event BeginState(Name PreviousStateName)
	{
		bCommanding = false;
		bActionGuard = false;
		bFilmWaits = false;
		SetTutorialFlag();
		bIsTutorialAllowingControls = false;
		// The player is told here that the mission is over, not when the host's word came: that would
		// be before the last shot was shown.
		class'XComCoop_Session'.static.Get().OnWatchOver();
	}

	event Tick(float DeltaTime)
	{
	}

Begin:
}

defaultproperties
{
	// XComTutorialMgr's default is true; here the flag is on only while orders are given, and while
	// a film or a move waits (GuardActions).
	bInTutorial=false
	bIsTutorialAllowingControls=false
}
