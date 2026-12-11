//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_Action_HoldForPlayer.uc
//  PURPOSE: Phase 5, host: the action of the hold before the drop from the Skyranger
//           (XComCoop_DropHold). It is done when the session lets the mission go on
//           (XComCoop_Session.TickDropHold, ReleaseDropHold); until then everything shown after
//           it waits, and the rules wait for what is shown before the mission's first turn.
//
//           The session keeps its own limit (DropInHoldSeconds). The visualization's own limit
//           would end the action after ten seconds (X2Action.TimeoutSeconds), so it has none.
//---------------------------------------------------------------------------------------
class XComCoop_Action_HoldForPlayer extends X2Action;

function bool IsTimedOut()
{
	return false;
}

simulated state Executing
{
Begin:
	while (class'XComCoop_Session'.static.Get().IsDropHeld())
	{
		Sleep(0.0f);
	}
	CompleteAction();
}
