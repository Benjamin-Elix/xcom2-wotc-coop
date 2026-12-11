//---------------------------------------------------------------------------------------
//  FILE:    X2DownloadableContentInfo_XComCoop.uc
//  PURPOSE: Entry point for the co-op mod. The game calls the static events on this class
//           (OnLoadedSavedGame, InstallNewCampaign, OnPostTemplatesCreated, ...).
//           DLCIdentifier is set in Config/XComGame.ini.
//
//           Also holds the permanent diagnostic console commands (need -allowconsole).
//---------------------------------------------------------------------------------------
class X2DownloadableContentInfo_XComCoop extends X2DownloadableContentInfo;

/// Once, when the game starts. Phase 5, step 3: the tactical rules get this mod's observer, which sees
/// the host's End Turn before it is done (XComCoop_TurnObserver). The rules make their observers from
/// the list on their class default object when a mission starts (X2GameRuleset.
/// BuildLocalStateObjectCache); the Highlander opened that list for mods (issue #481).
static event OnPostTemplatesCreated()
{
	local X2TacticalGameRuleset Rules;

	Rules = X2TacticalGameRuleset(class'XComEngine'.static.GetClassDefaultObject(class'X2TacticalGameRuleset'));
	if (Rules != none && Rules.EventObserverClasses.Find(class'XComCoop_TurnObserver') == INDEX_NONE)
	{
		Rules.EventObserverClasses.AddItem(class'XComCoop_TurnObserver');
		`log("XComCoop: the tactical rules have the co-op turn observer (" $ Rules.EventObserverClasses.Length $ " observers)",, 'XComCoop');
	}
	// Phase 5: the other player's shots do not hold this player's controls, and a finalized hack finds
	// its place in what is shown when its hack was not shown here.
	class'XComCoop_Templates'.static.Patch();
}

/// Runs for every load into strategy, including the client entering the host's campaign.
static event OnLoadedSavedGameToStrategy()
{
	class'XComCoop_Session'.static.Get().OnLoadedToStrategy();
}

/// Highlander (issue #647): near the end of every load into tactical. Phase 5: the client watching
/// the host's mission lets this mod's replay manager take over there (Session.OnTacticalLoaded).
static event OnLoadedSavedGameToTactical()
{
	class'XComCoop_Session'.static.Get().OnTacticalLoaded();
}

/// Just before a mission starts (strategy -> tactical).
static event OnPreMission(XComGameState StartGameState, XComGameState_MissionSite MissionState)
{
	class'XComCoop_Session'.static.Get().OnMissionStart();
}

/// Back on the Avenger after a mission, once the post-mission sequence is over.
static event OnExitPostMissionSequence()
{
	class'XComCoop_Session'.static.Get().OnBackFromMission();
}

/// Highlander (issue #395): which intro a mission's start shows. Phase 5, host: in a mission started together,
/// while the mission's first frame is built, its drop from the Skyranger is left out; this mod shows it when
/// the other player's game has the mission too (XComCoop_Session, "the drop from the Skyranger for both").
/// The rest of the intro's definition is left as it is, and other mods' answers count at all other times.
static function bool UseAlternateMissionIntroDefinition(MissionDefinition ActiveMission, int OverrideType, string OverrideTag, out MissionIntroDefinition MissionIntro)
{
	if (MissionIntro.MatineePackage == "" || !class'XComCoop_Session'.static.Get().SkipsOwnDropIn())
	{
		return false;
	}
	MissionIntro.MatineePackage = "";
	return true;
}

/// Called for every popup the game shows (XComPresentationLayerBase.DisplayDynamicPopupImmediate).
/// We only watch; returning false leaves the handling to the game.
static function bool DisplayQueuedDynamicPopup(X2StrategyGameRulesetDataStructures.DynamicPropertySet PropertySet)
{
	class'XComCoop_Session'.static.Get().OnPopupShown(PropertySet);
	return false;
}

/// Prints what the compatibility check sends to the other player.
exec function CoopCompatInfo()
{
	local XComCoop_CompatInfo Info;
	local int i;

	Info = class'XComCoop_CompatInfo'.static.BuildLocal();
	Say("CoopCompatInfo: " $ Info.Summary());
	for (i = 0; i < Info.Mods.Length; i++)
	{
		Say("  " $ Info.Mods[i].DLCName $ " (" $ Info.Mods[i].FriendlyName $ ")");
	}
}

/// Hosts over plain IP instead of Steam, the same as USE IP on the co-op screen. Run it on
/// the Avenger. For two copies of the game on one PC, or a VPN such as Hamachi.
exec function CoopHostLocal()
{
	class'XComCoop_UILobby'.static.Open();
	class'XComCoop_Session'.static.Get().HostOverIP();
}

/// In the main menu: joins a host over plain IP, the same as JOIN BY IP on the co-op screen.
/// Without an address it uses LocalTestAddress from XComCoop.ini (this PC).
exec function CoopJoinLocal(optional string Address)
{
	if (!class'XComCoop_Util'.static.IsInShell())
	{
		Say("CoopJoinLocal: only from the main menu");
		return;
	}
	if (Address == "")
	{
		Address = class'XComCoop_Config'.default.LocalTestAddress;
	}
	class'XComCoop_UILobby'.static.Open();
	class'XComCoop_Session'.static.Get().JoinOverIP(Address);
}

/// Phase 5, step 1: on the Avenger, while the host is on a mission and this game is connected:
/// loads the host's mission here to watch it. The same as WATCH MISSION on the co-op screen.
exec function CoopWatchMission()
{
	class'XComCoop_Session'.static.Get().RequestWatch();
}

/// Phase 5, step 2: in the host's mission, on this side's turn: the next of this player's soldiers
/// that can still act. The game's own ways to change soldier (Tab, clicking one) are off while a
/// client gives orders (XComCoop_WatchReplayMgr); the co-op panel's buttons do the same.
exec function CoopSoldier()
{
	class'XComCoop_Session'.static.Get().SelectNextOwnedUnit();
}

/// Phase 5, step 3: in a mission, on this side's turn: this player is done for the turn. The same as
/// END TURN on the co-op panel (client); on the host, the game's own End Turn.
exec function CoopEndTurn()
{
	class'XComCoop_Session'.static.Get().RequestEndTurn();
}

/// Phase 5, step 3, host only: ends XCOM's turn now, without waiting for the other player's END TURN
/// (for when that player is away from the keyboard).
exec function CoopForceEndTurn()
{
	class'XComCoop_Session'.static.Get().ForceEndTurn();
}

/// Phase 5, a trial, host: CoopFrameSync 1 sends a mission's new frames one by one instead of the game's
/// own way (XComCoop_Session.MirrorSend); CoopFrameSync 0 goes back. For this game session.
exec function CoopFrameSync(optional int On = 1)
{
	class'XComCoop_Session'.static.Get().SetFrameSync(On != 0);
}

/// Phase 5, host: the mission waits for the other player before the drop from the Skyranger; this goes on
/// without it. The same as the button on the waiting dialog.
exec function CoopDropNow()
{
	class'XComCoop_Session'.static.Get().StopDropHold();
}

/// Phase 5, step 4: on squad select: the mission is for both players, or for this one alone. The
/// same as the button at the top of the screen.
exec function CoopTogether()
{
	class'XComCoop_Session'.static.Get().ToggleTogether();
}

/// Phase 5, step 6, client: opens this player's side of the host's squad select again after it was
/// closed here. The same as the button on the CO-OP screen.
exec function CoopSquad()
{
	class'XComCoop_Session'.static.Get().ReopenSquadSelect();
}

/// Prints to the console window and to Launch.log (tag XComCoop).
static function Say(string Msg)
{
	local GameViewportClient Viewport;

	`log(Msg,, 'XComCoop');

	Viewport = class'Engine'.static.GetEngine().GameViewport;
	if (Viewport != none && Viewport.ViewportConsole != none)
	{
		Viewport.ViewportConsole.OutputTextLine("[XComCoop] " $ Msg);
	}
}
