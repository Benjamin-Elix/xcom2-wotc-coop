//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_Templates.uc
//  PURPOSE: Phase 5: what this mod changes in the game's ability templates, once, when the game
//           starts (X2DownloadableContentInfo_XComCoop.OnPostTemplatesCreated).
//
//           Shots: every ability that is shown with the game's own shot action gets this mod's
//           (XComCoop_Action_Fire), which is the same action until the session marks a shot as
//           the other player's. Not melee: when a melee attack is countered, the game looks for
//           the attacker's action by its exact class (X2Action_ApplyWeaponDamageToUnit,
//           FindParentOfType).
//
//           Hacks: a hack is two abilities, the one that opens the hacking screen and the one
//           that finalizes it. The game puts what the second shows right after the first, and
//           takes for granted that the first is still being shown (the player has the screen
//           open). In co-op the other player's game showed the first long ago (the hacking screen
//           is only on the hacker's own game: XComCoop_Session.QuietOtherPlayersActions), and
//           the game's merge would be handed nothing to put it after. This mod's merge does what
//           the game's does, and falls back to the usual place.
//---------------------------------------------------------------------------------------
class XComCoop_Templates extends Object;

static function Patch()
{
	local X2AbilityTemplateManager Manager;
	local X2AbilityTemplate Template;
	local array<X2AbilityTemplate> Templates;
	local array<name> Names, FinalizeNames;
	local name TemplateName;
	local int Shots, Merges;

	Manager = class'X2AbilityTemplateManager'.static.GetAbilityTemplateManager();
	if (Manager == none)
	{
		return;
	}
	Manager.GetTemplateNames(Names);
	// The abilities that finalize a hack: the ones a hack ability names for it (the hack on a door or a
	// workstation, with a GREMLIN, Haywire, the SKULLJACK). Found by that name: on 04.12.2026 only one of
	// them had the very same merge function as 'FinalizeHack' when the two were compared, because the
	// others name it through its class.
	if (class'XComCoop_Config'.default.bOwnerDecidesHacks)
	{
		foreach Names(TemplateName)
		{
			Template = Manager.FindAbilityTemplate(TemplateName);
			if (Template != none && Template.FinalizeAbilityName != '' && FinalizeNames.Find(Template.FinalizeAbilityName) == INDEX_NONE)
			{
				FinalizeNames.AddItem(Template.FinalizeAbilityName);
			}
		}
	}
	foreach Names(TemplateName)
	{
		Templates.Length = 0;
		Manager.FindAbilityTemplateAllDifficulties(TemplateName, Templates);
		foreach Templates(Template)
		{
			if (Template == none)
			{
				continue;
			}
			if (class'XComCoop_Config'.default.bOtherPlayersShotsDontBlock && Template.ActionFireClass == class'X2Action_Fire' && !Template.IsMelee())
			{
				Template.ActionFireClass = class'XComCoop_Action_Fire';
				Shots++;
			}
			// Only where the game has a merge of its own for it; that one puts it after the hack, as this one does.
			if (FinalizeNames.Find(Template.DataName) != INDEX_NONE && Template.MergeVisualizationFn != none)
			{
				Template.MergeVisualizationFn = FinalizeHack_MergeVisualization;
				Merges++;
			}
		}
	}
	`log("XComCoop: " $ Shots $ " abilities show their shot with the co-op shot action, " $ Merges $ " hack abilities merge what they show the co-op way",, 'XComCoop');
}

/// As X2Ability_DefaultAbilitySet.FinalizeHackAbility_MergeVisualization: what a finalized hack shows
/// goes right after the hack ability it finalizes. When that one is not being shown here (any more),
/// it goes where any ability's would.
static function FinalizeHack_MergeVisualization(X2Action BuildTree, out X2Action VisualizationTree)
{
	local XComGameStateVisualizationMgr VisMgr;
	local X2AbilityTemplateManager Manager;
	local X2AbilityTemplate Template;
	local array<X2Action> Markers;
	local X2Action Marker, EndOfBuildTree, EndOfHack;
	local XComGameStateContext_Ability Ability, HackAbility;

	VisMgr = `XCOMVISUALIZATIONMGR;
	Manager = class'X2AbilityTemplateManager'.static.GetAbilityTemplateManager();

	VisMgr.GetNodesOfType(BuildTree, class'X2Action_MarkerTreeInsertEnd', Markers);
	if (Markers.Length > 0)
	{
		EndOfBuildTree = Markers[0];
		Ability = XComGameStateContext_Ability(EndOfBuildTree.StateChangeContext);
	}
	if (Ability != none && VisualizationTree != none)
	{
		Markers.Length = 0;
		VisMgr.GetNodesOfType(VisualizationTree, class'X2Action_MarkerTreeInsertEnd', Markers);
		foreach Markers(Marker)
		{
			HackAbility = XComGameStateContext_Ability(Marker.StateChangeContext);
			if (HackAbility == none)
			{
				continue;
			}
			Template = Manager.FindAbilityTemplate(HackAbility.InputContext.AbilityTemplateName);
			if (Template != none && Template.FinalizeAbilityName == Ability.InputContext.AbilityTemplateName)
			{
				EndOfHack = Marker;
			}
		}
	}
	if (EndOfBuildTree != none && EndOfHack != none)
	{
		VisMgr.InsertSubtree(BuildTree, EndOfBuildTree, EndOfHack);
		return;
	}
	Ability = XComGameStateContext_Ability(BuildTree.StateChangeContext);
	if (Ability != none)
	{
		Ability.SuperMergeIntoVisualizationTree(BuildTree, VisualizationTree);
	}
}
