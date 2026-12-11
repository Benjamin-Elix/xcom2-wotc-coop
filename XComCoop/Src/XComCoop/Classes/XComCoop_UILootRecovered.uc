//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UILootRecovered.uc
//  PURPOSE: Phase 5, client: the game's loot screen after a mission played in the host's game. It
//           follows the after action report (XComCoop_UIAfterAction), as on the host. On
//           06.12.2026 the players asked for it: the client's player never saw what the mission
//           brought home.
//
//           The game's screen opens the caches, plays the loot's story lines and adds the loot to
//           the storage while it fills its list (UIInventory_LootRecovered.PopulateData), and tells
//           the game that the post mission sequence goes on when it closes (CloseScreen). The host's
//           game has done all of that. This copy only lists what came home, read from the
//           headquarters and the items as they were before the host's report (PastFrame, as in
//           XComCoop_UIAfterAction): older versions of the same state objects, read only. No game
//           state is made. Continue puts the Avenger back (XComCoop_UIAfterAction.EndPostMission).
//
//           The rescued VIP's panel is left out. Caches are listed as they came home; the host's
//           game opens them.
//
//           Read from the game's code (UIInventory_LootRecovered, Highlander's copy); not yet seen
//           running (built 06.12.2026).
//---------------------------------------------------------------------------------------
class XComCoop_UILootRecovered extends UIInventory_LootRecovered;

// The history index of the headquarters to show: set by the session before the screen is pushed.
var int PastFrame;

/// The game's own, without its VIP panel; the list is the copy's (PopulateData).
simulated function InitScreen(XComPlayerController InitController, UIMovie InitMovie, optional name InitName)
{
	super(UIInventory).InitScreen(InitController, InitMovie, InitName);

	SetInventoryLayout();
	PopulateData();

	//Hide the staff in the armory so that they don't overlap with the soldiers (the game's own)
	`XCOMGRI.DoRemoteEvent('CIN_HideArmoryStaff');
	ContinueAfterActionMatinee();
	`XCOMGRI.DoRemoteEvent('LootRecovered');
}

/// The game's list, sorted the game's way (objectives, loot carried out, artifacts), from the past
/// headquarters. Nothing is opened, played or added here.
simulated function PopulateData()
{
	local XComGameState_HeadquartersXCom Past;
	local XComGameState_BattleData BattleData;
	local XComGameState_Item ItemState;
	local X2ItemTemplate ItemTemplate;
	local X2EquipmentTemplate EquipmentTemplate;
	local array<XComGameState_Item> ObjectiveItems, Loot, Artifacts;
	local UIInventory_HeaderListItem HeaderListItem;
	local UIInventory_ListItem ListItem;
	local name TemplateName;
	local int i;

	super(UIInventory).PopulateData();

	Past = XComGameState_HeadquartersXCom(History.GetGameStateForObjectID(XComHQ.ObjectID, , PastFrame));
	if (Past != none)
	{
		XComHQ = Past;
	}
	BattleData = XComGameState_BattleData(History.GetSingleGameStateObjectForClass(class'XComGameState_BattleData', true));

	for (i = 0; i < XComHQ.LootRecovered.Length; i++)
	{
		ItemState = XComGameState_Item(History.GetGameStateForObjectID(XComHQ.LootRecovered[i].ObjectID, , PastFrame));
		if (ItemState == none)
		{
			continue;
		}
		ItemTemplate = ItemState.GetMyTemplate();
		if (ItemTemplate == none || ItemTemplate.HideInLootRecovered)
		{
			continue;
		}
		TemplateName = ItemState.GetMyTemplateName();
		EquipmentTemplate = X2EquipmentTemplate(ItemTemplate);
		if ((ItemTemplate.ItemCat == 'goldenpath' || ItemTemplate.ItemCat == 'quest') && EquipmentTemplate == none)
		{
			ObjectiveItems.AddItem(ItemState);
		}
		else if (ItemTemplate.IsObjectiveItemFn != none && ItemTemplate.IsObjectiveItemFn())
		{
			ObjectiveItems.AddItem(ItemState);
		}
		else if (BattleData != none && BattleData.CarriedOutLootBucket.Find(TemplateName) != INDEX_NONE)
		{
			Loot.AddItem(ItemState);
		}
		else
		{
			// The game lists what was picked up automatically with the artifacts.
			Artifacts.AddItem(ItemState);
		}
	}

	if (ObjectiveItems.Length > 0)
	{
		HeaderListItem = Spawn(class'UIInventory_HeaderListItem', List.ItemContainer);
		HeaderListItem.InitHeaderItem(class'UIUtilities_Image'.const.LootIcon_Objectives, m_strObjectiveItemsRecovered);
		HeaderListItem.DisableNavigation();
		for (i = 0; i < ObjectiveItems.Length; ++i)
		{
			AddLootItem(ObjectiveItems[i]);
		}
	}
	if (Loot.Length > 0)
	{
		HeaderListItem = Spawn(class'UIInventory_HeaderListItem', List.ItemContainer);
		HeaderListItem.InitHeaderItem(class'UIUtilities_Image'.const.LootIcon_Loot, m_strLootRecovered);
		HeaderListItem.DisableNavigation();
		for (i = 0; i < Loot.Length; ++i)
		{
			AddLootItem(Loot[i]);
		}
	}
	if (Artifacts.Length > 0)
	{
		HeaderListItem = Spawn(class'UIInventory_HeaderListItem', List.ItemContainer);
		HeaderListItem.InitHeaderItem(class'UIUtilities_Image'.const.LootIcon_Artifacts, m_strArtifactRecovered,
			(BattleData != none && BattleData.AllTacticalObjectivesCompleted()) ? m_strArtifactRecoveredSweep : m_strArtifactRecoveredEvac);
		HeaderListItem.DisableNavigation();
		for (i = 0; i < Artifacts.Length; ++i)
		{
			AddLootItem(Artifacts[i]);
		}
	}

	SetCategory(List.ItemCount == 0 ? m_strNoLoot : "");

	for (i = 0; i < List.ItemCount; i++)
	{
		ListItem = UIInventory_ListItem(List.GetItem(i));
		if (ListItem != none && ListItem.bIsNavigable)
		{
			List.SetSelectedItem(ListItem);
			PopulateItemCard(ListItem.ItemTemplate, ListItem.ItemRef);
			break;
		}
	}
}

/// The game's close, without its game state and without what comes after it on the host (the research
/// it unlocked, the rewards recap): the Avenger comes back.
simulated function CloseScreen()
{
	local SkeletalMeshActor IterateActor;

	super(UIInventory).CloseScreen();

	//Show the armory staff now that we are done (the game's own)
	`XCOMGRI.DoRemoteEvent('CIN_UnhideArmoryStaff');
	foreach AllActors(class'SkeletalMeshActor', IterateActor)
	{
		if (IterateActor.Tag == 'AvengerSideView_Dropship')
		{
			IterateActor.SetHidden(false);
		}
	}
	class'XComCoop_UIAfterAction'.static.EndPostMission();
}
