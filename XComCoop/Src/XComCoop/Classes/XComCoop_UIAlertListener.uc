//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UIAlertListener.uc
//  PURPOSE: Phase 2: some popups the client's own game shows are ones the host's game shows
//           too, and the host's come to the client anyway (ClientHostOnlyAlerts in
//           XComCoop.ini: new Resistance Orders, the intro to them). They came twice, and
//           again each time the client opened the orders, because what clears them is undone
//           on the client (29.11.2026). On the client this closes its own one at once; the
//           host's are marked (XComCoop_Session.HOST_POPUP_KEY).
//
//           Keeps no reference to the screen (the listener lives for the whole game).
//---------------------------------------------------------------------------------------
class XComCoop_UIAlertListener extends UIScreenListener;

event OnInit(UIScreen Screen)
{
	local XComCoop_Session Session;
	local UIAlert Alert;

	Session = class'XComCoop_Session'.static.Get();
	Alert = UIAlert(Screen);
	if (Alert == none || Session.bIsHost || !Session.IsWatching())
	{
		return;
	}
	if (class'XComCoop_Config'.default.ClientHostOnlyAlerts.Find(Alert.eAlertName) == INDEX_NONE)
	{
		return;
	}
	if (class'X2StrategyGameRulesetDataStructures'.static.GetDynamicBoolProperty(Alert.DisplayPropertySet, class'XComCoop_Session'.const.HOST_POPUP_KEY))
	{
		return;
	}
	`log("Session: closed the client's own popup " $ Alert.eAlertName $ "; the host's comes with the host's popups",, 'XComCoop');
	Alert.CloseScreen();
}

defaultproperties
{
	// None, and the screen is cast in OnInit (CLAUDE.md): another mod's version of it counts too.
	ScreenClass = none;
}
