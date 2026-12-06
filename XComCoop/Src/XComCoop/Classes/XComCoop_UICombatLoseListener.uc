//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UICombatLoseListener.uc
//  PURPOSE: Phase 5: a mission that is lost with the squad wiped out (or an objective that
//           must not fail) ends on this screen and not on the mission summary
//           (X2TacticalGameRuleset.EndTacticalGame, bPromptForRestart). The player then
//           restarts the mission, loads a save or leaves for the main menu, and each of those
//           leaves the mission's map. The host closes the connection it listened on here, as
//           it does when the summary shows (XComCoop_UIMissionSummaryListener,
//           Session.EndMissionServer): no connection may be open when the host's game changes
//           map (03.12.2026: the host's game crashed leaving a mission with one open).
//           Restarting is the game's own RestartLevel, in machine code; whether the session's
//           other guard sees that coming (GameEngine.TravelURL, Session.GlobalTick) is not
//           known, so the connection is closed before the player chooses.
//           A mission that is restarted listens again when its first turn begins
//           (Session.StartMissionServer), and the other player's game joins it again by itself.
//           Holds no reference to the screen. ScreenClass is none and the screen is cast
//           (CLAUDE.md), so another mod's version of the screen counts too.
//---------------------------------------------------------------------------------------
class XComCoop_UICombatLoseListener extends UIScreenListener;

event OnInit(UIScreen Screen)
{
	if (UICombatLose(Screen) == none)
	{
		return;
	}
	class'XComCoop_Session'.static.Get().EndMissionServer();
}

defaultproperties
{
	ScreenClass = none
}
