//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UIMissionSummaryListener.uc
//  PURPOSE: Phase 5, step 1: the mission summary is the last screen of a mission, after its
//           last actions have played. The host closes the connection it listened on during the
//           mission here (Session.EndMissionServer): the travel back to the Avenger comes next,
//           and no connection may be open then, as at the start of a mission (27.11.2026).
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
	class'XComCoop_Session'.static.Get().EndMissionServer();
}

defaultproperties
{
	ScreenClass = none
}
