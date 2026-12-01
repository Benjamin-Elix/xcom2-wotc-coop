//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UIResistanceReport_ChosenEvents.uc
//  PURPOSE: Phase 2: the client's copy of the host's monthly report on the Chosen, shown by
//           XComCoop_Session.ShowHostScreen. The game's screen clears the Chosen's monthly
//           activities when it closes and opens the Dark Events; the host's game does both,
//           and the host's Dark Events come here by themselves. So this copy only closes.
//---------------------------------------------------------------------------------------
class XComCoop_UIResistanceReport_ChosenEvents extends UIResistanceReport_ChosenEvents;

simulated function CloseScreen()
{
	PlayChosenSound("ChosenEndOfMonth_Stop");
	`XCOMGRI.DoRemoteEvent('HideChosenDarkEventTint');
	HQPRES().m_kAvengerHUD.NavHelp.ClearButtonHelp();
	super(UIX2SimpleScreen).CloseScreen();
}
