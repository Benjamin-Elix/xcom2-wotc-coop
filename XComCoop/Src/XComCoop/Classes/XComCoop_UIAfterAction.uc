//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UIAfterAction.uc
//  PURPOSE: Phase 5, client: the game's after action report for a mission played in the host's
//           game. The game's screen holds both the Skyranger landing on the Avenger and the
//           report with the soldiers lined up, so this copy shows both.
//
//           The host's own report runs first: the client gets the campaign when the host is
//           through its post mission sequence (XComCoop_Session.OnBackFromMission). By then
//           the host's game has taken the dead and the wounded out of XComHQ.Squad and cleared
//           XComHQ.MissionRef (RemoveInvalidSoldiersFromSquad, ExitPostMissionSequence). So
//           this copy reads the headquarters as it was in the history frame before that
//           (PastFrame, found by XComCoop_Session.FindAfterActionFrame): an older version of
//           the same state object, read only.
//
//           Nothing here changes the campaign: no game state is made. Continue closes the
//           screen and opens a copy of the loot screen that follows on the host, which only
//           lists the loot (XComCoop_UILootRecovered; the game's own adds it); without loot it
//           puts the Avenger back itself (EndPostMission). The voice lines of the walk up are
//           left out (they are set off by game states).
//
//           Read from the game's code (UIAfterAction, Highlander's copy); not yet seen running
//           with two players (built 05.12.2026).
//---------------------------------------------------------------------------------------
class XComCoop_UIAfterAction extends UIAfterAction;

// The history index of the headquarters to show: set by the session before the screen is pushed.
var int PastFrame;

simulated function InitScreen(XComPlayerController InitController, UIMovie InitMovie, optional name InitName)
{
	local int i, ListWidth;

	super.InitScreen(InitController, InitMovie, InitName);

	// The game placed the list by the squad as it is now; the squad shown may have more soldiers.
	for (i = 0; i < XComHQ.Squad.Length; ++i)
	{
		if (XComHQ.Squad[i].ObjectID > 0)
		{
			ListWidth += (class'UIAfterAction_ListItem'.default.width + m_kSlotList.itemPadding);
		}
	}
	m_kSlotList.SetX(Clamp((Movie.UI_RES_X / 2) - (ListWidth / 2), 100, Movie.UI_RES_X / 2));
}

/// The game's InitScreen reads the headquarters and then calls this before anything else uses the
/// squad; every later look at XComHQ.Squad and XComHQ.MissionRef on this screen sees the past one.
simulated function UpdateData()
{
	UsePastHeadquarters();
	super.UpdateData();
}

function UsePastHeadquarters()
{
	local XComGameState_HeadquartersXCom Past;

	if (PastFrame <= 0 || XComHQ == none)
	{
		return;
	}
	Past = XComGameState_HeadquartersXCom(`XCOMHISTORY.GetGameStateForObjectID(XComHQ.ObjectID, , PastFrame));
	if (Past != none)
	{
		XComHQ = Past;
	}
}

/// The game's own, and a timer after it: the report's cards come up when the map's film says so
/// (the remote event PostM_ShowSoldierHUD). Should that word never come here, the screen would stay
/// hidden with the camera on the roof. After AfterActionSceneSeconds the report shows anyway.
function StartPostMissionCinematic()
{
	super.StartPostMissionCinematic();
	SetTimer(class'XComCoop_Config'.default.AfterActionSceneSeconds, false, nameof(ShowWithoutTheFilm));
}

function ShowWithoutTheFilm()
{
	if (bRecievedShowHUDRemoteEvent)
	{
		return;
	}
	`log("After action report: the landing never said the soldiers are out; showing the report anyway",, 'XComCoop');
	if (!bWalkupStarted)
	{
		GotoState('Cinematic_PawnsWalkingUp');
	}
	OnRemoteEvent('PostM_ShowSoldierHUD');
	if (!bRecievedShowHUDRemoteEvent)
	{
		// Another screen is on top, and the game takes that word only on top. The keys and the
		// Continue button work when this screen is back.
		bRecievedShowHUDRemoteEvent = true;
	}
}

/// The host's game makes photos of the dead here; they belong to the host's campaign.
function LoadPhotoboothAutoGenDeadSoldiers()
{
}

/// The game promotes from here with the report as its stage. Left for the Armory on the client until
/// the report itself has been seen working.
simulated function OnPromote(StateObjectReference UnitRef)
{
	class'XComCoop_Session'.static.Get().NoteAfterActionPromote();
}

/// The game's Continue takes the dead and the wounded out of the squad, tells the rules that the
/// report is over and opens the loot screen. The host has done all of that; here the screen closes
/// and the copy of the loot screen comes (XComCoop_Session.ShowClientLoot); without loot the Avenger
/// comes back at once.
simulated function OnContinue()
{
	`XCOMGRI.DoRemoteEvent('CIN_ExitRooftopLineup');
	`GAME.GetGeoscape().m_kBase.SetAvengerCapVisibility(false);

	CloseScreen();

	if (!class'XComCoop_Session'.static.Get().ShowClientLoot(PastFrame))
	{
		EndPostMission();
	}
}

/// Client, after the report (and the loot screen, XComCoop_UILootRecovered): the Avenger comes back the
/// way the game does it at the end of its post mission sequence (XComHQPresentationLayer.
/// ExitPostMissionSequence), without its game state.
static function EndPostMission()
{
	local XComHQPresentationLayer HQPres;
	local XGBase AvengerBase;

	HQPres = `HQPRES;
	AvengerBase = `GAME.GetGeoscape().m_kBase;

	`XCOMGRI.DoRemoteEvent('PostMissionDone');
	AvengerBase.SetPostMissionSequenceVisibility(false);
	`XSTRATEGYSOUNDMGR.PlayBaseViewMusic();
	HQPres.ClearToFacilityMainMenu();
	AvengerBase.m_kCrewMgr.RefreshFacilityPatients();
	AvengerBase.m_kCrewMgr.RefreshMemorialPolaroids();
	AvengerBase.m_kCrewMgr.RefreshWantedCaptures();

	class'XComCoop_Session'.static.Get().OnAfterActionClosed();
}

// The same state as the game's, with one function replaced: the game sets off its voice lines with
// game states of its own here.
state Cinematic_PawnsWalkingUp
{
	function WalkUpEvent()
	{
	}
}
