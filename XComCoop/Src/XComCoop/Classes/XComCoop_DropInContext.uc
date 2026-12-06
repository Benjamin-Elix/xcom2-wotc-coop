//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_DropInContext.uc
//  PURPOSE: Phase 5, client: the drop from the Skyranger at the start of a mission played in
//           the host's game.
//
//           The game shows the drop as part of what the mission's first game state shows
//           (XComGameStateContext_TacticalGameRule.ContextBuildVisualization, the tactical
//           game start), and only while that game state is the history's start state: in the
//           game where the mission is new. The client's game loads the mission as a save, with
//           the squad already on the ground, so it never sees it.
//
//           This is a context that belongs to no game state of the history. Like the one the
//           game makes to bring every unit in line with a frame it jumps to
//           (XComGameStateVisualizationMgr.BuildVisualizationFrame, bReplaySkip), it is only
//           there to have something shown: the three actions the game puts last in the
//           mission's first frame. XComCoop_WatchReplayMgr (state DropIn) borrows the frame on
//           screen for it, has it build its actions and puts them in for showing.
//
//           The film plays with stand-ins for the soldiers (X2Action_PlayMatinee makes its own
//           pawns and hides the real ones meanwhile), so the squad stands where the host's game
//           has it when the film is over.
//
//           Read from the game's code; not yet seen running (built 06.12.2026).
//---------------------------------------------------------------------------------------
class XComCoop_DropInContext extends XComGameStateContext_TacticalGameRule;

protected function ContextBuildVisualization()
{
	local XComGameState_BattleData BattleState;
	local VisualizationActionMetadata ActionMetadata;

	BattleState = XComGameState_BattleData(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_BattleData'));

	// As the game does for these three.
	ActionMetadata.StateObject_OldState = BattleState;
	ActionMetadata.StateObject_NewState = BattleState;
	ActionMetadata.VisualizeActor = none;

	// To black and the HUD away, the film, and its map out again.
	class'X2Action_HideLoadingScreen'.static.AddToVisualizationTree(ActionMetadata, self);
	class'X2Action_DropshipIntro'.static.AddToVisualizationTree(ActionMetadata, self);
	class'X2Action_UnstreamDropshipIntro'.static.AddToVisualizationTree(ActionMetadata, self);
}
