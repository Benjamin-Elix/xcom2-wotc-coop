//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UIAdventOperations.uc
//  PURPOSE: Phase 2: the client's copy of the host's Dark Events at the end of the month,
//           shown by XComCoop_Session.ShowHostScreen. Revealing a secret Dark Event here goes
//           to the host as a request (XComCoop_Requests.RevealDarkEvent). The game's screen
//           opens the Resistance Orders when it closes; the host's orders come here by
//           themselves (XComCoop_UIStrategyPolicy), so this copy only closes.
//---------------------------------------------------------------------------------------
class XComCoop_UIAdventOperations extends UIAdventOperations;

simulated function CloseScreen()
{
	HQPRES().m_kAvengerHUD.NavHelp.ClearButtonHelp();
	super(UIX2SimpleScreen).CloseScreen();
}
