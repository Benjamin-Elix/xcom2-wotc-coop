//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UIResistanceReport.uc
//  PURPOSE: Phase 2: the client's copy of the host's monthly Resistance Report, shown by
//           XComCoop_Session.ShowHostScreen. The game's screen resets the month's
//           activities when it closes and opens the next report; the host's game does both,
//           and the host's next screen comes here by itself. So this copy only closes.
//---------------------------------------------------------------------------------------
class XComCoop_UIResistanceReport extends UIResistanceReport;

simulated function CloseScreen()
{
	HQPRES().m_kAvengerHUD.NavHelp.ClearButtonHelp();
	super(UIX2SimpleScreen).CloseScreen();
}
