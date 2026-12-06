//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_QuietAction.uc
//  PURPOSE: Phase 5: a soldier's action takes the camera only from the player who commands it.
//
//           The game shows a game state with a tree of actions (X2Action), and several of them
//           take the camera: the one that follows a move, the action camera of a shot, the
//           look-at before an ability. Every one of them leaves the camera alone when the action
//           is marked bNewUnitSelected. The game sets that mark on all actions that run or wait
//           when its player selects another soldier or confirms the next ability
//           (XComGameStateVisualizationMgr.HandleNewUnitSelection): "the player has moved on, do
//           not pull the camera back".
//
//           That is what the other player's soldiers should be to this player. The mark can only
//           be written by X2Action and its subclasses, and the game's own way sets it on every
//           action at once. So this class exists to set it on one action: the session picks the
//           actions that show what the other player ordered (XComCoop_Session.
//           QuietOtherPlayersActions). It is never spawned.
//---------------------------------------------------------------------------------------
class XComCoop_QuietAction extends X2Action;

/// Tells one action to leave the camera alone, as the game does for every action when its player
/// selects another soldier. True when the action was not marked before. An action that is done is
/// left as it is, unless bEvenWhenDone: the first action of everything being shown is read for its
/// mark long after it is done (X2Camera_FollowMouseCursor.ShouldScrollCamera).
static function bool Quiet(X2Action Action, optional bool bEvenWhenDone)
{
	if (Action == none || Action.bNewUnitSelected || (Action.bCompleted && !bEvenWhenDone))
	{
		return false;
	}
	Action.bNewUnitSelected = true;
	if (Action.IsInState('Executing'))
	{
		// It runs already (marked a frame late): a camera it holds goes too, as when the game sets
		// the mark. Not for an action that has not begun: it has no camera to give up, and some
		// answer this call by cutting themselves short (X2Action_Evac removes the soldier and the
		// rope at once), which the other player would only see as a soldier vanishing.
		Action.HandleNewUnitSelection();
	}
	return true;
}
