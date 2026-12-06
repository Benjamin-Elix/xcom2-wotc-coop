//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UIHackingScreen.uc
//  PURPOSE: Phase 5: the client can back out of a hack on its own hacking screen.
//
//           The game's hacking screen has no cancel while a replay runs (UIHackingScreen.
//           CanCancel): a replay only shows what was done. The client's game shows the host's
//           mission as a replay, so the client's player could not back out of a hack once the
//           screen was open (04.12.2026). For the hack of the client's own soldier the screen is
//           no replay to its player: the player decides there (XComCoop_Session.SubmitHackChoice).
//
//           The answer belongs to the screen's class, so Config/XComEngine.ini names this class
//           in the place of UIHackingScreen (ModClassOverrides). It is the game's screen in
//           everything else. Cancelling goes the game's own way from there: the button, Esc and
//           the right mouse button call OnCancel, which submits the ability that cancels the
//           hack; the replay manager hands that to the session, which sends it to the host.
//---------------------------------------------------------------------------------------
class XComCoop_UIHackingScreen extends UIHackingScreen;

simulated function bool CanCancel()
{
	if (class'XComCoop_Session'.static.Get().OwnsHackScreen(self))
	{
		// As the game's own rule, without the replay: a SKULLJACK cannot be taken back.
		return !m_SkullJacking && !m_SkullMining;
	}
	return super.CanCancel();
}
