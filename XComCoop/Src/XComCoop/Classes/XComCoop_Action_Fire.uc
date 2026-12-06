//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_Action_Fire.uc
//  PURPOSE: Phase 5: a shot of the other player's soldier does not hold this player's controls.
//
//           While a shot is shown, the game takes no new ability, no change of soldier and no
//           click to move (XComGameStateVisualizationMgr.VisualizerBlockingAbilityActivation asks
//           every action that runs; X2Action_Fire says yes). That is right for the player whose
//           soldier shoots. The other player has its own soldiers to command, and what it orders
//           is checked against the campaign as it is anyway (XComGameStateContext_Ability.Validate).
//
//           The answer belongs to the action's class, so the shot needs a class of this mod's.
//           The ability templates name the class their shot is shown with (ActionFireClass);
//           XComCoop_Templates puts this one in where the game's own stood. It is the game's shot
//           in everything, until the session marks one as the other player's
//           (XComCoop_Session.QuietOtherPlayersActions).
//---------------------------------------------------------------------------------------
class XComCoop_Action_Fire extends X2Action_Fire;

// The other player ordered this shot.
var bool bOtherPlayers;

event bool BlocksAbilityActivation()
{
	return !bOtherPlayers;
}
