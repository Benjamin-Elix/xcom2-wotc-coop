//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_TurnObserver.uc
//  PURPOSE: Phase 5, step 3: sees every action before the tactical rules do it.
//
//           The rules call their event observers right before a submitted action is turned
//           into a game state (X2GameRuleset.SubmitGameStateContext,
//           PreBuildGameStateFromContext). That is the one place a mod can catch the host's
//           End Turn before it happens: the host's own controller submits it
//           (XGPlayer.EndTurn, a "skip turn" rule), and nothing else asks first. The session
//           decides there whether the turn may end (XComCoop_Session.OnPreBuildContext):
//           in a shared mission, not before both players are done.
//
//           The class is added to the tactical ruleset's list of observers once, at startup
//           (X2DownloadableContentInfo_XComCoop.OnPostTemplatesCreated; the Highlander opened
//           the list for mods, issue #481). The rules make one object of it per mission, owned
//           by the ruleset, so it goes with the map. It keeps no state of its own.
//---------------------------------------------------------------------------------------
class XComCoop_TurnObserver extends Object implements(X2GameRulesetEventObserverInterface);

event Initialize()
{
}

event CacheGameStateInformation()
{
}

event PreBuildGameStateFromContext(XComGameStateContext NewGameStateContext)
{
	class'XComCoop_Session'.static.Get().OnPreBuildContext(NewGameStateContext);
}

event InterruptGameState(XComGameState NewGameState)
{
}

event PostBuildGameState(XComGameState NewGameState)
{
}
