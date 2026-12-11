//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_DropHold.uc
//  PURPOSE: Phase 5, host: the two frames of the drop from the Skyranger for both players
//           (XComCoop_Session, "the drop from the Skyranger for both").
//
//           The hold: a frame whose only action waits until the session lets go
//           (XComCoop_Action_HoldForPlayer). The rules wait for what is shown before the
//           mission's first turn (X2TacticalGameRuleset, PostCreateTacticalGame), so the mission
//           waits with it.
//
//           The drop: a frame that shows the drop the way the game puts it last in a new
//           mission's first frame (XComGameStateContext_TacticalGameRule.ContextBuildVisualization):
//           to black, the film, its maps out again. The host's game left its own out of that
//           frame. The frame reaches the client with the rest of the mission and shows nothing
//           there: the client plays its own drop at the host's word (XComCoop_WatchReplayMgr,
//           TickDropIn), which is the same film.
//
//           Both are plain change containers with a visualization function of this class, as the
//           game's own code makes them: the game's own class holds them in a save, and a loaded
//           save does not show its frames again.
//
//           Read from the game's code; not yet seen running (built 10.12.2026).
//---------------------------------------------------------------------------------------
class XComCoop_DropHold extends Object;

static function bool SubmitHold()
{
	return SubmitFrame("XComCoop: the mission waits for the other player", true);
}

static function bool SubmitDrop()
{
	return SubmitFrame("XComCoop: the drop from the Skyranger", false);
}

static function bool SubmitFrame(string ChangeName, bool bHold)
{
	local X2TacticalGameRuleset Rules;
	local XComGameState NewGameState;
	local XComGameStateContext_ChangeContainer Change;
	local XComGameState_BattleData BattleData;

	Rules = `TACTICALRULES;
	BattleData = XComGameState_BattleData(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_BattleData', true));
	if (Rules == none || BattleData == none || !Rules.AddNewStatesAllowed())
	{
		return false;
	}
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState(ChangeName);
	Change = XComGameStateContext_ChangeContainer(NewGameState.GetContext());
	if (bHold)
	{
		Change.BuildVisualizationFn = BuildHoldVisualization;
	}
	else
	{
		Change.BuildVisualizationFn = BuildDropVisualization;
	}
	// A frame needs something in it; the battle's own data, unchanged.
	NewGameState.ModifyStateObject(class'XComGameState_BattleData', BattleData.ObjectID);
	return Rules.SubmitGameState(NewGameState);
}

/// The hold shows nothing but the wait itself.
static function BuildHoldVisualization(XComGameState VisualizeGameState)
{
	local VisualizationActionMetadata ActionMetadata;
	local XComGameState_BattleData BattleData;

	BattleData = XComGameState_BattleData(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_BattleData'));
	ActionMetadata.StateObject_OldState = BattleData;
	ActionMetadata.StateObject_NewState = BattleData;
	ActionMetadata.VisualizeActor = none;
	class'XComCoop_Action_HoldForPlayer'.static.AddToVisualizationTree(ActionMetadata, VisualizeGameState.GetContext());
}

/// The drop, in the host's game only.
static function BuildDropVisualization(XComGameState VisualizeGameState)
{
	local VisualizationActionMetadata ActionMetadata;
	local XComGameState_BattleData BattleData;
	local XComGameStateContext Context;

	if (!class'XComCoop_Session'.static.Get().bIsHost)
	{
		return;
	}
	BattleData = XComGameState_BattleData(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_BattleData'));
	Context = VisualizeGameState.GetContext();
	ActionMetadata.StateObject_OldState = BattleData;
	ActionMetadata.StateObject_NewState = BattleData;
	ActionMetadata.VisualizeActor = none;
	class'X2Action_HideLoadingScreen'.static.AddToVisualizationTree(ActionMetadata, Context);
	if (`TACTICALMISSIONMGR.GetActiveMissionIntroDefinition().MatineePackage != "")
	{
		class'X2Action_DropshipIntro'.static.AddToVisualizationTree(ActionMetadata, Context);
		class'X2Action_UnstreamDropshipIntro'.static.AddToVisualizationTree(ActionMetadata, Context);
	}
	else
	{
		class'X2Action_ClearCameraFade'.static.AddToVisualizationTree(ActionMetadata, Context);
	}
}
