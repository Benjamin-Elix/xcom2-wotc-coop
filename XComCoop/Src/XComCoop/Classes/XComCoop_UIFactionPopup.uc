//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UIFactionPopup.uc
//  PURPOSE: Phase 2: the client's copy of the host's faction popup (a faction met, or more
//           influence with it), shown by XComCoop_Session.ShowHostScreen. The host's game
//           already triggered the events this screen triggers, and it shows the popups that
//           follow it (new Resistance Orders, covert action rewards), which come to the client
//           as popups of their own. So this copy only shows and closes.
//---------------------------------------------------------------------------------------
class XComCoop_UIFactionPopup extends UIFactionPopup;

function TriggerFactionPopupEvents(XComGameState_ResistanceFaction FactionState)
{
	// The host's game did this.
}

simulated public function OnContinue()
{
	`HQPRES.m_kAvengerHUD.NavHelp.ClearButtonHelp();
	CloseScreen();
}
