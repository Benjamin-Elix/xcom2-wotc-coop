//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UITacticalHUD_MouseControls.uc
//  PURPOSE: Phase 5, client: the buttons at the bottom left of the tactical HUD (previous soldier,
//           next soldier, End Turn) in the host's mission.
//
//           The game's buttons do nothing while a tutorial runs (OnAccept: "In the tutorial, play
//           negative sound to reinforce to the player that they can't click the end turn button"),
//           and the client's game shows the host's mission with a tutorial manager
//           (XComCoop_WatchReplayMgr). On 06.12.2026 the client's player pressed End Turn and nothing
//           happened. Here those three go to the session, which does what the keys do there
//           (XComCoop_Session.OnClientHudButton). Everywhere else this is the game's own control.
//
//           Put in place of the game's with ModClassOverrides (Config/XComEngine.ini).
//---------------------------------------------------------------------------------------
class XComCoop_UITacticalHUD_MouseControls extends UITacticalHUD_MouseControls;

simulated function bool OnAccept()
{
	local int Button;

	if (UITacticalHUD(screen) != none && !UITacticalHUD(screen).m_isMenuRaised)
	{
		Button = 0;
		if (m_iCurrentSelection == m_optEndTurn)
		{
			Button = 1;
		}
		else if (m_iCurrentSelection == m_optNextSoldier)
		{
			Button = 2;
		}
		else if (m_iCurrentSelection == m_optPrevSoldier)
		{
			Button = 3;
		}
		if (Button != 0 && class'XComCoop_Session'.static.Get().OnClientHudButton(Button))
		{
			return true;
		}
	}
	return super.OnAccept();
}
