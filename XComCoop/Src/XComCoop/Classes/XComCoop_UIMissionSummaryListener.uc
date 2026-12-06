//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UIMissionSummaryListener.uc
//  PURPOSE: Phase 5, step 1: the mission summary is the last screen of a mission, after its
//           last actions have played. The travel back to the Avenger comes after it, and no
//           connection may be open then, as at the start of a mission (27.11.2026).
//
//           When it shows, the host sends what is left of the mission (Session.
//           OnMissionSummaryShown); when it goes, the host closes the connection it listened on
//           during the mission (Session.EndMissionServer). Until 06.12.2026 the connection closed as
//           the summary showed, and the last frames, with the one that ends the battle, never
//           reached the client. Should the game leave the map some other way, the session closes
//           the connection first (CloseMissionForTravel).
//
//           Holds no reference to the screen.
//           ScreenClass is none and the screen is cast (CLAUDE.md): a summary that another mod
//           put in the game's place is a subclass, and must close the connection too.
//---------------------------------------------------------------------------------------
class XComCoop_UIMissionSummaryListener extends UIScreenListener;

event OnInit(UIScreen Screen)
{
	if (UIMissionSummary(Screen) == none)
	{
		return;
	}
	class'XComCoop_Session'.static.Get().OnMissionSummaryShown();
}

event OnRemoved(UIScreen Screen)
{
	if (UIMissionSummary(Screen) == none)
	{
		return;
	}
	class'XComCoop_Session'.static.Get().EndMissionServer();
}

defaultproperties
{
	ScreenClass = none
}
