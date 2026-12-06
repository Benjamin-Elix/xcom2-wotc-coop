//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UIMissionSummary.uc
//  PURPOSE: Phase 5, client: the host's mission summary (Mission Complete, Mission Failed) in the
//           client's game, when the last of the host's mission has been shown there
//           (XComCoop_Session.OnWatchOver).
//
//           The game's screen reads everything from the mission's history (the battle data, the
//           soldiers, the objectives), and the client's game has that history. What it does on
//           Continue belongs to the host's game: it takes a mission photo and lets the rules go on to
//           the travel back (UIMissionSummary.CloseScreen). Here Continue only closes the screen;
//           this game follows when the host's does (XComCoop_Session.RideHome). No photos are taken
//           here: they are the host's campaign's.
//
//           The co-op listener for the summary sees this screen too (it is a UIMissionSummary); what
//           it does there is the host's only (XComCoop_Session.OnMissionSummaryShown, EndMissionServer).
//           Not yet seen running (built 06.12.2026).
//---------------------------------------------------------------------------------------
class XComCoop_UIMissionSummary extends UIMissionSummary;

simulated function InitScreen(XComPlayerController InitController, UIMovie InitMovie, optional name InitName)
{
	super.InitScreen(InitController, InitMovie, InitName);
	if (m_PosterButton != none)
	{
		m_PosterButton.Hide();
	}
}

simulated function CloseScreenTakePhoto()
{
	CloseScreen();
}

simulated function CloseThenOpenPhotographerScreen()
{
}

simulated function CloseThenOpenPhotographerScreenButton(UIButton Button)
{
}

simulated function CloseScreen()
{
	if (bClosingScreen)
	{
		return;
	}
	bClosingScreen = true;
	// Not the game's: it lets the rules go on to the travel back, which is the host's.
	super(UIScreen).CloseScreen();
	class'XComCoop_Session'.static.Get().OnClientSummaryClosed();
}
