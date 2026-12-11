//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_Requests.uc
//  PURPOSE: Phase 3: what the client's player does goes to the host as a request, and the
//           host does it in its own campaign. The result comes back with the mirroring of
//           phase 2. Only the host creates objects, so object IDs cannot clash: the game's own
//           merge of finished game states from the client crashed the host (28.11.2026).
//
//  Client: its game does the action as usual. Among its own game states (Session.
//          RollbackLocalChanges), Recognize finds the ones the host can do, by the name of the
//          change and what it holds:
//            "Adding Research Project"        StartResearch  (tech)
//            "Adding Facility Project"        BuildFacility  (room, facility template)
//            "Adding Item Project"            BuildItem      (item template)
//            "Adding Proving Ground Project"  ProvingGround  (tech)
//            "Buy Black Market Item"          BlackMarketBuy (reward)
//            "Fill Staff Slot"                FillStaffSlot  (slot, unit, ghost or not)
//            "Empty Staff Slot"               EmptyStaffSlot (slot, the unit that was there)
//            "Start Clearing Room",
//            "Instant Room Clear"             ClearRoom      (room)
//            "Start Facility Upgrade"         UpgradeFacility (facility, upgrade)
//            "OTS Ability Unlock - ..."       SoldierUnlock  (GTS purchase)
//            "Staffing Train Rookie Slot"     TrainRookie    (GTS slot, rookie, class)
//            "Staffing Train Psi Operative Slot"  TrainPsiAbility (unit, rank, branch)
//            "Clear Cost in Covert Action"    CovertActionCost (action, cost slot, bought or not)
//            "Clear Covert Action Staff Slots"    ClearCovertAction (action)
//            "Launch Covert Action"           LaunchCovertAction (action)
//            "Confirm Soldier Bond Project"   BondSoldiers   (Training Center slot or none, both soldiers)
//            a cancel order for training, "Pause Psi Ability Training",
//            "Stop Soldier Bond Project"      StopTraining   (slot, soldier)
//            a cancel order for a room, clearing or upgrade   CancelProject (project, order)
//            "Place Card in Slot"             PlaceCard      (faction or Resistance HQ, slot, order card)
//            "Remove Card from Slot"          RemoveCard     (faction or Resistance HQ, slot, order card)
//            "Reveal Dark Event"              RevealDarkEvent (Dark Event)
//            "Trading Post Exchange"          BlackMarketSell (items and how many)
//            "Buy Resistance Good"            ResistanceGood (reward)
//            "Edit Build Queue: Remove Proving Ground Project"  CancelProvingGround (project)
//            "Edit Build Queue: Move Item ..."  MoveBuildQueue (Proving Ground, the projects in order)
//          Soldiers (phase 3, step 4):
//            "Equip Item"                     EquipItem      (soldier, slot, item put on, item taken off)
//            "Drop Item From Unit Loadout"    UnequipItem    (soldier, item)
//            "Strip Gear"                     StripGear      (the soldiers, which slots)
//            "Reset Available Equipment"      ResetEquipment (the soldiers)
//            "Install Personal Combat Sim"    InstallPCS     (soldier, PCS)
//            "Remove Personal Combat Sim"     RemovePCS      (soldier, PCS)
//            "Weapon Upgrade"                 WeaponUpgrade  (weapon, slot, upgrade)
//            "Weapon Customize"               WeaponCustomize (weapon, name and colours)
//            "Unit Customize"                 UnitCustomize  (soldier, look, names, country, biography)
//            "Soldier Promotion", a new rank  RankUp         (soldier, the new rank, the class: a rookie's is picked then)
//            "Soldier Promotion",
//            "Resistance Hero Promotion"      PromoteSoldier (soldier, rank, branch, paid with AP or not)
//            "Trigger Opened Hero Promotion Screen"  SeenHeroPromotion (nothing: the campaign's mark that the
//                                             hero promotion screen has been seen, and Central's line for it)
//            "Order Recruit"                  RecruitSoldier (recruit)
//            the order FireStaff              DismissSoldier (soldier)
//          The Geoscape (phase 3, step 5):
//            "Update Scanning Site"           Scan           (the site the Avenger is at; only starting)
//            "Set Pending Point Of Travel"    FlyTo          (destination)
//            "Initiate Making Contact"        MakeContact    (region)
//            "Initiate Building Outpost"      BuildOutpost   (region)
//          Squad select chosen together (phase 5, step 6):
//            "XComCoop: squad slot"           SquadSlot      (the place, the soldier put there or none, who stood there)
//          The client keeps its own version until the host's arrives, so nothing blinks.
//  Host:   Execute checks the request against its campaign as it is now (first come, first
//          served) and calls the game functions the screens call. What it cannot do, it
//          refuses with a reason, and the client undoes its own version.
//
//  Anything else the client does is undone, with the notice that only the host can change it.
//---------------------------------------------------------------------------------------
class XComCoop_Requests extends Object;

// The start of the change's name when the GTS sells an unlock (UIOfficerTrainingSchool.OnUnlockOption).
const GTS_UNLOCK_CHANGE = "OTS Ability Unlock -";
// The change the client's copy of squad select makes when its player fills or empties a place in
// the squad (XComCoop_UISquadSelect.ChangeSlot). Not the game's own "Squad Selection": that one
// belongs to a squad select the client leads itself (phase 4), which sends nothing.
const SQUAD_SLOT_CHANGE = "XComCoop: squad slot";

struct CoopRequest
{
	var int Id;                 // counts up per session on the client
	var name Kind;              // see the list above
	var int BaseIndex;          // client: the last history index from the host when the player acted
	var int ObjectID;           // the tech, room, reward, staff slot or facility
	var name TemplateName;      // the facility, item or upgrade
	var int UnitID;             // staff slots: the unit put in, or the one taken out; Armory: the soldier
	var int PairUnitID;         // staff slots that take two units: the second
	var int OldID;              // FillStaffSlot: the unit the client saw in the slot before (0 = empty); EquipItem: the item taken off
	var bool bGhost;            // FillStaffSlot: one of the copies a Workshop engineer makes (GREMLIN)
	var int Index;              // TrainPsiAbility, PromoteSoldier: the ability's rank; CovertActionCost, PlaceCard, RemoveCard,
	                            // WeaponUpgrade: the slot; EquipItem: the inventory slot; StripGear: which slots; CancelProject: the order
	var int Index2;             // TrainPsiAbility, PromoteSoldier: the ability's branch
	var bool bFlag;             // CovertActionCost: bought (true) or given back; EquipItem: put first among several;
	                            // PromoteSoldier: bought with ability points (the hero screen)
	var int CardID;             // PlaceCard: the order put in; RemoveCard: the order taken out
	var array<string> Values;   // StripGear, ResetEquipment: the soldiers; UnitCustomize, WeaponCustomize: the look and names
};

// Where UnitCustomize keeps the names after the look (AppearanceToValues).
const APPEARANCE_FIELDS = 47;

var localized string strDoneStartResearch;
var localized string strDoneBuildFacility;
var localized string strDoneBuildItem;
var localized string strDoneProvingGround;
var localized string strDoneBlackMarketBuy;
var localized string strDoneFillStaffSlot;
var localized string strDoneEmptyStaffSlot;
var localized string strDoneClearRoom;
var localized string strDoneUpgradeFacility;
var localized string strDoneSoldierUnlock;
var localized string strDoneTrainRookie;
var localized string strDoneTrainPsiAbility;
var localized string strDoneCovertActionCost;
var localized string strDoneClearCovertAction;
var localized string strDoneLaunchCovertAction;
var localized string strDoneBondSoldiers;
var localized string strDoneStopTraining;
var localized string strDoneCancelProject;
var localized string strDonePlaceCard;
var localized string strDoneRemoveCard;
var localized string strDoneRevealDarkEvent;
var localized string strDoneEquipItem;
var localized string strDoneUnequipItem;
var localized string strDoneStripGear;
var localized string strDoneResetEquipment;
var localized string strDoneInstallPCS;
var localized string strDoneRemovePCS;
var localized string strDoneWeaponUpgrade;
var localized string strDoneWeaponCustomize;
var localized string strDoneUnitCustomize;
var localized string strDonePromoteSoldier;
var localized string strDoneRankUp;
var localized string strDoneRecruitSoldier;
var localized string strDoneDismissSoldier;
var localized string strDoneScan;
var localized string strDoneFlyTo;
var localized string strDoneMakeContact;
var localized string strDoneBuildOutpost;
var localized string strDoneBlackMarketSell;
var localized string strDoneResistanceGood;
var localized string strDoneCancelProvingGround;
var localized string strDoneMoveBuildQueue;
var localized string strDoneSquadSlot;
var localized string strSoldiers;
var localized string strReasonCannotEquip;
var localized string strReasonSoldierInUse;
var localized string strReasonNotOnGeoscape;
var localized string strReasonHostBusy;
var localized string strReasonInFlight;
var localized string strReasonWaitsForGeoscape;
var localized string strReasonHostFlewFirst;
var localized string strReasonMissionHostOnly;
var localized string strReasonNotInRegion;
var localized string strReasonMissionInProgress;
var localized string strReasonBothPlayersMission;
var localized string strReasonSquadChanged;
var localized string strReasonTryAgain;
var localized string strReasonNotDuringMission;
var localized string strReasonSoldierOnMission;
var localized string strReasonMadeMeanwhile;
var localized string strReasonNotConnected;
var localized string strReasonOrdersClosed;
var localized string strReasonNotAvailable;
var localized string strReasonCannotAfford;
var localized string strReasonBusy;
var localized string strReasonNoPower;
var localized string strReasonNoStaff;
var localized string strReasonSlotTaken;
var localized string strReasonCannotMove;
var localized string strReasonHostNotReady;
var localized string strReasonSquadSelectClosed;
var localized string strReasonNotYourPlace;
var localized string strReasonAlreadyInSquad;
var localized string strReasonPlaceChanged;
var localized string strReasonUnknown;

// --- Client: recognizing actions ---------------------------------------------------------------

/// Client: the request for one of its own game states, if it is an action the host can do.
/// BaseIndex: the last history index that came from the host.
static function bool Recognize(XComGameState GameState, int BaseIndex, out CoopRequest Request)
{
	local XComGameStateContext_ChangeContainer Context;
	local XComGameStateContext_HeadquartersOrder OrderContext;

	Request.Kind = '';
	Request.ObjectID = 0;
	Request.TemplateName = '';
	Request.UnitID = 0;
	Request.PairUnitID = 0;
	Request.OldID = 0;
	Request.bGhost = false;
	Request.Index = 0;
	Request.Index2 = 0;
	Request.bFlag = false;
	Request.CardID = 0;
	Request.Values.Length = 0;
	Request.BaseIndex = BaseIndex;
	// Stopping a training or cancelling a room, clearing or upgrade is an order, not a change.
	OrderContext = XComGameStateContext_HeadquartersOrder(GameState.GetContext());
	if (OrderContext != none)
	{
		RecognizeOrder(GameState, OrderContext, Request);
		return Request.Kind != '';
	}
	Context = XComGameStateContext_ChangeContainer(GameState.GetContext());
	if (Context == none)
	{
		return false;
	}
	// UIOfficerTrainingSchool adds the unlock's name to the change's name.
	if (Left(Context.ChangeInfo, Len(GTS_UNLOCK_CHANGE)) == GTS_UNLOCK_CHANGE)
	{
		RecognizeSoldierUnlock(GameState, Request);
		return Request.Kind != '';
	}
	if (Context.ChangeInfo == SQUAD_SLOT_CHANGE)
	{
		RecognizeSquadSlot(GameState, Request);
		return Request.Kind != '';
	}
	switch (Context.ChangeInfo)
	{
	case "Staffing Train Rookie Slot":
		RecognizeTrainRookie(GameState, Request);
		break;
	case "Staffing Train Psi Operative Slot":
		RecognizeTrainPsiAbility(GameState, Request);
		break;
	case "Clear Cost in Covert Action":
		RecognizeCovertActionCost(GameState, Request);
		break;
	case "Clear Covert Action Staff Slots":
		RecognizeCovertAction(GameState, 'ClearCovertAction', Request);
		break;
	case "Launch Covert Action":
		RecognizeCovertAction(GameState, 'LaunchCovertAction', Request);
		break;
	case "Confirm Soldier Bond Project":
		RecognizeBond(GameState, Request);
		break;
	case "Pause Psi Ability Training":
	case "Stop Soldier Bond Project":
		RecognizeStopTraining(GameState, Request);
		break;
	case "Place Card in Slot":
		RecognizeCard(GameState, 'PlaceCard', Request);
		break;
	case "Remove Card from Slot":
		RecognizeCard(GameState, 'RemoveCard', Request);
		break;
	case "Reveal Dark Event":
		RecognizeRevealDarkEvent(GameState, Request);
		break;
	case "Equip Item":
		RecognizeEquip(GameState, Request);
		break;
	case "Drop Item From Unit Loadout":
		RecognizeUnequip(GameState, 'UnequipItem', Request);
		break;
	case "Strip Gear":
		RecognizeStripGear(GameState, Request);
		break;
	case "Reset Available Equipment":
		RecognizeResetEquipment(GameState, Request);
		break;
	case "Install Personal Combat Sim":
		RecognizeInstallPCS(GameState, Request);
		break;
	case "Remove Personal Combat Sim":
		RecognizeUnequip(GameState, 'RemovePCS', Request);
		break;
	case "Weapon Upgrade":
		RecognizeWeaponUpgrade(GameState, Request);
		break;
	case "Weapon Customize":
		RecognizeWeaponCustomize(GameState, Request);
		break;
	case "Unit Customize":
		RecognizeUnitCustomize(GameState, Request);
		break;
	case "Soldier Promotion":
	case "Resistance Hero Promotion":
		RecognizePromotion(GameState, Context.ChangeInfo == "Resistance Hero Promotion", Request);
		break;
	case "Trigger Opened Hero Promotion Screen":
		Request.Kind = 'SeenHeroPromotion';
		break;
	case "Order Recruit":
		RecognizeRecruit(GameState, Request);
		break;
	case "Set Pending Point Of Travel":
		RecognizeFlyTo(GameState, Request);
		break;
	case "Trading Post Exchange":
		RecognizeBlackMarketSell(GameState, Request);
		break;
	case "Buy Resistance Good":
		RecognizeResistanceGood(GameState, Request);
		break;
	case "Edit Build Queue: Remove Proving Ground Project":
		RecognizeBuildQueue(GameState, 'CancelProvingGround', Request);
		break;
	case "Edit Build Queue: Move Item Up":
	case "Edit Build Queue: Move Item Top":
		RecognizeBuildQueue(GameState, 'MoveBuildQueue', Request);
		break;
	case "Initiate Making Contact":
		RecognizeRegion(GameState, 'MakeContact', Request);
		break;
	case "Initiate Building Outpost":
		RecognizeRegion(GameState, 'BuildOutpost', Request);
		break;
	case "Fill Staff Slot":
		RecognizeFillStaffSlot(GameState, Request);
		break;
	case "Empty Staff Slot":
		RecognizeEmptyStaffSlot(GameState, Request);
		break;
	case "Start Clearing Room":
	case "Instant Room Clear":
		RecognizeClearRoom(GameState, Request);
		break;
	case "Start Facility Upgrade":
		RecognizeUpgrade(GameState, Request);
		break;
	case "Adding Research Project":
		RecognizeResearch(GameState, Request);
		break;
	case "Adding Facility Project":
		RecognizeFacility(GameState, BaseIndex, Request);
		break;
	case "Adding Item Project":
		RecognizeItem(GameState, BaseIndex, Request);
		break;
	case "Adding Proving Ground Project":
		RecognizeProvingGround(GameState, Request);
		break;
	case "Buy Black Market Item":
		RecognizeBlackMarketBuy(GameState, BaseIndex, Request);
		break;
	default:
		break;
	}
	return Request.Kind != '';
}

/// XComCoop_UISquadSelect.ChangeSlot: the place in the squad that holds another soldier than before,
/// or none. One place per change.
static function RecognizeSquadSlot(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_HeadquartersXCom XComHQ, OldHQ;
	local int i, NewID, OldID;

	foreach GameState.IterateByClassType(class'XComGameState_HeadquartersXCom', XComHQ)
	{
		OldHQ = XComGameState_HeadquartersXCom(Before(GameState, XComHQ.ObjectID));
		if (OldHQ == none)
		{
			return;
		}
		for (i = 0; i < XComHQ.Squad.Length || i < OldHQ.Squad.Length; i++)
		{
			NewID = i < XComHQ.Squad.Length ? XComHQ.Squad[i].ObjectID : 0;
			OldID = i < OldHQ.Squad.Length ? OldHQ.Squad[i].ObjectID : 0;
			if (NewID != OldID)
			{
				Request.Kind = 'SquadSlot';
				Request.Index = i;
				Request.UnitID = NewID;
				Request.OldID = OldID;
				return;
			}
		}
		return;
	}
}

/// XComHQ.SetNewResearchProject: the project started or resumed (one paused or removed on the
/// way is not it). Proving Ground projects are research projects too, with their own change.
static function RecognizeResearch(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_HeadquartersProjectResearch Project;

	foreach GameState.IterateByClassType(class'XComGameState_HeadquartersProjectResearch', Project)
	{
		if (!Project.bRemoved && !Project.bForcePaused && XComGameState_HeadquartersProjectProvingGround(Project) == none)
		{
			Request.Kind = 'StartResearch';
			Request.ObjectID = Project.ProjectFocus.ObjectID;
		}
	}
}

/// XComHQ.AddFacilityProject: a new facility object and the project that builds it in a room.
static function RecognizeFacility(XComGameState GameState, int BaseIndex, out CoopRequest Request)
{
	local XComGameState_HeadquartersProjectBuildFacility Project;
	local XComGameState_FacilityXCom Facility;

	foreach GameState.IterateByClassType(class'XComGameState_HeadquartersProjectBuildFacility', Project)
	{
		Facility = XComGameState_FacilityXCom(GameState.GetGameStateForObjectID(Project.ProjectFocus.ObjectID));
		if (Facility != none)
		{
			Request.Kind = 'BuildFacility';
			Request.ObjectID = Project.AuxilaryReference.ObjectID;
			Request.TemplateName = Facility.GetMyTemplateName();
		}
	}
}

/// UIInventory_BuildItems.ManufactureItem: a new item, with a build project or straight into
/// storage. The resources it cost are items too, but not new ones.
static function RecognizeItem(XComGameState GameState, int BaseIndex, out CoopRequest Request)
{
	local XComGameState_Item Item;

	foreach GameState.IterateByClassType(class'XComGameState_Item', Item)
	{
		if (`XCOMHISTORY.GetGameStateForObjectID(Item.ObjectID, eReturnType_Reference, BaseIndex) == none)
		{
			Request.Kind = 'BuildItem';
			Request.TemplateName = Item.GetMyTemplateName();
			return;
		}
	}
}

/// UIChooseProject.StartNewProvingGroundProject.
static function RecognizeProvingGround(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_HeadquartersProjectProvingGround Project;

	foreach GameState.IterateByClassType(class'XComGameState_HeadquartersProjectProvingGround', Project)
	{
		if (!Project.bRemoved)
		{
			Request.Kind = 'ProvingGround';
			Request.ObjectID = Project.ProjectFocus.ObjectID;
		}
	}
}

/// XComGameState_BlackMarket.BuyBlackMarketItem: the reward that is no longer for sale.
static function RecognizeBlackMarketBuy(XComGameState GameState, int BaseIndex, out CoopRequest Request)
{
	local XComGameState_BlackMarket Market, OldMarket;
	local int i;

	foreach GameState.IterateByClassType(class'XComGameState_BlackMarket', Market)
	{
		OldMarket = XComGameState_BlackMarket(`XCOMHISTORY.GetGameStateForObjectID(Market.ObjectID, eReturnType_Reference, BaseIndex));
		if (OldMarket == none)
		{
			continue;
		}
		for (i = 0; i < OldMarket.ForSaleItems.Length; i++)
		{
			if (Market.ForSaleItems.Find('RewardRef', OldMarket.ForSaleItems[i].RewardRef) == INDEX_NONE)
			{
				Request.Kind = 'BlackMarketBuy';
				Request.ObjectID = OldMarket.ForSaleItems[i].RewardRef.ObjectID;
				return;
			}
		}
	}
}

/// The object as it was just before this game state. The client's own earlier states count:
/// the player may do several things before the host's version of the first one arrives.
static function XComGameState_BaseObject Before(XComGameState GameState, int ObjectID)
{
	return `XCOMHISTORY.GetGameStateForObjectID(ObjectID, eReturnType_Reference, GameState.HistoryIndex - 1);
}

/// XComGameState_StaffSlot.FillSlot (from AssignStaffToSlot): the slot that now holds another
/// unit. Moving a unit empties its old slot first, in a game state of its own ("Empty Staff
/// Slot", its own request). A GREMLIN is the Workshop engineer staffed a second time: the slot
/// names the engineer, whose own slot is the Workshop's. The Workshop slot is in the game state
/// too (one GREMLIN fewer there), with the same engineer as before.
static function RecognizeFillStaffSlot(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_StaffSlot Slot, OldSlot;
	local XComGameState_Unit Unit;

	foreach GameState.IterateByClassType(class'XComGameState_StaffSlot', Slot)
	{
		if (!Slot.IsSlotFilled())
		{
			continue;
		}
		OldSlot = XComGameState_StaffSlot(Before(GameState, Slot.ObjectID));
		if (OldSlot != none && OldSlot.AssignedStaff.UnitRef.ObjectID == Slot.AssignedStaff.UnitRef.ObjectID
			&& OldSlot.AssignedStaff.PairUnitRef.ObjectID == Slot.AssignedStaff.PairUnitRef.ObjectID)
		{
			continue;
		}
		Unit = XComGameState_Unit(GameState.GetGameStateForObjectID(Slot.AssignedStaff.UnitRef.ObjectID));
		if (Unit == none)
		{
			Unit = XComGameState_Unit(Before(GameState, Slot.AssignedStaff.UnitRef.ObjectID));
		}
		Request.Kind = 'FillStaffSlot';
		Request.ObjectID = Slot.ObjectID;
		Request.UnitID = Slot.AssignedStaff.UnitRef.ObjectID;
		Request.PairUnitID = Slot.AssignedStaff.PairUnitRef.ObjectID;
		Request.OldID = OldSlot != none ? OldSlot.AssignedStaff.UnitRef.ObjectID : 0;
		Request.bGhost = Unit != none && Unit.StaffingSlot.ObjectID != Slot.ObjectID;
		return;
	}
}

/// XComGameState_StaffSlot.EmptySlot: the slot that held a unit and is empty now.
static function RecognizeEmptyStaffSlot(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_StaffSlot Slot, OldSlot;

	foreach GameState.IterateByClassType(class'XComGameState_StaffSlot', Slot)
	{
		if (Slot.IsSlotFilled())
		{
			continue;
		}
		OldSlot = XComGameState_StaffSlot(Before(GameState, Slot.ObjectID));
		if (OldSlot != none && OldSlot.IsSlotFilled())
		{
			Request.Kind = 'EmptyStaffSlot';
			Request.ObjectID = Slot.ObjectID;
			Request.UnitID = OldSlot.AssignedStaff.UnitRef.ObjectID;
			return;
		}
	}
}

/// XComGameState_HeadquartersRoom.StartClearRoom: the room that is being cleared now, or was
/// cleared at once (XComHQ.bInstantSingleExcavation).
static function RecognizeClearRoom(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_HeadquartersRoom Room, OldRoom;

	foreach GameState.IterateByClassType(class'XComGameState_HeadquartersRoom', Room)
	{
		OldRoom = XComGameState_HeadquartersRoom(Before(GameState, Room.ObjectID));
		if (OldRoom == none)
		{
			continue;
		}
		if ((Room.ClearingRoom && !OldRoom.ClearingRoom) || (Room.bSpecialRoomFeatureCleared && !OldRoom.bSpecialRoomFeatureCleared))
		{
			Request.Kind = 'ClearRoom';
			Request.ObjectID = Room.ObjectID;
			return;
		}
	}
}

/// UIChooseUpgrade.StartUpgradeFacility: a new upgrade object on a facility.
static function RecognizeUpgrade(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_FacilityUpgrade Upgrade;

	foreach GameState.IterateByClassType(class'XComGameState_FacilityUpgrade', Upgrade)
	{
		if (Before(GameState, Upgrade.ObjectID) == none && Upgrade.Facility.ObjectID != 0)
		{
			Request.Kind = 'UpgradeFacility';
			Request.ObjectID = Upgrade.Facility.ObjectID;
			Request.TemplateName = Upgrade.GetMyTemplateName();
			return;
		}
	}
}

/// XComHQ.AddSoldierUnlockTemplate: the unlock that is new in the list.
static function RecognizeSoldierUnlock(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_HeadquartersXCom XComHQ, OldHQ;
	local name UnlockName;

	foreach GameState.IterateByClassType(class'XComGameState_HeadquartersXCom', XComHQ)
	{
		OldHQ = XComGameState_HeadquartersXCom(Before(GameState, XComHQ.ObjectID));
		foreach XComHQ.SoldierUnlockTemplates(UnlockName)
		{
			if (OldHQ == none || !OldHQ.HasSoldierUnlockTemplate(UnlockName))
			{
				Request.Kind = 'SoldierUnlock';
				Request.TemplateName = UnlockName;
				return;
			}
		}
	}
}

/// UIChooseClass.OnClassSelected: the GTS slot filled with the rookie, and the training
/// project the slot started, with the class the player chose.
static function RecognizeTrainRookie(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_HeadquartersProjectTrainRookie Project;
	local XComGameState_StaffSlot Slot;

	foreach GameState.IterateByClassType(class'XComGameState_HeadquartersProjectTrainRookie', Project)
	{
		Request.Kind = 'TrainRookie';
		Request.UnitID = Project.ProjectFocus.ObjectID;
		Request.TemplateName = Project.NewClassName;
		foreach GameState.IterateByClassType(class'XComGameState_StaffSlot', Slot)
		{
			if (Slot.GetAssignedStaffRef().ObjectID == Request.UnitID)
			{
				Request.ObjectID = Slot.ObjectID;
			}
		}
		return;
	}
}

/// UIChoosePsiAbility.OnAbilitySelected: a psi operative's training in an ability, started or
/// resumed. The operative was put in the Psi Lab just before ("Fill Staff Slot").
static function RecognizeTrainPsiAbility(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_HeadquartersProjectPsiTraining Project;

	foreach GameState.IterateByClassType(class'XComGameState_HeadquartersProjectPsiTraining', Project)
	{
		if (!Project.bForcePaused)
		{
			Request.Kind = 'TrainPsiAbility';
			Request.UnitID = Project.ProjectFocus.ObjectID;
			Request.Index = Project.iAbilityRank;
			Request.Index2 = Project.iAbilityBranch;
			return;
		}
	}
}

/// UICovertActionCostSlot: an optional cost slot of a covert action, bought or given back.
static function RecognizeCovertActionCost(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_CovertAction Action, OldAction;
	local int i;

	foreach GameState.IterateByClassType(class'XComGameState_CovertAction', Action)
	{
		OldAction = XComGameState_CovertAction(Before(GameState, Action.ObjectID));
		if (OldAction == none)
		{
			continue;
		}
		for (i = 0; i < Action.CostSlots.Length && i < OldAction.CostSlots.Length; i++)
		{
			if (Action.CostSlots[i].bPurchased != OldAction.CostSlots[i].bPurchased)
			{
				Request.Kind = 'CovertActionCost';
				Request.ObjectID = Action.ObjectID;
				Request.Index = i;
				Request.bFlag = Action.CostSlots[i].bPurchased;
				return;
			}
		}
	}
}

/// UICovertActions.ClearSlots and XComGameState_CovertAction.StartAction: the action they are
/// about. The screen clears the action it shows every time it closes without starting it, so
/// that only counts when something was put in it.
static function RecognizeCovertAction(XComGameState GameState, name Kind, out CoopRequest Request)
{
	local XComGameState_CovertAction Action;

	foreach GameState.IterateByClassType(class'XComGameState_CovertAction', Action)
	{
		if ((Kind == 'LaunchCovertAction' && Action.bStarted) || (Kind == 'ClearCovertAction' && HadSomethingToClear(GameState, Action)))
		{
			Request.Kind = Kind;
			Request.ObjectID = Action.ObjectID;
			return;
		}
	}
}

/// Just before this game state: a soldier in one of the action's slots, or a cost slot bought.
static function bool HadSomethingToClear(XComGameState GameState, XComGameState_CovertAction Action)
{
	local XComGameState_CovertAction OldAction;
	local XComGameState_StaffSlot OldSlot;
	local int i;

	OldAction = XComGameState_CovertAction(Before(GameState, Action.ObjectID));
	if (OldAction == none)
	{
		return false;
	}
	for (i = 0; i < OldAction.CostSlots.Length; i++)
	{
		if (OldAction.CostSlots[i].bPurchased)
		{
			return true;
		}
	}
	for (i = 0; i < OldAction.StaffSlots.Length; i++)
	{
		OldSlot = XComGameState_StaffSlot(Before(GameState, OldAction.StaffSlots[i].StaffSlotRef.ObjectID));
		if (OldSlot != none && OldSlot.IsSlotFilled())
		{
			return true;
		}
	}
	return false;
}

/// XComGameStateContext_HeadquartersOrder. A soldier taken out of the GTS, the Psi Lab (first
/// training), the Training Center or the Infirmary: the slot's EmptySlotStopProject issues a
/// cancel order for the project, which also empties the slot. A room, a clearing or an upgrade
/// cancelled: XComHQ's Cancel...Project issues the order after paying back.
static function RecognizeOrder(XComGameState GameState, XComGameStateContext_HeadquartersOrder OrderContext, out CoopRequest Request)
{
	local XComGameState_HeadquartersProject Project;
	local XComGameState_Unit Unit;

	switch (OrderContext.InputContext.OrderType)
	{
	case eHeadquartersOrderType_CancelTrainRookie:
	case eHeadquartersOrderType_CancelRespecSoldier:
	case eHeadquartersOrderType_CancelPsiTraining:
	case eHeadquartersOrderType_CancelRemoveTraits:
		Project = XComGameState_HeadquartersProject(Before(GameState, OrderContext.InputContext.AcquireObjectReference.ObjectID));
		if (Project != none)
		{
			Unit = XComGameState_Unit(Before(GameState, Project.ProjectFocus.ObjectID));
		}
		if (Unit != none && Unit.StaffingSlot.ObjectID != 0)
		{
			Request.Kind = 'StopTraining';
			Request.ObjectID = Unit.StaffingSlot.ObjectID;
			Request.UnitID = Unit.ObjectID;
		}
		break;
	case eHeadquartersOrderType_CancelFacilityConstruction:
	case eHeadquartersOrderType_CancelClearRoom:
	case eHeadquartersOrderType_CancelUpgradeFacility:
		Request.Kind = 'CancelProject';
		Request.ObjectID = OrderContext.InputContext.AcquireObjectReference.ObjectID;
		Request.Index = OrderContext.InputContext.OrderType;
		break;
	// A soldier dismissed in the Armory (XComHQ.FireStaff).
	case eHeadquartersOrderType_FireStaff:
		Request.Kind = 'DismissSoldier';
		Request.UnitID = OrderContext.InputContext.AcquireObjectReference.ObjectID;
		break;
	default:
		break;
	}
}

/// UISoldierBondConfirmScreen.ConfirmClicked. A first bond is made at once; a higher one is a
/// project in a Training Center slot, filled with both soldiers.
static function RecognizeBond(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_StaffSlot Slot, OldSlot;
	local XComGameState_Unit Unit, OldUnit;
	local StateObjectReference MateRef, OldMateRef;

	foreach GameState.IterateByClassType(class'XComGameState_StaffSlot', Slot)
	{
		OldSlot = XComGameState_StaffSlot(Before(GameState, Slot.ObjectID));
		if (Slot.AssignedStaff.PairUnitRef.ObjectID != 0 && (OldSlot == none || !OldSlot.IsSlotFilled()))
		{
			Request.Kind = 'BondSoldiers';
			Request.ObjectID = Slot.ObjectID;
			Request.UnitID = Slot.AssignedStaff.UnitRef.ObjectID;
			Request.PairUnitID = Slot.AssignedStaff.PairUnitRef.ObjectID;
			return;
		}
	}
	foreach GameState.IterateByClassType(class'XComGameState_Unit', Unit)
	{
		OldUnit = XComGameState_Unit(Before(GameState, Unit.ObjectID));
		if (Unit.HasSoldierBond(MateRef) && (OldUnit == none || !OldUnit.HasSoldierBond(OldMateRef)))
		{
			Request.Kind = 'BondSoldiers';
			Request.UnitID = Unit.ObjectID;
			Request.PairUnitID = MateRef.ObjectID;
			return;
		}
	}
}

/// "Pause Psi Ability Training" and "Stop Soldier Bond Project": the slot's EmptySlotStopProject
/// stops the project and empties the slot in one game state.
static function RecognizeStopTraining(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_StaffSlot Slot, OldSlot;

	foreach GameState.IterateByClassType(class'XComGameState_StaffSlot', Slot)
	{
		OldSlot = XComGameState_StaffSlot(Before(GameState, Slot.ObjectID));
		if (!Slot.IsSlotFilled() && OldSlot != none && OldSlot.IsSlotFilled())
		{
			Request.Kind = 'StopTraining';
			Request.ObjectID = Slot.ObjectID;
			Request.UnitID = OldSlot.AssignedStaff.UnitRef.ObjectID;
			return;
		}
	}
}

/// UIStrategyPolicy.PlayCard and RemoveCardFromSlot: the slot of a faction (its own orders) or
/// of the Resistance HQ (the wild card slots) whose order changed.
static function RecognizeCard(XComGameState GameState, name Kind, out CoopRequest Request)
{
	local XComGameState_ResistanceFaction Faction, OldFaction;
	local XComGameState_HeadquartersResistance ResHQ, OldResHQ;

	foreach GameState.IterateByClassType(class'XComGameState_ResistanceFaction', Faction)
	{
		OldFaction = XComGameState_ResistanceFaction(Before(GameState, Faction.ObjectID));
		if (OldFaction != none && FindChangedSlot(OldFaction.CardSlots, Faction.CardSlots, Kind, Faction.ObjectID, Request))
		{
			return;
		}
	}
	foreach GameState.IterateByClassType(class'XComGameState_HeadquartersResistance', ResHQ)
	{
		OldResHQ = XComGameState_HeadquartersResistance(Before(GameState, ResHQ.ObjectID));
		if (OldResHQ != none && FindChangedSlot(OldResHQ.WildCardSlots, ResHQ.WildCardSlots, Kind, ResHQ.ObjectID, Request))
		{
			return;
		}
	}
}

/// UIAdventOperations.OnRevealClicked: the secret Dark Event that is not secret any more.
static function RecognizeRevealDarkEvent(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_DarkEvent DarkEvent, OldDarkEvent;

	foreach GameState.IterateByClassType(class'XComGameState_DarkEvent', DarkEvent)
	{
		OldDarkEvent = XComGameState_DarkEvent(Before(GameState, DarkEvent.ObjectID));
		if (!DarkEvent.bSecretEvent && OldDarkEvent != none && OldDarkEvent.bSecretEvent)
		{
			Request.Kind = 'RevealDarkEvent';
			Request.ObjectID = DarkEvent.ObjectID;
			return;
		}
	}
}

/// PlaceCard: a slot that now holds another order. RemoveCard: a slot that held one and is empty.
static function bool FindChangedSlot(const out array<StateObjectReference> OldSlots, const out array<StateObjectReference> NewSlots,
	name Kind, int ContainerID, out CoopRequest Request)
{
	local int i;

	for (i = 0; i < NewSlots.Length && i < OldSlots.Length; i++)
	{
		if (NewSlots[i].ObjectID == OldSlots[i].ObjectID)
		{
			continue;
		}
		if ((Kind == 'PlaceCard' && NewSlots[i].ObjectID != 0) || (Kind == 'RemoveCard' && NewSlots[i].ObjectID == 0))
		{
			Request.Kind = Kind;
			Request.ObjectID = ContainerID;
			Request.Index = i;
			Request.CardID = (Kind == 'PlaceCard') ? NewSlots[i].ObjectID : OldSlots[i].ObjectID;
			return true;
		}
	}
	return false;
}

// --- Client: soldiers (phase 3, step 4) ----------------------------------------------------------

/// The object as this game state left it.
static function XComGameState_BaseObject At(XComGameState GameState, int ObjectID)
{
	return `XCOMHISTORY.GetGameStateForObjectID(ObjectID, eReturnType_Reference, GameState.HistoryIndex);
}

/// The items a soldier has after this game state and did not have before it (Added), and the
/// other way round (Removed, as they were before, so with the slot they were in).
static function InventoryChanges(XComGameState GameState, XComGameState_Unit OldUnit, XComGameState_Unit Unit,
	out array<XComGameState_Item> Added, out array<XComGameState_Item> Removed)
{
	local XComGameState_Item Item;
	local int i;

	Added.Length = 0;
	Removed.Length = 0;
	for (i = 0; i < Unit.InventoryItems.Length; i++)
	{
		if (OldUnit.InventoryItems.Find('ObjectID', Unit.InventoryItems[i].ObjectID) == INDEX_NONE)
		{
			Item = XComGameState_Item(At(GameState, Unit.InventoryItems[i].ObjectID));
			if (Item != none)
			{
				Added.AddItem(Item);
			}
		}
	}
	for (i = 0; i < OldUnit.InventoryItems.Length; i++)
	{
		if (Unit.InventoryItems.Find('ObjectID', OldUnit.InventoryItems[i].ObjectID) == INDEX_NONE)
		{
			Item = XComGameState_Item(Before(GameState, OldUnit.InventoryItems[i].ObjectID));
			if (Item != none)
			{
				Removed.AddItem(Item);
			}
		}
	}
}

/// Where an item put on a soldier came from in storage, as the host knows it: the item itself
/// if it was there before (one of a kind), or the stack whose count went down by it. 0 for an
/// item that never runs out: the host makes its own from the template.
/// (XComGameState_HeadquartersXCom.GetItemFromInventory makes a new object in both last cases.)
static function int SourceItemID(XComGameState GameState, XComGameState_Item Item)
{
	local XComGameState_Item Stack, OldStack;

	if (Before(GameState, Item.ObjectID) != none)
	{
		return Item.ObjectID;
	}
	foreach GameState.IterateByClassType(class'XComGameState_Item', Stack)
	{
		if (Stack.ObjectID != Item.ObjectID && Stack.GetMyTemplateName() == Item.GetMyTemplateName())
		{
			OldStack = XComGameState_Item(Before(GameState, Stack.ObjectID));
			if (OldStack != none && Stack.Quantity < OldStack.Quantity)
			{
				return Stack.ObjectID;
			}
		}
	}
	return 0;
}

/// UIArmory_Loadout.EquipItem: the item put in the slot the player chose, and the one it
/// replaced. ValidateLoadout may fill other slots in the same game state (a heavy weapon with
/// new armour); the host's own ValidateLoadout does that again. The slot the player chose is
/// the one where an item came off and another went on; without that, the first item put on.
static function RecognizeEquip(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_Unit Unit, OldUnit;
	local array<XComGameState_Item> Added, Removed;
	local XComGameState_Item NewItem, OldItem;
	local int i, j;

	foreach GameState.IterateByClassType(class'XComGameState_Unit', Unit)
	{
		OldUnit = XComGameState_Unit(Before(GameState, Unit.ObjectID));
		if (OldUnit == none)
		{
			continue;
		}
		InventoryChanges(GameState, OldUnit, Unit, Added, Removed);
		if (Added.Length == 0)
		{
			continue;
		}
		NewItem = none;
		OldItem = none;
		for (i = 0; i < Added.Length && NewItem == none; i++)
		{
			for (j = 0; j < Removed.Length; j++)
			{
				if (Removed[j].InventorySlot == Added[i].InventorySlot)
				{
					NewItem = Added[i];
					OldItem = Removed[j];
					break;
				}
			}
		}
		if (NewItem == none)
		{
			NewItem = Added[0];
		}
		Request.Kind = 'EquipItem';
		Request.UnitID = Unit.ObjectID;
		Request.Index = NewItem.InventorySlot;
		Request.TemplateName = NewItem.GetMyTemplateName();
		Request.ObjectID = SourceItemID(GameState, NewItem);
		Request.OldID = OldItem != none ? OldItem.ObjectID : 0;
		// Several items in one slot (utility items): the screen puts the new one first when the
		// one it replaced was first in that slot (UIArmory_Loadout.EquipItem, AddToFront).
		Request.bFlag = OldItem != none && FirstItemInSlot(GameState, OldUnit, OldItem.InventorySlot) == OldItem.ObjectID;
		return;
	}
}

/// UIBlackMarket_Sell.OnConfirmButtonClicked: what was sold, as "item:count". A stack sold in
/// part is fewer now; an item sold whole is no longer in storage.
static function RecognizeBlackMarketSell(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_HeadquartersXCom XComHQ, OldXComHQ;
	local XComGameState_Item Item, OldItem;
	local int i;

	foreach GameState.IterateByClassType(class'XComGameState_Item', Item)
	{
		OldItem = XComGameState_Item(Before(GameState, Item.ObjectID));
		if (OldItem != none && Item.Quantity < OldItem.Quantity)
		{
			Request.Values.AddItem(string(Item.ObjectID) $ ":" $ string(OldItem.Quantity - Item.Quantity));
		}
	}
	foreach GameState.IterateByClassType(class'XComGameState_HeadquartersXCom', XComHQ)
	{
		OldXComHQ = XComGameState_HeadquartersXCom(Before(GameState, XComHQ.ObjectID));
		if (OldXComHQ == none)
		{
			continue;
		}
		for (i = 0; i < OldXComHQ.Inventory.Length; i++)
		{
			if (XComHQ.Inventory.Find('ObjectID', OldXComHQ.Inventory[i].ObjectID) == INDEX_NONE
				&& GameState.GetGameStateForObjectID(OldXComHQ.Inventory[i].ObjectID) == none)
			{
				OldItem = XComGameState_Item(Before(GameState, OldXComHQ.Inventory[i].ObjectID));
				if (OldItem != none)
				{
					Request.Values.AddItem(string(OldItem.ObjectID) $ ":" $ string(OldItem.Quantity));
				}
			}
		}
	}
	if (Request.Values.Length > 0)
	{
		Request.Kind = 'BlackMarketSell';
	}
}

/// XComGameState_HeadquartersResistance.BuyResistanceGood: the good no longer offered. A
/// resistance mode bought takes the other modes off the list too; the one bought is the mode
/// now active.
static function RecognizeResistanceGood(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_HeadquartersResistance ResHQ, OldResHQ;
	local XComGameState_Reward Reward;
	local int i;

	foreach GameState.IterateByClassType(class'XComGameState_HeadquartersResistance', ResHQ)
	{
		OldResHQ = XComGameState_HeadquartersResistance(Before(GameState, ResHQ.ObjectID));
		if (OldResHQ == none)
		{
			continue;
		}
		for (i = 0; i < OldResHQ.ResistanceGoods.Length; i++)
		{
			if (ResHQ.ResistanceGoods.Find('RewardRef', OldResHQ.ResistanceGoods[i].RewardRef) != INDEX_NONE)
			{
				continue;
			}
			Reward = XComGameState_Reward(Before(GameState, OldResHQ.ResistanceGoods[i].RewardRef.ObjectID));
			if (Reward != none && Reward.GetMyTemplateName() == 'Reward_ResistanceMode' && Reward.RewardObjectTemplateName != ResHQ.ResistanceMode)
			{
				continue;
			}
			Request.Kind = 'ResistanceGood';
			Request.ObjectID = OldResHQ.ResistanceGoods[i].RewardRef.ObjectID;
			return;
		}
	}
}

/// UIFacility_ProvingGround: a project taken out of the queue (CancelProvingGround: the
/// project), or the queue in a new order (MoveBuildQueue: the facility, the projects in order).
static function RecognizeBuildQueue(XComGameState GameState, name Kind, out CoopRequest Request)
{
	local XComGameState_FacilityXCom Facility, OldFacility;
	local int i;

	foreach GameState.IterateByClassType(class'XComGameState_FacilityXCom', Facility)
	{
		OldFacility = XComGameState_FacilityXCom(Before(GameState, Facility.ObjectID));
		if (OldFacility == none)
		{
			continue;
		}
		if (Kind == 'CancelProvingGround')
		{
			for (i = 0; i < OldFacility.BuildQueue.Length; i++)
			{
				if (Facility.BuildQueue.Find('ObjectID', OldFacility.BuildQueue[i].ObjectID) == INDEX_NONE)
				{
					Request.Kind = Kind;
					Request.ObjectID = OldFacility.BuildQueue[i].ObjectID;
					return;
				}
			}
			continue;
		}
		Request.Kind = Kind;
		Request.ObjectID = Facility.ObjectID;
		for (i = 0; i < Facility.BuildQueue.Length; i++)
		{
			Request.Values.AddItem(string(Facility.BuildQueue[i].ObjectID));
		}
		return;
	}
}

/// The first item a soldier had in a slot before this game state, or 0.
static function int FirstItemInSlot(XComGameState GameState, XComGameState_Unit OldUnit, EInventorySlot Slot)
{
	local XComGameState_Item Item;
	local int i;

	for (i = 0; i < OldUnit.InventoryItems.Length; i++)
	{
		Item = XComGameState_Item(Before(GameState, OldUnit.InventoryItems[i].ObjectID));
		if (Item != none && Item.InventorySlot == Slot)
		{
			return Item.ObjectID;
		}
	}
	return 0;
}

/// UIArmory_LoadoutItem.OnDropItemClicked (UnequipItem) and UIInventory_Implants.RemoveImplant
/// (RemovePCS): the item that came off the soldier. A default item ValidateLoadout puts on
/// instead comes again on the host.
static function RecognizeUnequip(XComGameState GameState, name Kind, out CoopRequest Request)
{
	local XComGameState_Unit Unit, OldUnit;
	local array<XComGameState_Item> Added, Removed;
	local int i;

	foreach GameState.IterateByClassType(class'XComGameState_Unit', Unit)
	{
		OldUnit = XComGameState_Unit(Before(GameState, Unit.ObjectID));
		if (OldUnit == none)
		{
			continue;
		}
		InventoryChanges(GameState, OldUnit, Unit, Added, Removed);
		for (i = 0; i < Removed.Length; i++)
		{
			if (Kind != 'RemovePCS' || Removed[i].InventorySlot == eInvSlot_CombatSim)
			{
				Request.Kind = Kind;
				Request.UnitID = Unit.ObjectID;
				Request.ObjectID = Removed[i].ObjectID;
				return;
			}
		}
	}
}

/// UIInventory_Implants.InstallImplant: the PCS now in the soldier's PCS slot.
static function RecognizeInstallPCS(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_Unit Unit, OldUnit;
	local array<XComGameState_Item> Added, Removed;
	local int i;

	foreach GameState.IterateByClassType(class'XComGameState_Unit', Unit)
	{
		OldUnit = XComGameState_Unit(Before(GameState, Unit.ObjectID));
		if (OldUnit == none)
		{
			continue;
		}
		InventoryChanges(GameState, OldUnit, Unit, Added, Removed);
		for (i = 0; i < Added.Length; i++)
		{
			if (Added[i].InventorySlot == eInvSlot_CombatSim)
			{
				Request.Kind = 'InstallPCS';
				Request.UnitID = Unit.ObjectID;
				Request.TemplateName = Added[i].GetMyTemplateName();
				Request.ObjectID = SourceItemID(GameState, Added[i]);
				return;
			}
		}
	}
}

/// UIArmory_Loadout's "make items available" (OnStrip...DialogCallback): every other soldier's
/// items of one kind go to storage, and the soldiers remember them (OldInventoryItems). Which
/// kind it was, the slots of what came off tell (CHItemSlot.SLOT_ITEM, SLOT_ARMOR, SLOT_WEAPON).
static function RecognizeStripGear(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_Unit Unit, OldUnit;
	local array<XComGameState_Item> Added, Removed;
	local array<EInventorySlot> ItemSlots, ArmorSlots, WeaponSlots;
	local int i, Mask;

	class'CHItemSlot'.static.CollectSlots(class'CHItemSlot'.const.SLOT_ITEM, ItemSlots);
	class'CHItemSlot'.static.CollectSlots(class'CHItemSlot'.const.SLOT_ARMOR, ArmorSlots);
	class'CHItemSlot'.static.CollectSlots(class'CHItemSlot'.const.SLOT_WEAPON, WeaponSlots);
	foreach GameState.IterateByClassType(class'XComGameState_Unit', Unit)
	{
		OldUnit = XComGameState_Unit(Before(GameState, Unit.ObjectID));
		if (OldUnit == none)
		{
			continue;
		}
		InventoryChanges(GameState, OldUnit, Unit, Added, Removed);
		if (Removed.Length == 0)
		{
			continue;
		}
		Request.Values.AddItem(string(Unit.ObjectID));
		for (i = 0; i < Removed.Length; i++)
		{
			if (ItemSlots.Find(Removed[i].InventorySlot) != INDEX_NONE)
			{
				Mask = Mask | class'CHItemSlot'.const.SLOT_ITEM;
			}
			if (ArmorSlots.Find(Removed[i].InventorySlot) != INDEX_NONE)
			{
				Mask = Mask | class'CHItemSlot'.const.SLOT_ARMOR;
			}
			if (WeaponSlots.Find(Removed[i].InventorySlot) != INDEX_NONE)
			{
				Mask = Mask | class'CHItemSlot'.const.SLOT_WEAPON;
			}
		}
	}
	if (Request.Values.Length > 0 && Mask != 0)
	{
		Request.Kind = 'StripGear';
		Request.Index = Mask;
	}
	else
	{
		Request.Values.Length = 0;
	}
}

/// UIArmory_Loadout.ResetAvailableEquipment, when the screen closes: the soldiers whose items
/// were made available get back what is still in storage (EquipOldItems).
static function RecognizeResetEquipment(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_Unit Unit;

	foreach GameState.IterateByClassType(class'XComGameState_Unit', Unit)
	{
		Request.Values.AddItem(string(Unit.ObjectID));
	}
	if (Request.Values.Length > 0)
	{
		Request.Kind = 'ResetEquipment';
	}
}

/// UIArmory_WeaponUpgrade.EquipUpgradeCallback: the upgrade slot whose upgrade changed.
static function RecognizeWeaponUpgrade(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_Item Weapon, OldWeapon;
	local array<name> Upgrades, OldUpgrades;
	local int i;

	foreach GameState.IterateByClassType(class'XComGameState_Item', Weapon)
	{
		OldWeapon = XComGameState_Item(Before(GameState, Weapon.ObjectID));
		if (OldWeapon == none)
		{
			continue;
		}
		Upgrades = Weapon.GetMyWeaponUpgradeTemplateNames();
		OldUpgrades = OldWeapon.GetMyWeaponUpgradeTemplateNames();
		for (i = 0; i < Upgrades.Length; i++)
		{
			if (Upgrades[i] != '' && (i >= OldUpgrades.Length || OldUpgrades[i] != Upgrades[i]))
			{
				Request.Kind = 'WeaponUpgrade';
				Request.ObjectID = Weapon.ObjectID;
				Request.Index = i;
				Request.TemplateName = Upgrades[i];
				return;
			}
		}
	}
}

/// UIArmory_WeaponUpgrade (name and colours) and XComCharacterCustomization (colours): the
/// weapon's name and look as they are now.
static function RecognizeWeaponCustomize(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_Item Weapon;

	foreach GameState.IterateByClassType(class'XComGameState_Item', Weapon)
	{
		Request.Kind = 'WeaponCustomize';
		Request.ObjectID = Weapon.ObjectID;
		Request.Values.AddItem(Weapon.Nickname);
		Request.Values.AddItem(string(Weapon.WeaponAppearance.iWeaponTint));
		Request.Values.AddItem(string(Weapon.WeaponAppearance.iWeaponDeco));
		Request.Values.AddItem(string(Weapon.WeaponAppearance.nmWeaponPattern));
		return;
	}
}

/// XComCharacterCustomization.SubmitUnitCustomizationChanges: the soldier's look, names and
/// country as they are now, and the biography. (The customization screens change the soldier
/// in the history itself while the player browses; this game state only copies it.)
static function RecognizeUnitCustomize(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_Unit Unit;

	foreach GameState.IterateByClassType(class'XComGameState_Unit', Unit)
	{
		Request.Kind = 'UnitCustomize';
		Request.UnitID = Unit.ObjectID;
		AppearanceToValues(Unit.kAppearance, Request.Values);
		Request.Values.AddItem(Unit.SafeGetCharacterFirstName());
		Request.Values.AddItem(Unit.SafeGetCharacterLastName());
		Request.Values.AddItem(Unit.SafeGetCharacterNickName());
		Request.Values.AddItem(string(Unit.GetCountry()));
		Request.Values.AddItem(Unit.GetBackground());
		return;
	}
}

/// UIArmory_Promotion and UIArmory_PromotionHero (ComfirmAbilityCallback): the ability bought,
/// as its rank and branch. The Armory's promote button makes a "Soldier Promotion" too
/// (X2StrategyGameRulesetDataStructures.PromoteSoldier): a new rank, for a rookie with the class
/// the client's game picked. That one is a RankUp; the abilities the new rank brings by itself
/// are part of it. Sent as an ability, a rookie's promotion was refused (the host's soldier had
/// no rank to buy it at), and the client's promotion screen stood empty (01.12.2026).
static function RecognizePromotion(XComGameState GameState, bool bHeroScreen, out CoopRequest Request)
{
	local XComGameState_Unit Unit, OldUnit;
	local int i, j;
	local bool bHad;

	foreach GameState.IterateByClassType(class'XComGameState_Unit', Unit)
	{
		OldUnit = XComGameState_Unit(Before(GameState, Unit.ObjectID));
		if (OldUnit == none)
		{
			continue;
		}
		if (Unit.GetRank() > OldUnit.GetRank())
		{
			Request.Kind = 'RankUp';
			Request.UnitID = Unit.ObjectID;
			Request.Index = Unit.GetRank();
			Request.TemplateName = Unit.GetSoldierClassTemplateName();
			return;
		}
		for (i = 0; i < Unit.m_SoldierProgressionAbilties.Length; i++)
		{
			bHad = false;
			for (j = 0; j < OldUnit.m_SoldierProgressionAbilties.Length; j++)
			{
				if (OldUnit.m_SoldierProgressionAbilties[j].iRank == Unit.m_SoldierProgressionAbilties[i].iRank
					&& OldUnit.m_SoldierProgressionAbilties[j].iBranch == Unit.m_SoldierProgressionAbilties[i].iBranch)
				{
					bHad = true;
					break;
				}
			}
			if (!bHad)
			{
				Request.Kind = 'PromoteSoldier';
				Request.UnitID = Unit.ObjectID;
				Request.Index = Unit.m_SoldierProgressionAbilties[i].iRank;
				Request.Index2 = Unit.m_SoldierProgressionAbilties[i].iBranch;
				Request.bFlag = bHeroScreen;
				return;
			}
		}
	}
}

/// XComGameState_HeadquartersResistance.GiveRecruit: the recruit no longer on the list.
static function RecognizeRecruit(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_HeadquartersResistance ResHQ, OldResHQ;
	local int i;

	foreach GameState.IterateByClassType(class'XComGameState_HeadquartersResistance', ResHQ)
	{
		OldResHQ = XComGameState_HeadquartersResistance(Before(GameState, ResHQ.ObjectID));
		if (OldResHQ == none)
		{
			continue;
		}
		for (i = 0; i < OldResHQ.Recruits.Length; i++)
		{
			if (ResHQ.Recruits.Find('ObjectID', OldResHQ.Recruits[i].ObjectID) == INDEX_NONE)
			{
				Request.Kind = 'RecruitSoldier';
				Request.UnitID = OldResHQ.Recruits[i].ObjectID;
				return;
			}
		}
	}
}

// --- Client: the Geoscape (phase 3, step 5) ------------------------------------------------------

/// The scan button is not recognized here: whether "Update Scanning Site" started or paused
/// the scan is protected in XComGameState_ScanningSite. The session sees the button itself
/// (Session.FreezeClientTime: the client's time scale is scanning only right after it) and
/// sends ScanRequest; a press while the host scans is sent as the press that stops it (bFlag).
/// A pause of the client's own is not sent: the client's game pauses by itself when a popup
/// opens on its Geoscape (XGGeoscape.Pause), and the host's time would stop with it.
static function bool ScanRequest(int BaseIndex, out CoopRequest Request)
{
	local XComGameState_ScanningSite Site;

	Site = GetXComHQ().GetCurrentScanningSite();
	if (Site == none)
	{
		return false;
	}
	Request.Kind = 'Scan';
	Request.ObjectID = Site.ObjectID;
	Request.BaseIndex = BaseIndex;
	return true;
}

/// XComHQ.SetPendingPointOfTravel (from XComGameState_GeoscapeEntity.ConfirmSelection): where
/// the player sent the Avenger or the Skyranger. The flight that follows on the client is the
/// client's own and is undone; the host's comes with the mirroring.
static function RecognizeFlyTo(XComGameState GameState, out CoopRequest Request)
{
	local XComGameState_HeadquartersXCom XComHQ;

	foreach GameState.IterateByClassType(class'XComGameState_HeadquartersXCom', XComHQ)
	{
		// Back to the Avenger (InteractionComplete with RTB) is the game's own, not a destination.
		if (XComHQ.SelectedDestination.ObjectID != 0 && XComHQ.SelectedDestination.ObjectID != XComHQ.ObjectID)
		{
			Request.Kind = 'FlyTo';
			Request.ObjectID = XComHQ.SelectedDestination.ObjectID;
		}
		return;
	}
}

/// XComGameState_WorldRegion.MakeContactCallback and BuildOutpostCallback: the region paid for.
static function RecognizeRegion(XComGameState GameState, name Kind, out CoopRequest Request)
{
	local XComGameState_WorldRegion Region;

	foreach GameState.IterateByClassType(class'XComGameState_WorldRegion', Region)
	{
		Request.Kind = Kind;
		Request.ObjectID = Region.ObjectID;
		return;
	}
}

/// A soldier's look as strings, in the order of TAppearance (APPEARANCE_FIELDS of them).
static function AppearanceToValues(const out TAppearance A, out array<string> Values)
{
	Values.AddItem(string(A.nmHead));
	Values.AddItem(string(A.iGender));
	Values.AddItem(string(A.iRace));
	Values.AddItem(string(A.nmHaircut));
	Values.AddItem(string(A.iHairColor));
	Values.AddItem(string(A.iFacialHair));
	Values.AddItem(string(A.nmBeard));
	Values.AddItem(string(A.iSkinColor));
	Values.AddItem(string(A.iEyeColor));
	Values.AddItem(string(A.nmFlag));
	Values.AddItem(string(A.iVoice));
	Values.AddItem(string(A.iAttitude));
	Values.AddItem(string(A.iArmorDeco));
	Values.AddItem(string(A.iArmorTint));
	Values.AddItem(string(A.iArmorTintSecondary));
	Values.AddItem(string(A.iWeaponTint));
	Values.AddItem(string(A.iTattooTint));
	Values.AddItem(string(A.nmWeaponPattern));
	Values.AddItem(string(A.nmPawn));
	Values.AddItem(string(A.nmTorso));
	Values.AddItem(string(A.nmArms));
	Values.AddItem(string(A.nmLegs));
	Values.AddItem(string(A.nmHelmet));
	Values.AddItem(string(A.nmEye));
	Values.AddItem(string(A.nmTeeth));
	Values.AddItem(string(A.nmFacePropLower));
	Values.AddItem(string(A.nmFacePropUpper));
	Values.AddItem(string(A.nmPatterns));
	Values.AddItem(string(A.nmVoice));
	Values.AddItem(string(A.nmLanguage));
	Values.AddItem(string(A.nmTattoo_LeftArm));
	Values.AddItem(string(A.nmTattoo_RightArm));
	Values.AddItem(string(A.nmScars));
	Values.AddItem(string(A.nmTorso_Underlay));
	Values.AddItem(string(A.nmArms_Underlay));
	Values.AddItem(string(A.nmLegs_Underlay));
	Values.AddItem(string(A.nmFacePaint));
	Values.AddItem(string(A.nmLeftArm));
	Values.AddItem(string(A.nmRightArm));
	Values.AddItem(string(A.nmLeftArmDeco));
	Values.AddItem(string(A.nmRightArmDeco));
	Values.AddItem(string(A.nmLeftForearm));
	Values.AddItem(string(A.nmRightForearm));
	Values.AddItem(string(A.nmThighs));
	Values.AddItem(string(A.nmShins));
	Values.AddItem(string(A.nmTorsoDeco));
	Values.AddItem(string(A.bGhostPawn));
}

/// Reads what AppearanceToValues wrote. False if there are too few values.
static function bool ValuesToAppearance(const out array<string> Values, out TAppearance A)
{
	if (Values.Length < APPEARANCE_FIELDS)
	{
		return false;
	}
	A.nmHead = name(Values[0]);
	A.iGender = int(Values[1]);
	A.iRace = int(Values[2]);
	A.nmHaircut = name(Values[3]);
	A.iHairColor = int(Values[4]);
	A.iFacialHair = int(Values[5]);
	A.nmBeard = name(Values[6]);
	A.iSkinColor = int(Values[7]);
	A.iEyeColor = int(Values[8]);
	A.nmFlag = name(Values[9]);
	A.iVoice = int(Values[10]);
	A.iAttitude = int(Values[11]);
	A.iArmorDeco = int(Values[12]);
	A.iArmorTint = int(Values[13]);
	A.iArmorTintSecondary = int(Values[14]);
	A.iWeaponTint = int(Values[15]);
	A.iTattooTint = int(Values[16]);
	A.nmWeaponPattern = name(Values[17]);
	A.nmPawn = name(Values[18]);
	A.nmTorso = name(Values[19]);
	A.nmArms = name(Values[20]);
	A.nmLegs = name(Values[21]);
	A.nmHelmet = name(Values[22]);
	A.nmEye = name(Values[23]);
	A.nmTeeth = name(Values[24]);
	A.nmFacePropLower = name(Values[25]);
	A.nmFacePropUpper = name(Values[26]);
	A.nmPatterns = name(Values[27]);
	A.nmVoice = name(Values[28]);
	A.nmLanguage = name(Values[29]);
	A.nmTattoo_LeftArm = name(Values[30]);
	A.nmTattoo_RightArm = name(Values[31]);
	A.nmScars = name(Values[32]);
	A.nmTorso_Underlay = name(Values[33]);
	A.nmArms_Underlay = name(Values[34]);
	A.nmLegs_Underlay = name(Values[35]);
	A.nmFacePaint = name(Values[36]);
	A.nmLeftArm = name(Values[37]);
	A.nmRightArm = name(Values[38]);
	A.nmLeftArmDeco = name(Values[39]);
	A.nmRightArmDeco = name(Values[40]);
	A.nmLeftForearm = name(Values[41]);
	A.nmRightForearm = name(Values[42]);
	A.nmThighs = name(Values[43]);
	A.nmShins = name(Values[44]);
	A.nmTorsoDeco = name(Values[45]);
	A.bGhostPawn = bool(Values[46]);
	return true;
}

// --- Host: doing them -------------------------------------------------------------------------

/// Host: does the request in this campaign, the way the game's screens do. Returns '' when it
/// is done, or why not. Label: what it was, for the notice and the log.
static function name Execute(const out CoopRequest Request, out string Label)
{
	Label = Describe(Request);
	switch (Request.Kind)
	{
	case 'StartResearch':
		return StartResearch(Request.ObjectID);
	case 'BuildFacility':
		return BuildFacility(Request.ObjectID, Request.TemplateName);
	case 'BuildItem':
		return BuildItem(Request.TemplateName);
	case 'ProvingGround':
		return StartProvingGround(Request.ObjectID);
	case 'BlackMarketBuy':
		return BuyFromBlackMarket(Request.ObjectID);
	case 'FillStaffSlot':
		return FillStaffSlot(Request);
	case 'EmptyStaffSlot':
		return EmptyStaffSlot(Request.ObjectID, Request.UnitID);
	case 'ClearRoom':
		return ClearRoom(Request.ObjectID);
	case 'UpgradeFacility':
		return UpgradeFacility(Request.ObjectID, Request.TemplateName);
	case 'SoldierUnlock':
		return BuySoldierUnlock(Request.TemplateName);
	case 'TrainRookie':
		return TrainRookie(Request);
	case 'TrainPsiAbility':
		return TrainPsiAbility(Request);
	case 'CovertActionCost':
		return SetCovertActionCost(Request.ObjectID, Request.Index, Request.bFlag);
	case 'ClearCovertAction':
		return ClearCovertAction(Request.ObjectID);
	case 'LaunchCovertAction':
		return LaunchCovertAction(Request.ObjectID);
	case 'BondSoldiers':
		return BondSoldiers(Request);
	case 'StopTraining':
		return StopTraining(Request.ObjectID, Request.UnitID);
	case 'CancelProject':
		return CancelProject(Request.ObjectID, Request.Index);
	case 'PlaceCard':
	case 'RemoveCard':
		return ChangeCard(Request);
	case 'RevealDarkEvent':
		return RevealDarkEvent(Request.ObjectID);
	case 'EquipItem':
		return EquipItem(Request);
	case 'UnequipItem':
		return UnequipItem(Request.UnitID, Request.ObjectID);
	case 'StripGear':
		return StripGear(Request);
	case 'ResetEquipment':
		return ResetEquipment(Request);
	case 'InstallPCS':
		return InstallPCS(Request);
	case 'RemovePCS':
		return RemovePCS(Request.UnitID, Request.ObjectID);
	case 'WeaponUpgrade':
		return UpgradeWeapon(Request.ObjectID, Request.TemplateName, Request.Index);
	case 'WeaponCustomize':
		return CustomizeWeapon(Request);
	case 'UnitCustomize':
		return CustomizeUnit(Request);
	case 'PromoteSoldier':
		return PromoteSoldier(Request);
	case 'RankUp':
		return RankUp(Request);
	case 'SeenHeroPromotion':
		return SeenHeroPromotion();
	case 'RecruitSoldier':
		return RecruitSoldier(Request.UnitID);
	case 'DismissSoldier':
		return DismissSoldier(Request.UnitID);
	case 'Scan':
		// bFlag: the client pressed the scan button while this game was scanning, to stop it.
		return Request.bFlag ? StopScan() : StartScan(Request.ObjectID);
	case 'FlyTo':
		return FlyTo(Request.ObjectID);
	case 'MakeContact':
	case 'BuildOutpost':
		return ChangeRegion(Request.Kind, Request.ObjectID);
	case 'BlackMarketSell':
		return SellToBlackMarket(Request);
	case 'ResistanceGood':
		return BuyResistanceGood(Request.ObjectID);
	case 'CancelProvingGround':
		return CancelProvingGround(Request.ObjectID);
	case 'MoveBuildQueue':
		return MoveBuildQueue(Request);
	case 'SquadSlot':
		return SetSquadSlot(Request);
	default:
		return 'Unknown';
	}
}

/// Squad select chosen together (phase 5, step 6): a soldier into one of the client's places in the
/// squad, or out of it. Done through the host's open squad select the way that screen does it itself
/// (UISquadSelect.ChangeSlot: the screen's pending copy of the headquarters, then StoreGameStateChanges),
/// so the screen and the campaign stay one. Only while squad select is shared, only the client's own
/// places, and the place must still hold what the client saw there (first come, first served).
static function name SetSquadSlot(const out CoopRequest Request)
{
	local XComCoop_Session Session;
	local UISquadSelect SquadSelect;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_MissionSite Mission;
	local XComGameState_Unit Unit;
	local GeneratedMissionData MissionData;
	local StateObjectReference UnitRef;
	local int Slot, CurrentID, MinRank, MaxRank, i;

	Session = class'XComCoop_Session'.static.Get();
	SquadSelect = class'XComCoop_Session'.static.OpenSquadSelect();
	if (!Session.bSquadSelectShared || SquadSelect == none || SquadSelect.bLaunched)
	{
		return 'SquadSelectClosed';
	}
	Slot = Request.Index;
	if (Slot < 0 || Slot >= SquadSelect.SoldierSlotCount || Session.ClientSquadSlots.Find(Slot) == INDEX_NONE)
	{
		return 'NotYourPlace';
	}
	XComHQ = GetXComHQ();
	CurrentID = Slot < XComHQ.Squad.Length ? XComHQ.Squad[Slot].ObjectID : 0;
	if (CurrentID != Request.OldID)
	{
		return 'PlaceChanged';
	}
	if (CurrentID == Request.UnitID)
	{
		// Already so here; nothing to change, and nothing follows (Session.HandleRequestResult).
		return '';
	}
	if (Request.UnitID != 0)
	{
		Unit = CrewSoldier(Request.UnitID);
		if (Unit == none)
		{
			return 'NotAvailable';
		}
		for (i = 0; i < XComHQ.Squad.Length; i++)
		{
			if (XComHQ.Squad[i].ObjectID == Request.UnitID)
			{
				return 'AlreadyInSquad';
			}
		}
		// A mission with several squads: one chosen already (UISquadSelect.OnNextSquad keeps them there).
		for (i = 0; i < XComHQ.AllSquads.Length; i++)
		{
			if (XComHQ.AllSquads[i].SquadMembers.Find('ObjectID', Request.UnitID) != INDEX_NONE)
			{
				return 'AlreadyInSquad';
			}
		}
		// What the game's own list of soldiers checks (UIPersonnel_SquadSelect.UpdateList).
		MissionData = XComHQ.GetGeneratedMissionData(XComHQ.MissionRef.ObjectID);
		Mission = XComGameState_MissionSite(`XCOMHISTORY.GetGameStateForObjectID(XComHQ.MissionRef.ObjectID));
		if (!Unit.CanGoOnMission(MissionData.Mission.AllowDeployWoundedUnits)
			|| (Mission != none && Mission.HasRankLimits(MinRank, MaxRank) && (Unit.GetRank() < MinRank || Unit.GetRank() > MaxRank)))
		{
			return 'NotAvailable';
		}
		UnitRef = Unit.GetReference();
	}
	if (SquadSelect.UpdateState == none)
	{
		class'XComCoop_Session'.static.KeepSquadSelectHQ(SquadSelect);
		SquadSelect.CreatePendingStates();
	}
	if (SquadSelect.XComHQ.Squad.Length <= Slot)
	{
		SquadSelect.XComHQ.Squad.Length = Slot + 1;
	}
	SquadSelect.XComHQ.Squad[Slot] = UnitRef;
	SquadSelect.StoreGameStateChanges();
	return '';
}

/// UIArmory_PromotionHero.PopulateData: the first time a hero's promotion screen opens, the campaign
/// marks it as seen and Central says a line about it (the objective's narrative for OnHeroPromotionScreen).
/// The client's game makes that change every time its screen is drawn again until the host's campaign
/// has the mark; on 06.12.2026 that made the host send the whole campaign after each promotion from squad
/// select.
static function name SeenHeroPromotion()
{
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState NewGameState;

	XComHQ = GetXComHQ();
	if (XComHQ == none || XComHQ.bHasSeenHeroPromotionScreen)
	{
		return '';
	}
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Trigger Opened Hero Promotion Screen");
	XComHQ = XComGameState_HeadquartersXCom(NewGameState.ModifyStateObject(class'XComGameState_HeadquartersXCom', XComHQ.ObjectID));
	XComHQ.bHasSeenHeroPromotionScreen = true;
	`XEVENTMGR.TriggerEvent('OnHeroPromotionScreen', , , NewGameState);
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// UIChooseResearch.OnTechTableOption and its confirmations: a running project is paused
/// first, as when the player switches research.
static function name StartResearch(int TechID)
{
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_Tech TechState, CurrentTech;
	local X2TechTemplate Template;
	local XComGameState NewGameState;
	local StateObjectReference TechRef;
	local array<StateObjectReference> Available;
	local bool bShadow;

	TechState = XComGameState_Tech(`XCOMHISTORY.GetGameStateForObjectID(TechID));
	if (TechState == none || TechState.GetMyTemplate() == none)
	{
		return 'Unknown';
	}
	Template = TechState.GetMyTemplate();
	TechRef = TechState.GetReference();
	bShadow = Template.bShadowProject;
	XComHQ = GetXComHQ();

	CurrentTech = bShadow ? XComHQ.GetCurrentShadowTech() : XComHQ.GetCurrentResearchTech();
	if (CurrentTech != none && CurrentTech.ObjectID == TechID)
	{
		// Already running here: nothing to do.
		return '';
	}
	if (!XComHQ.HasPausedProject(TechRef))
	{
		Available = XComHQ.GetAvailableTechsForResearch(bShadow);
		if (Available.Find('ObjectID', TechID) == INDEX_NONE)
		{
			return 'NotAvailable';
		}
		if (!XComHQ.MeetsRequirmentsAndCanAffordCost(Template.Requirements, Template.Cost, XComHQ.ResearchCostScalars, 0.0, Template.AlternateRequirements))
		{
			return 'CannotAfford';
		}
	}

	if (bShadow)
	{
		if (XComHQ.HasActiveShadowProject())
		{
			NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Pause Shadow Project");
			XComHQ.PauseShadowProject(NewGameState);
			`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
			GetXComHQ().HandlePowerOrStaffingChange();
		}
	}
	else if (XComHQ.HasResearchProject())
	{
		NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Pause Research Project");
		XComHQ.PauseResearchProject(NewGameState);
		`XEVENTMGR.TriggerEvent('SwitchResearch', , , NewGameState);
		`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
		GetXComHQ().HandlePowerOrStaffingChange();
	}
	else if ((!TechState.IsInstant() && !Template.bAutopsy)
		|| class'XComGameState_HeadquartersXCom'.static.GetObjectiveStatus('T0_M6_WelcomeToLabsPt2') == eObjectiveState_InProgress)
	{
		NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Choose Research Event");
		`XEVENTMGR.TriggerEvent('ChooseResearch', TechState, TechState, NewGameState);
		`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	}
	GetXComHQ().SetNewResearchProject(TechRef);
	return '';
}

/// UIChooseFacility.OnAccept: the same checks (cost, power, staffing, a free room), then
/// XComHQ.AddFacilityProject.
static function name BuildFacility(int RoomID, name TemplateName)
{
	local X2StrategyElementTemplateManager StratMgr;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_HeadquartersRoom RoomState;
	local X2FacilityTemplate Template;
	local array<X2FacilityTemplate> Buildable;
	local int ScienceReq, EngineeringReq;

	StratMgr = class'X2StrategyElementTemplateManager'.static.GetStrategyElementTemplateManager();
	Template = X2FacilityTemplate(StratMgr.FindStrategyElementTemplate(TemplateName));
	RoomState = XComGameState_HeadquartersRoom(`XCOMHISTORY.GetGameStateForObjectID(RoomID));
	if (Template == none || RoomState == none)
	{
		return 'Unknown';
	}
	if (RoomState.UnderConstruction || RoomState.HasFacility())
	{
		return 'Busy';
	}
	Buildable = StratMgr.GetBuildableFacilityTemplates();
	if (Buildable.Find(Template) == INDEX_NONE)
	{
		return 'NotAvailable';
	}
	XComHQ = GetXComHQ();
	if (!XComHQ.MeetsRequirmentsAndCanAffordCost(Template.Requirements, Template.Cost, XComHQ.FacilityBuildCostScalars,
		XComHQ.GetPendingFacilityDiscountPercent(Template.DataName)))
	{
		return 'CannotAfford';
	}
	if (Template.iPower <= 0 && XComHQ.GetPowerConsumed() + Abs(Template.iPower) > XComHQ.GetPowerProduced() && !RoomState.HasShieldedPowerCoil())
	{
		return 'NoPower';
	}
	if (Template.CalculateStaffingRequirementFn != none)
	{
		Template.CalculateStaffingRequirementFn(Template, ScienceReq, EngineeringReq);
		if (XComHQ.GetEngineeringScore(true) < EngineeringReq || XComHQ.GetScienceScore(true) < ScienceReq)
		{
			return 'NoStaff';
		}
	}
	XComHQ.AddFacilityProject(RoomState.GetReference(), Template);
	return '';
}

/// UIInventory_BuildItems.ManufactureItem, without the screen: Engineering is the facility
/// called Storage.
static function name BuildItem(name TemplateName)
{
	local X2ItemTemplateManager ItemMgr;
	local X2ItemTemplate Template;
	local array<X2ItemTemplate> Buildable;
	local XComGameState NewGameState;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_Item ItemState;
	local XComGameState_FacilityXCom FacilityState;
	local XComGameState_HeadquartersProjectBuildItem ItemProject;
	local float EngBonus;

	ItemMgr = class'X2ItemTemplateManager'.static.GetItemTemplateManager();
	Template = ItemMgr.FindItemTemplate(TemplateName);
	if (Template == none)
	{
		return 'Unknown';
	}
	Buildable = ItemMgr.GetBuildableItemTemplates();
	if (Buildable.Find(Template) == INDEX_NONE)
	{
		return 'NotAvailable';
	}
	XComHQ = GetXComHQ();
	EngBonus = class'UIUtilities_Strategy'.static.GetEngineeringDiscount(Template.Requirements.RequiredEngineeringScore);
	if (!XComHQ.MeetsRequirmentsAndCanAffordCost(Template.Requirements, Template.Cost, XComHQ.ItemBuildCostScalars, EngBonus, Template.AlternateRequirements))
	{
		return 'CannotAfford';
	}
	FacilityState = XComHQ.GetFacilityByName('Storage');
	if (Template.GetPointsToComplete() > 0 && FacilityState == none)
	{
		return 'NotAvailable';
	}

	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Adding Item Project");
	ItemState = Template.CreateInstanceFromTemplate(NewGameState);
	XComHQ = XComGameState_HeadquartersXCom(NewGameState.ModifyStateObject(class'XComGameState_HeadquartersXCom', XComHQ.ObjectID));
	XComHQ.PayStrategyCost(NewGameState, Template.Cost, XComHQ.ItemBuildCostScalars, EngBonus);
	if (Template.GetPointsToComplete() > 0)
	{
		FacilityState = XComGameState_FacilityXCom(NewGameState.ModifyStateObject(class'XComGameState_FacilityXCom', FacilityState.ObjectID));
		ItemProject = XComGameState_HeadquartersProjectBuildItem(NewGameState.CreateNewStateObject(class'XComGameState_HeadquartersProjectBuildItem'));
		ItemProject.SetProjectFocus(ItemState.GetReference(), NewGameState, FacilityState.GetReference());
		ItemProject.SavedDiscountPercent = EngBonus;
		XComHQ.Projects.AddItem(ItemProject.GetReference());
		FacilityState.BuildQueue.AddItem(ItemProject.GetReference());
	}
	else
	{
		ItemState.OnItemBuilt(NewGameState);
		XComHQ.PutItemInInventory(NewGameState, ItemState);
		`XEVENTMGR.TriggerEvent('ItemConstructionCompleted', ItemState, ItemState, NewGameState);
	}
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	GetXComHQ().HandlePowerOrStaffingChange();
	class'X2StrategyGameRulesetDataStructures'.static.ForceUpdateObjectivesUI();
	return '';
}

/// UIChooseProject.OnTechTableOption and StartNewProvingGroundProject, without the screen.
static function name StartProvingGround(int TechID)
{
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_Tech TechState;
	local X2TechTemplate Template;
	local XComGameState NewGameState;
	local XComGameState_FacilityXCom FacilityState;
	local XComGameState_HeadquartersProjectProvingGround Project;
	local StateObjectReference TechRef;
	local array<StateObjectReference> Available;

	TechState = XComGameState_Tech(`XCOMHISTORY.GetGameStateForObjectID(TechID));
	if (TechState == none || TechState.GetMyTemplate() == none)
	{
		return 'Unknown';
	}
	Template = TechState.GetMyTemplate();
	TechRef = TechState.GetReference();
	XComHQ = GetXComHQ();
	FacilityState = XComHQ.GetFacilityByName('ProvingGround');
	Available = XComHQ.GetAvailableProvingGroundProjects();
	if (FacilityState == none || Available.Find('ObjectID', TechID) == INDEX_NONE)
	{
		return 'NotAvailable';
	}
	if (!XComHQ.HasPausedProject(TechRef) && !XComHQ.MeetsRequirmentsAndCanAffordCost(Template.Requirements, Template.Cost,
		XComHQ.ProvingGroundCostScalars, XComHQ.ProvingGroundPercentDiscount, Template.AlternateRequirements))
	{
		return 'CannotAfford';
	}

	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Adding Proving Ground Project");
	XComHQ = XComGameState_HeadquartersXCom(NewGameState.ModifyStateObject(class'XComGameState_HeadquartersXCom', XComHQ.ObjectID));
	FacilityState = XComGameState_FacilityXCom(NewGameState.ModifyStateObject(class'XComGameState_FacilityXCom', FacilityState.ObjectID));
	Project = XComGameState_HeadquartersProjectProvingGround(NewGameState.CreateNewStateObject(class'XComGameState_HeadquartersProjectProvingGround'));
	Project.SetProjectFocus(TechRef, NewGameState, FacilityState.GetReference());
	Project.SavedDiscountPercent = XComHQ.ProvingGroundPercentDiscount;
	XComHQ.Projects.AddItem(Project.GetReference());
	XComHQ.PayStrategyCost(NewGameState, Template.Cost, XComHQ.ProvingGroundCostScalars, XComHQ.ProvingGroundPercentDiscount);
	FacilityState.BuildQueue.AddItem(Project.GetReference());
	if (!TechState.IsInstant())
	{
		`XEVENTMGR.TriggerEvent('ChooseProvingGroundProject', , , NewGameState);
	}
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	if (Project.bInstant)
	{
		Project.OnProjectCompleted();
	}
	GetXComHQ().HandlePowerOrStaffingChange();
	class'X2StrategyGameRulesetDataStructures'.static.ForceUpdateObjectivesUI();
	return '';
}

/// UIBlackMarket_Buy: the reward must still be for sale and affordable here.
static function name BuyFromBlackMarket(int RewardID)
{
	local XComGameState_BlackMarket Market;
	local StateObjectReference RewardRef;
	local int Index;

	Market = XComGameState_BlackMarket(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_BlackMarket', true));
	if (Market == none)
	{
		return 'NotAvailable';
	}
	RewardRef.ObjectID = RewardID;
	Index = Market.ForSaleItems.Find('RewardRef', RewardRef);
	if (Index == INDEX_NONE)
	{
		return 'NotAvailable';
	}
	if (!GetXComHQ().CanAffordCommodity(Market.ForSaleItems[Index]))
	{
		return 'CannotAfford';
	}
	Market.BuyBlackMarketItem(RewardRef);
	return '';
}

/// UIBlackMarket_Sell: the prices first, as the screen sets them when it opens (UpdateBuyPrices),
/// then each item still in storage here, up to the count sold, at the Black Market's price.
static function name SellToBlackMarket(const out CoopRequest Request)
{
	local XComGameStateHistory History;
	local XComGameState_BlackMarket Market;
	local XComGameState_Item Item;
	local XComGameState NewGameState;
	local array<string> Parts;
	local int i, PriceIndex, Count, Sold;

	History = `XCOMHISTORY;
	Market = XComGameState_BlackMarket(History.GetSingleGameStateObjectForClass(class'XComGameState_BlackMarket', true));
	if (Market == none)
	{
		return 'NotAvailable';
	}
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Update Black Market Price List");
	Market = XComGameState_BlackMarket(NewGameState.ModifyStateObject(class'XComGameState_BlackMarket', Market.ObjectID));
	if (Market.UpdateBuyPrices())
	{
		`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	}
	else
	{
		NewGameState.PurgeGameStateForObjectID(Market.ObjectID);
		History.CleanupPendingGameState(NewGameState);
	}
	Market = XComGameState_BlackMarket(History.GetGameStateForObjectID(Market.ObjectID));

	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Trading Post Exchange");
	Market = XComGameState_BlackMarket(NewGameState.ModifyStateObject(class'XComGameState_BlackMarket', Market.ObjectID));
	for (i = 0; i < Request.Values.Length; i++)
	{
		Parts = SplitString(Request.Values[i], ":");
		if (Parts.Length < 2)
		{
			continue;
		}
		Item = XComGameState_Item(History.GetGameStateForObjectID(int(Parts[0])));
		Count = int(Parts[1]);
		if (Item == none || Count <= 0 || GetXComHQ().Inventory.Find('ObjectID', Item.ObjectID) == INDEX_NONE)
		{
			continue;
		}
		Count = Min(Count, Item.Quantity);
		PriceIndex = Market.BuyPrices.Find('ItemRef', Item.GetReference());
		if (Count <= 0 || PriceIndex == INDEX_NONE)
		{
			continue;
		}
		class'X2StrategyGameRulesetDataStructures'.static.TradingPostTransaction(NewGameState, Market, Item, Market.BuyPrices[PriceIndex].Price, Count);
		Sold++;
	}
	if (Sold == 0)
	{
		History.CleanupPendingGameState(NewGameState);
		return 'NotAvailable';
	}
	`XEVENTMGR.TriggerEvent('BlackMarketGoodsSold', , , NewGameState);
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// UIResistanceGoods.OnPurchaseClicked: still offered here, and affordable.
static function name BuyResistanceGood(int RewardID)
{
	local XComGameState_HeadquartersResistance ResHQ;
	local StateObjectReference RewardRef;
	local int Index;

	ResHQ = XComGameState_HeadquartersResistance(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_HeadquartersResistance'));
	RewardRef.ObjectID = RewardID;
	Index = ResHQ != none ? ResHQ.ResistanceGoods.Find('RewardRef', RewardRef) : INDEX_NONE;
	if (Index == INDEX_NONE)
	{
		return 'NotAvailable';
	}
	if (!GetXComHQ().CanAffordCommodity(ResHQ.ResistanceGoods[Index]))
	{
		return 'CannotAfford';
	}
	ResHQ.BuyResistanceGood(RewardRef);
	return '';
}

/// UIFacility_ProvingGround.OnCancelProjectPopupCallback: out of the queue, paid back.
static function name CancelProvingGround(int ProjectID)
{
	local XComGameState NewGameState;
	local StateObjectReference ProjectRef;

	if (XComGameState_HeadquartersProjectProvingGround(`XCOMHISTORY.GetGameStateForObjectID(ProjectID)) == none
		|| GetXComHQ().Projects.Find('ObjectID', ProjectID) == INDEX_NONE)
	{
		// Done or cancelled here already.
		return '';
	}
	ProjectRef.ObjectID = ProjectID;
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Edit Build Queue: Remove Proving Ground Project");
	class'XComGameStateContext_HeadquartersOrder'.static.CancelProvingGroundProject(NewGameState, ProjectRef);
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	GetXComHQ().HandlePowerOrStaffingChange();
	class'X2StrategyGameRulesetDataStructures'.static.ForceUpdateObjectivesUI();
	return '';
}

/// UIFacility_ProvingGround's up and down buttons: the queue in the client's order, if it holds
/// the same projects here.
static function name MoveBuildQueue(const out CoopRequest Request)
{
	local XComGameState_FacilityXCom Facility;
	local XComGameState NewGameState;
	local array<StateObjectReference> NewQueue;
	local StateObjectReference ProjectRef;
	local int i;

	Facility = XComGameState_FacilityXCom(`XCOMHISTORY.GetGameStateForObjectID(Request.ObjectID));
	if (Facility == none || Facility.BuildQueue.Length != Request.Values.Length)
	{
		return 'NotAvailable';
	}
	for (i = 0; i < Request.Values.Length; i++)
	{
		ProjectRef.ObjectID = int(Request.Values[i]);
		if (Facility.BuildQueue.Find('ObjectID', ProjectRef.ObjectID) == INDEX_NONE)
		{
			return 'NotAvailable';
		}
		NewQueue.AddItem(ProjectRef);
	}
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Edit Build Queue: Move Item Up");
	Facility = XComGameState_FacilityXCom(NewGameState.ModifyStateObject(class'XComGameState_FacilityXCom', Facility.ObjectID));
	Facility.BuildQueue = NewQueue;
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	GetXComHQ().HandlePowerOrStaffingChange();
	return '';
}

/// XComGameState_StaffSlot.AssignStaffToSlot, with the checks of the staff list: the unit
/// leaves its old slot first, then fills this one. The fill goes into a game state of our own,
/// so the host gets no "slot filled" popup for what the client did (the client's game showed
/// it to the one who did it). What changed here in the meantime wins.
static function name FillStaffSlot(const out CoopRequest Request)
{
	local XComGameStateHistory History;
	local XComGameState_StaffSlot SlotState, OldSlot, GhostOwnerSlot;
	local XComGameState_Unit UnitState;
	local StaffUnitInfo UnitInfo;
	local XComGameState NewGameState;
	local int Assigned;

	History = `XCOMHISTORY;
	SlotState = XComGameState_StaffSlot(History.GetGameStateForObjectID(Request.ObjectID));
	UnitState = XComGameState_Unit(History.GetGameStateForObjectID(Request.UnitID));
	if (SlotState == none || UnitState == none)
	{
		return 'Unknown';
	}
	Assigned = SlotState.GetAssignedStaffRef().ObjectID;
	if (Assigned == Request.UnitID)
	{
		return '';
	}
	if (Assigned != 0 && Assigned != Request.OldID)
	{
		return 'SlotTaken';
	}
	if (SlotState.IsLocked())
	{
		return 'NotAvailable';
	}
	// A Workshop slot can only take someone else once its GREMLINs are back.
	if (SlotState.MaxAdjacentGhostStaff > 0 && !SlotState.CanBeEmptied())
	{
		return 'CannotMove';
	}
	UnitInfo.UnitRef = UnitState.GetReference();
	UnitInfo.PairUnitRef.ObjectID = Request.PairUnitID;
	UnitInfo.bGhostUnit = Request.bGhost;
	if (Request.bGhost)
	{
		// A free GREMLIN of this engineer (the staff list offers one per free GREMLIN).
		GhostOwnerSlot = UnitState.GetStaffSlot();
		if (GhostOwnerSlot == none || !GhostOwnerSlot.GetMyTemplate().CreatesGhosts || GhostOwnerSlot.AvailableGhostStaff <= 0)
		{
			return 'NoStaff';
		}
	}
	// The slot's own check: the right kind of unit, and one that may leave where it is.
	if (!SlotState.ValidUnitForSlot(UnitInfo))
	{
		return 'CannotMove';
	}
	if (!Request.bGhost && UnitState.StaffingSlot.ObjectID != 0)
	{
		OldSlot = XComGameState_StaffSlot(History.GetGameStateForObjectID(UnitState.StaffingSlot.ObjectID));
		if (OldSlot != none)
		{
			if (!OldSlot.CanBeEmptied())
			{
				return 'CannotMove';
			}
			OldSlot.EmptySlot();
		}
	}
	SlotState = XComGameState_StaffSlot(History.GetGameStateForObjectID(Request.ObjectID));
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Fill Staff Slot");
	SlotState.FillSlot(UnitInfo, NewGameState);
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	SlotState.UpdateXComHQ();

	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Trigger Event On Staff Select");
	`XEVENTMGR.TriggerEvent('OnStaffSelected', , , NewGameState);
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// XComGameState_StaffSlot.EmptySlot. Only when the unit the client took out is still there.
/// Slots whose unit works on a project (training) stop it in their own way; those come later.
static function name EmptyStaffSlot(int SlotID, int UnitID)
{
	local XComGameState_StaffSlot SlotState;

	SlotState = XComGameState_StaffSlot(`XCOMHISTORY.GetGameStateForObjectID(SlotID));
	if (SlotState == none)
	{
		return 'Unknown';
	}
	if (!SlotState.IsSlotFilled())
	{
		return '';
	}
	if (SlotState.GetAssignedStaffRef().ObjectID != UnitID)
	{
		return 'SlotTaken';
	}
	if (!SlotState.CanBeEmptied())
	{
		return 'CannotMove';
	}
	SlotState.EmptySlot();
	return '';
}

/// XComGameState_HeadquartersRoom.StartClearRoom, with the check of the Avenger overview
/// (UIFacilityGrid_FacilityOverlay): rubble or another special feature that blocks building,
/// in a room that is not locked. Without the popups it shows (the client saw them).
static function name ClearRoom(int RoomID)
{
	local XComGameState_HeadquartersRoom RoomState, NewRoomState;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_HeadquartersProjectClearRoom ClearProject;
	local XComGameState NewGameState;

	RoomState = XComGameState_HeadquartersRoom(`XCOMHISTORY.GetGameStateForObjectID(RoomID));
	if (RoomState == none)
	{
		return 'Unknown';
	}
	if (RoomState.ClearingRoom || RoomState.GetClearRoomProject() != none)
	{
		// Being cleared already: what the client wanted.
		return '';
	}
	if (!RoomState.HasSpecialFeature() || !RoomState.ConstructionBlocked || RoomState.Locked)
	{
		return 'NotAvailable';
	}
	XComHQ = GetXComHQ();
	if (XComHQ.bInstantSingleExcavation)
	{
		NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Instant Room Clear");
		XComHQ = XComGameState_HeadquartersXCom(NewGameState.ModifyStateObject(class'XComGameState_HeadquartersXCom', XComHQ.ObjectID));
		XComHQ.bInstantSingleExcavation = false;
		class'XComGameStateContext_HeadquartersOrder'.static.ClearRoomShared(NewGameState, RoomState, XComHQ);
		`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
		// The loot the clearing found.
		class'XComGameStateContext_StrategyGameRule'.static.AddLootToInventory();
	}
	else
	{
		NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Start Clearing Room");
		NewRoomState = XComGameState_HeadquartersRoom(NewGameState.ModifyStateObject(class'XComGameState_HeadquartersRoom', RoomState.ObjectID));
		NewRoomState.ClearingRoom = true;
		NewRoomState.UpdateRoomMap = true;
		ClearProject = XComGameState_HeadquartersProjectClearRoom(NewGameState.CreateNewStateObject(class'XComGameState_HeadquartersProjectClearRoom'));
		ClearProject.SetProjectFocus(RoomState.GetReference(), NewGameState, RoomState.GetReference());
		NewRoomState.ClearRoomProject = ClearProject.GetReference();
		XComHQ = XComGameState_HeadquartersXCom(NewGameState.ModifyStateObject(class'XComGameState_HeadquartersXCom', XComHQ.ObjectID));
		XComHQ.Projects.AddItem(ClearProject.GetReference());
		`XEVENTMGR.TriggerEvent('ExcavationStarted', ClearProject, ClearProject, NewGameState);
		`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
		GetXComHQ().HandlePowerOrStaffingChange();
	}
	ShowRoomChanges();
	return '';
}

/// UIChooseUpgrade.StartUpgradeFacility, with its checks (buildable for this facility, power,
/// requirements and cost with a pending discount). Without the facility's narrative line.
static function name UpgradeFacility(int FacilityID, name UpgradeName)
{
	local X2FacilityUpgradeTemplate Template;
	local XComGameState_FacilityXCom FacilityState;
	local XComGameState_FacilityUpgrade UpgradeState;
	local XComGameState_HeadquartersXCom XComHQ;
	local array<X2FacilityUpgradeTemplate> Buildable;
	local XComGameState NewGameState;
	local int Discount;

	Template = X2FacilityUpgradeTemplate(class'X2StrategyElementTemplateManager'.static.GetStrategyElementTemplateManager().FindStrategyElementTemplate(UpgradeName));
	FacilityState = XComGameState_FacilityXCom(`XCOMHISTORY.GetGameStateForObjectID(FacilityID));
	if (Template == none || FacilityState == none)
	{
		return 'Unknown';
	}
	if (FacilityState.HasUpgrade(UpgradeName))
	{
		return '';
	}
	Buildable = FacilityState.GetBuildableUpgrades();
	if (Buildable.Find(Template) == INDEX_NONE)
	{
		return 'NotAvailable';
	}
	XComHQ = GetXComHQ();
	if (Template.iPower < 0 && !FacilityState.GetRoom().HasShieldedPowerCoil()
		&& XComHQ.GetPowerConsumed() - Template.iPower > XComHQ.GetPowerProduced())
	{
		return 'NoPower';
	}
	Discount = XComHQ.GetPendingFacilityDiscountPercent(UpgradeName);
	if (!XComHQ.MeetsRequirmentsAndCanAffordCost(Template.Requirements, Template.Cost, XComHQ.FacilityUpgradeCostScalars, Discount))
	{
		return 'CannotAfford';
	}

	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Start Facility Upgrade");
	UpgradeState = Template.CreateInstanceFromTemplate(NewGameState);
	XComHQ = XComGameState_HeadquartersXCom(NewGameState.ModifyStateObject(class'XComGameState_HeadquartersXCom', XComHQ.ObjectID));
	XComHQ.RemovePendingFacilityDiscountPercent(UpgradeName);
	XComHQ.PayStrategyCost(NewGameState, Template.Cost, XComHQ.FacilityUpgradeCostScalars, Discount);
	FacilityState = XComGameState_FacilityXCom(NewGameState.ModifyStateObject(class'XComGameState_FacilityXCom', FacilityState.ObjectID));
	FacilityState.Upgrades.AddItem(UpgradeState.GetReference());
	UpgradeState.Facility = FacilityState.GetReference();
	UpgradeState.OnUpgradeAdded(NewGameState, FacilityState);
	`XEVENTMGR.TriggerEvent('UpgradeCompleted', UpgradeState, FacilityState, NewGameState);
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	class'X2StrategyGameRulesetDataStructures'.static.CheckForPowerStateChange();

	XComHQ = GetXComHQ();
	if (XComHQ.PowerState == ePowerState_Red && FacilityState.GetPowerOutput() < 0)
	{
		NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Trigger Event: Warning No Power");
		`XEVENTMGR.TriggerEvent('WarningNoPower', , , NewGameState);
		`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	}
	ShowRoomChanges();
	return '';
}

/// UIOfficerTrainingSchool.OnUnlockOption: an unlock one of the rooms here offers.
/// XComHQ.AddSoldierUnlockTemplate checks the requirements and the cost, and pays.
static function name BuySoldierUnlock(name UnlockName)
{
	local X2SoldierUnlockTemplate Template;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_FacilityXCom FacilityState;
	local XComGameState NewGameState;
	local StateObjectReference FacilityRef;
	local bool bOffered;

	Template = X2SoldierUnlockTemplate(class'X2StrategyElementTemplateManager'.static.GetStrategyElementTemplateManager().FindStrategyElementTemplate(UnlockName));
	if (Template == none)
	{
		return 'Unknown';
	}
	XComHQ = GetXComHQ();
	if (XComHQ.HasSoldierUnlockTemplate(UnlockName))
	{
		return '';
	}
	foreach XComHQ.Facilities(FacilityRef)
	{
		FacilityState = XComGameState_FacilityXCom(`XCOMHISTORY.GetGameStateForObjectID(FacilityRef.ObjectID));
		if (FacilityState != none && FacilityState.GetMyTemplate().SoldierUnlockTemplates.Find(UnlockName) != INDEX_NONE)
		{
			bOffered = true;
		}
	}
	if (!bOffered)
	{
		return 'NotAvailable';
	}
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState(GTS_UNLOCK_CHANGE @ Template.DisplayName);
	if (!XComHQ.AddSoldierUnlockTemplate(NewGameState, Template))
	{
		`XCOMHISTORY.CleanupPendingGameState(NewGameState);
		return 'CannotAfford';
	}
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// UIChooseClass.OnClassSelected: a GTS slot takes the rookie, which starts the training, and
/// the project gets the class. Another free GTS slot will do if the client's is taken.
static function name TrainRookie(const out CoopRequest Request)
{
	local XComGameStateHistory History;
	local XComGameState_FacilityXCom FacilityState;
	local XComGameState_StaffSlot SlotState;
	local XComGameState_Unit UnitState;
	local XComGameState_HeadquartersProjectTrainRookie Project;
	local X2SoldierClassTemplate ClassTemplate;
	local StaffUnitInfo UnitInfo;
	local XComGameState NewGameState;

	History = `XCOMHISTORY;
	UnitState = XComGameState_Unit(History.GetGameStateForObjectID(Request.UnitID));
	ClassTemplate = class'X2SoldierClassTemplateManager'.static.GetSoldierClassTemplateManager().FindSoldierClassTemplate(Request.TemplateName);
	if (UnitState == none || ClassTemplate == none || ClassTemplate.bMultiplayerOnly)
	{
		return 'Unknown';
	}
	FacilityState = GetXComHQ().GetFacilityByName('OfficerTrainingSchool');
	if (FacilityState == none)
	{
		return 'NotAvailable';
	}
	SlotState = XComGameState_StaffSlot(History.GetGameStateForObjectID(Request.ObjectID));
	if (SlotState == none || SlotState.IsSlotFilled() || SlotState.GetMyTemplateName() != 'OTSStaffSlot')
	{
		SlotState = FacilityState.GetEmptyStaffSlotByTemplate('OTSStaffSlot');
	}
	if (SlotState == none)
	{
		return 'SlotTaken';
	}
	UnitInfo.UnitRef = UnitState.GetReference();
	if (!SlotState.ValidUnitForSlot(UnitInfo))
	{
		return 'CannotMove';
	}
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Staffing Train Rookie Slot");
	SlotState.FillSlot(UnitInfo, NewGameState);
	foreach NewGameState.IterateByClassType(class'XComGameState_HeadquartersProjectTrainRookie', Project)
	{
		Project.NewClassName = Request.TemplateName;
		break;
	}
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// UIChoosePsiAbility.OnAbilitySelected: a psi operative in the Psi Lab trains an ability; a
/// paused training in the same ability goes on where it stopped.
static function name TrainPsiAbility(const out CoopRequest Request)
{
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_Unit UnitState;
	local XComGameState_StaffSlot SlotState;
	local XComGameState_HeadquartersProjectPsiTraining Project;
	local SoldierAbilityInfo AbilityInfo;
	local XComGameState NewGameState;

	UnitState = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(Request.UnitID));
	if (UnitState == none)
	{
		return 'Unknown';
	}
	SlotState = UnitState.GetStaffSlot();
	if (SlotState == none || SlotState.GetFacility() == none || SlotState.GetFacility().GetMyTemplateName() != 'PsiChamber')
	{
		return 'NotAvailable';
	}
	if (UnitState.GetAbilityName(Request.Index, Request.Index2) == '')
	{
		return 'Unknown';
	}
	XComHQ = GetXComHQ();
	Project = XComHQ.GetPsiTrainingProject(UnitState.GetReference());
	if (Project != none && !Project.bForcePaused && Project.iAbilityRank == Request.Index && Project.iAbilityBranch == Request.Index2)
	{
		return '';
	}
	AbilityInfo.iRank = Request.Index;
	AbilityInfo.iBranch = Request.Index2;
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Staffing Train Psi Operative Slot");
	Project = XComHQ.GetPausedPsiAbilityTrainingProject(UnitState.GetReference(), AbilityInfo);
	if (Project != none)
	{
		Project = XComGameState_HeadquartersProjectPsiTraining(NewGameState.ModifyStateObject(Project.Class, Project.ObjectID));
		Project.bForcePaused = false;
	}
	else
	{
		Project = XComGameState_HeadquartersProjectPsiTraining(NewGameState.CreateNewStateObject(class'XComGameState_HeadquartersProjectPsiTraining'));
		// Set before the focus, so the project's hours are worked out right.
		Project.iAbilityRank = Request.Index;
		Project.iAbilityBranch = Request.Index2;
		Project.SetProjectFocus(UnitState.GetReference(), NewGameState, SlotState.Facility);
		XComHQ = XComGameState_HeadquartersXCom(NewGameState.ModifyStateObject(class'XComGameState_HeadquartersXCom', XComHQ.ObjectID));
		XComHQ.Projects.AddItem(Project.GetReference());
	}
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// UICovertActionCostSlot.HandleClick and ClearSlot. The cost is paid when the action starts.
static function name SetCovertActionCost(int ActionID, int CostIndex, bool bPurchased)
{
	local XComGameState_CovertAction Action;
	local XComGameState NewGameState;

	Action = XComGameState_CovertAction(`XCOMHISTORY.GetGameStateForObjectID(ActionID));
	if (Action == none || CostIndex < 0 || CostIndex >= Action.CostSlots.Length)
	{
		return 'Unknown';
	}
	if (Action.bStarted || Action.bCompleted)
	{
		return 'Busy';
	}
	if (Action.CostSlots[CostIndex].bPurchased == bPurchased)
	{
		return '';
	}
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Clear Cost in Covert Action");
	Action = XComGameState_CovertAction(NewGameState.ModifyStateObject(class'XComGameState_CovertAction', ActionID));
	Action.CostSlots[CostIndex].bPurchased = bPurchased;
	Action.UpdateNegatedRisks(NewGameState);
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// UICovertActions.ClearSlots: the client left the screen without starting the action.
/// Not while the host has the covert actions open itself: the host's screen does the same
/// when it closes, and what the host put there stays until then.
static function name ClearCovertAction(int ActionID)
{
	local XComGameState_CovertAction Action;
	local XComGameState NewGameState;

	Action = XComGameState_CovertAction(`XCOMHISTORY.GetGameStateForObjectID(ActionID));
	if (Action == none)
	{
		return 'Unknown';
	}
	if (Action.bStarted)
	{
		return '';
	}
	if (`HQPRES != none && `HQPRES.ScreenStack != none && `HQPRES.ScreenStack.GetFirstInstanceOf(class'UICovertActions') != none)
	{
		return '';
	}
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Clear Covert Action Staff Slots");
	Action = XComGameState_CovertAction(NewGameState.ModifyStateObject(class'XComGameState_CovertAction', ActionID));
	Action.EmptyAllStaffSlots(NewGameState);
	Action.ResetAllCostSlots(NewGameState);
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// XComGameState_CovertAction.StartAction, after the checks of the covert actions screen: one
/// action at a time, the required soldiers in place, and enough to pay for it.
static function name LaunchCovertAction(int ActionID)
{
	local XComGameState_CovertAction Action;

	Action = XComGameState_CovertAction(`XCOMHISTORY.GetGameStateForObjectID(ActionID));
	if (Action == none)
	{
		return 'Unknown';
	}
	if (Action.bStarted)
	{
		return '';
	}
	if (class'XComGameState_HeadquartersResistance'.static.IsCovertActionInProgress())
	{
		return 'Busy';
	}
	if (!Action.CanBeginAction())
	{
		return 'NotAvailable';
	}
	if (HostConfirmsCovertAction())
	{
		// The host's own launch would start it a second time when its player says yes.
		return 'HostBusy';
	}
	Action.StartAction();
	CloseHostCovertActions();
	return '';
}

/// Host: its player has the game's question "launch this covert action?" open (UIAlert,
/// eAlert_ConfirmCovertAction).
static function bool HostConfirmsCovertAction()
{
	local XComHQPresentationLayer HQPres;
	local UIScreen Screen;

	HQPres = `HQPRES;
	if (HQPres == none || HQPres.ScreenStack == none)
	{
		return false;
	}
	foreach HQPres.ScreenStack.Screens(Screen)
	{
		if (UIAlert(Screen) != none && UIAlert(Screen).eAlertName == 'eAlert_ConfirmCovertAction')
		{
			return true;
		}
	}
	return false;
}

/// Host: the client launched a covert action. The host's covert actions screen closes, as the game's own
/// launch closes it (XComHQPresentationLayer.ConfirmCovertActionCB): on 06.12.2026 the host's player was
/// left on the screen after the client had started the action.
static function CloseHostCovertActions()
{
	local XComHQPresentationLayer HQPres;
	local UICovertActions Screen;
	local UIFacility_CovertActions FacilityScreen;

	HQPres = `HQPRES;
	if (HQPres == none || HQPres.ScreenStack == none)
	{
		return;
	}
	Screen = UICovertActions(HQPres.ScreenStack.GetFirstInstanceOf(class'UICovertActions'));
	if (Screen == none)
	{
		return;
	}
	`log("XComCoop: the client launched the covert action; our covert actions screen closes",, 'XComCoop');
	Screen.CloseScreen();
	FacilityScreen = UIFacility_CovertActions(HQPres.ScreenStack.GetLastInstanceOf(class'UIFacility_CovertActions'));
	if (FacilityScreen != none)
	{
		FacilityScreen.bInstantInterp = true;
		FacilityScreen.HQCamLookAtThisRoom();
	}
	else if (HQPres.ScreenStack.IsInStack(class'UIStrategyMap'))
	{
		HQPres.CAMRestoreSavedLocation(0.0);
	}
}

/// UISoldierBondConfirmScreen.ConfirmClicked. A first bond is set at once (no slot); a higher
/// one fills a Training Center slot with both soldiers, which starts the project. The game's
/// own check (CanHaveBondAtLevel): enough cohesion, one level up, and no other bondmate.
static function name BondSoldiers(const out CoopRequest Request)
{
	local XComGameStateHistory History;
	local XComGameState_Unit UnitA, UnitB;
	local XComGameState_StaffSlot SlotState;
	local StaffUnitInfo UnitInfo;
	local SoldierBond BondData;
	local StateObjectReference MateRef;
	local XComGameState NewGameState;

	History = `XCOMHISTORY;
	UnitA = XComGameState_Unit(History.GetGameStateForObjectID(Request.UnitID));
	UnitB = XComGameState_Unit(History.GetGameStateForObjectID(Request.PairUnitID));
	if (UnitA == none || UnitB == none)
	{
		return 'Unknown';
	}
	if (Request.ObjectID == 0)
	{
		if (UnitA.HasSoldierBond(MateRef) && MateRef.ObjectID == UnitB.ObjectID)
		{
			return '';
		}
		if (!class'X2StrategyGameRulesetDataStructures'.static.CanHaveBondAtLevel(UnitA, UnitB, 1))
		{
			return 'NotAvailable';
		}
		NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Confirm Soldier Bond Project");
		UnitA = XComGameState_Unit(NewGameState.ModifyStateObject(class'XComGameState_Unit', UnitA.ObjectID));
		UnitB = XComGameState_Unit(NewGameState.ModifyStateObject(class'XComGameState_Unit', UnitB.ObjectID));
		class'X2StrategyGameRulesetDataStructures'.static.SetBondLevel(UnitA, UnitB, 1);
		class'X2StrategyGameRulesetDataStructures'.static.ResetNotBondedSoldierCohesion(NewGameState, UnitA, UnitB);
		`XEVENTMGR.TriggerEvent('BondCreated', UnitA, UnitB, NewGameState);
		`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
		return '';
	}
	SlotState = XComGameState_StaffSlot(History.GetGameStateForObjectID(Request.ObjectID));
	if (SlotState == none)
	{
		return 'Unknown';
	}
	if (SlotState.IsSlotFilled())
	{
		return (SlotState.GetAssignedStaffRef().ObjectID == UnitA.ObjectID) ? '' : 'SlotTaken';
	}
	UnitA.GetBondData(UnitB.GetReference(), BondData);
	if (!class'X2StrategyGameRulesetDataStructures'.static.CanHaveBondAtLevel(UnitA, UnitB, BondData.BondLevel + 1))
	{
		return 'NotAvailable';
	}
	UnitInfo.UnitRef = UnitA.GetReference();
	UnitInfo.PairUnitRef = UnitB.GetReference();
	if (!SlotState.ValidUnitForSlot(UnitInfo))
	{
		return 'CannotMove';
	}
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Confirm Soldier Bond Project");
	NewGameState.ModifyStateObject(class'XComGameState_Unit', UnitA.ObjectID);
	NewGameState.ModifyStateObject(class'XComGameState_Unit', UnitB.ObjectID);
	SlotState.FillSlot(UnitInfo, NewGameState);
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// XComGameState_StaffSlot.EmptySlotStopProject, as the facility screens call it when the
/// player takes a soldier out: the slot's template stops the project its own way (GTS, Psi
/// Lab, Training Center, Infirmary, bonds). Only when that soldier is still there.
static function name StopTraining(int SlotID, int UnitID)
{
	local XComGameState_StaffSlot SlotState;

	SlotState = XComGameState_StaffSlot(`XCOMHISTORY.GetGameStateForObjectID(SlotID));
	if (SlotState == none)
	{
		return 'Unknown';
	}
	if (!SlotState.IsSlotFilled())
	{
		return '';
	}
	if (SlotState.GetAssignedStaffRef().ObjectID != UnitID)
	{
		return 'SlotTaken';
	}
	if (SlotState.GetMyTemplate().EmptyStopProjectFn != none)
	{
		SlotState.EmptySlotStopProject();
	}
	else
	{
		SlotState.EmptySlot();
	}
	return '';
}

/// XComHQ.CancelFacilityProject, CancelClearRoomProject and CancelUpgradeFacilityProject, as
/// the Avenger overview calls them: they pay back and issue the cancel order. A project that
/// is gone already (finished, or cancelled here) is what the client wanted.
static function name CancelProject(int ProjectID, int OrderType)
{
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_HeadquartersProject Project;

	XComHQ = GetXComHQ();
	Project = XComGameState_HeadquartersProject(`XCOMHISTORY.GetGameStateForObjectID(ProjectID));
	if (Project == none || XComHQ.Projects.Find('ObjectID', ProjectID) == INDEX_NONE)
	{
		return '';
	}
	if (OrderType == eHeadquartersOrderType_CancelFacilityConstruction && XComGameState_HeadquartersProjectBuildFacility(Project) != none)
	{
		XComHQ.CancelFacilityProject(XComGameState_HeadquartersProjectBuildFacility(Project));
	}
	else if (OrderType == eHeadquartersOrderType_CancelClearRoom && XComGameState_HeadquartersProjectClearRoom(Project) != none)
	{
		XComHQ.CancelClearRoomProject(XComGameState_HeadquartersProjectClearRoom(Project));
	}
	else if (OrderType == eHeadquartersOrderType_CancelUpgradeFacility && XComGameState_HeadquartersProjectUpgradeFacility(Project) != none)
	{
		XComHQ.CancelUpgradeFacilityProject(XComGameState_HeadquartersProjectUpgradeFacility(Project));
	}
	else
	{
		return 'Unknown';
	}
	GetXComHQ().HandlePowerOrStaffingChange();
	return '';
}

/// UIStrategyPolicy.PlayCard and RemoveCardFromSlot, with its checks (IsAllowedToPlay): a
/// faction's own orders in its column, any order in a wild card slot, and an order in a slot
/// only goes when it can be removed. Only while the host has the Resistance Orders open at the
/// end of the month (UIAdventOperations opens them that way); the host's Continue puts all of
/// them into play, the client's too.
static function name ChangeCard(const out CoopRequest Request)
{
	local XComGameStateHistory History;
	local XComGameState_ResistanceFaction Faction;
	local XComGameState_HeadquartersResistance ResHQ;
	local XComGameState_StrategyCard CardState, CurrentCard;
	local array<XComGameState_StrategyCard> PlayableCards;
	local array<StateObjectReference> Slots;
	local XComGameState NewGameState;
	local int i;
	local bool bPlayable;

	if (!HostOrdersOpen())
	{
		return 'OrdersClosed';
	}
	History = `XCOMHISTORY;
	Faction = XComGameState_ResistanceFaction(History.GetGameStateForObjectID(Request.ObjectID));
	ResHQ = XComGameState_HeadquartersResistance(History.GetGameStateForObjectID(Request.ObjectID));
	if (Faction != none)
	{
		Slots = Faction.CardSlots;
	}
	else if (ResHQ != none)
	{
		Slots = ResHQ.WildCardSlots;
	}
	else
	{
		return 'Unknown';
	}
	if (Request.Index < 0 || Request.Index >= Slots.Length)
	{
		return 'NotAvailable';
	}
	if (Request.Kind == 'RemoveCard')
	{
		if (Slots[Request.Index].ObjectID == 0)
		{
			return '';
		}
		if (Slots[Request.Index].ObjectID != Request.CardID)
		{
			return 'SlotTaken';
		}
	}
	else
	{
		if (Slots[Request.Index].ObjectID == Request.CardID)
		{
			return '';
		}
		CardState = XComGameState_StrategyCard(History.GetGameStateForObjectID(Request.CardID));
		if (CardState == none)
		{
			return 'Unknown';
		}
		if (Faction != none && CardState.GetAssociatedFactionName() != Faction.GetMyTemplateName())
		{
			return 'NotAvailable';
		}
		PlayableCards = XComGameState_HeadquartersResistance(History.GetSingleGameStateObjectForClass(class'XComGameState_HeadquartersResistance')).GetAllPlayableCards();
		for (i = 0; i < PlayableCards.Length; i++)
		{
			if (PlayableCards[i].ObjectID == CardState.ObjectID)
			{
				bPlayable = true;
			}
		}
		if (!bPlayable)
		{
			return 'NotAvailable';
		}
		CurrentCard = XComGameState_StrategyCard(History.GetGameStateForObjectID(Slots[Request.Index].ObjectID));
		if (CurrentCard != none && !CurrentCard.CanBeRemoved(CardState.GetReference()))
		{
			return 'NotAvailable';
		}
	}
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState((Request.Kind == 'PlaceCard') ? "Place Card in Slot" : "Remove Card from Slot");
	if (Faction != none)
	{
		Faction = XComGameState_ResistanceFaction(NewGameState.ModifyStateObject(class'XComGameState_ResistanceFaction', Faction.ObjectID));
		if (Request.Kind == 'PlaceCard')
		{
			Faction.PlaceCardInSlot(CardState.GetReference(), Request.Index);
		}
		else
		{
			Faction.RemoveCardFromSlot(Request.Index);
		}
	}
	else
	{
		ResHQ = XComGameState_HeadquartersResistance(NewGameState.ModifyStateObject(class'XComGameState_HeadquartersResistance', ResHQ.ObjectID));
		if (Request.Kind == 'PlaceCard')
		{
			ResHQ.PlaceCardInSlot(CardState.GetReference(), Request.Index);
		}
		else
		{
			ResHQ.RemoveCardFromSlot(Request.Index);
		}
	}
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// UIAdventOperations.OnRevealClicked: a secret Dark Event, if there is enough to pay for it
/// (XComGameState_DarkEvent.RevealEvent pays).
static function name RevealDarkEvent(int DarkEventID)
{
	local XComGameState_DarkEvent DarkEvent;
	local array<StrategyCostScalar> CostScalars;
	local XComGameState NewGameState;

	DarkEvent = XComGameState_DarkEvent(`XCOMHISTORY.GetGameStateForObjectID(DarkEventID));
	if (DarkEvent == none)
	{
		return 'Unknown';
	}
	if (!DarkEvent.bSecretEvent)
	{
		return '';
	}
	CostScalars.Length = 0;
	if (!GetXComHQ().CanAffordAllStrategyCosts(DarkEvent.RevealCost, CostScalars))
	{
		return 'CannotAfford';
	}
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Reveal Dark Event");
	DarkEvent = XComGameState_DarkEvent(NewGameState.ModifyStateObject(class'XComGameState_DarkEvent', DarkEventID));
	DarkEvent.RevealEvent(NewGameState);
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

// --- Host: soldiers (phase 3, step 4) ------------------------------------------------------------

/// A soldier of the crew (not a recruit, not dead or captured), or none.
static function XComGameState_Unit CrewSoldier(int UnitID)
{
	local XComGameState_Unit Unit;

	Unit = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(UnitID));
	if (Unit == none || !Unit.IsSoldier() || GetXComHQ().Crew.Find('ObjectID', UnitID) == INDEX_NONE)
	{
		return none;
	}
	return Unit;
}

/// The item in storage a request means: the one the client named, if it is still in storage
/// here, or (for an item that never runs out) the first of that kind.
static function XComGameState_Item StoredItem(int ItemID, name TemplateName)
{
	local XComGameState_HeadquartersXCom XComHQ;

	XComHQ = GetXComHQ();
	if (ItemID != 0)
	{
		if (XComHQ.Inventory.Find('ObjectID', ItemID) == INDEX_NONE)
		{
			return none;
		}
		return XComGameState_Item(`XCOMHISTORY.GetGameStateForObjectID(ItemID));
	}
	return XComHQ.GetItemByName(TemplateName);
}

/// UIArmory_Loadout.EquipItem without the screen: the item from storage into the slot, the one
/// it replaces back into storage, then ValidateLoadout. The item taken off must still be where
/// the client saw it, and the one put on still in storage here (first come, first served).
static function name EquipItem(const out CoopRequest Request)
{
	local XComGameStateHistory History;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_Unit Unit;
	local XComGameState_Item PrevItem, NewItem, SourceItem;
	local X2ItemTemplate Template;
	local X2WeaponTemplate WeaponTemplate;
	local StateObjectReference SourceRef;
	local XComGameState NewGameState;
	local EInventorySlot Slot;

	History = `XCOMHISTORY;
	Unit = CrewSoldier(Request.UnitID);
	Template = class'X2ItemTemplateManager'.static.GetItemTemplateManager().FindItemTemplate(Request.TemplateName);
	if (Unit == none || Template == none)
	{
		return 'Unknown';
	}
	Slot = EInventorySlot(Request.Index);
	if (Request.OldID != 0)
	{
		PrevItem = XComGameState_Item(History.GetGameStateForObjectID(Request.OldID));
		if (PrevItem == none || PrevItem.OwnerStateObject.ObjectID != Unit.ObjectID || PrevItem.InventorySlot != Slot)
		{
			return 'SlotTaken';
		}
	}
	else if (Request.Values.Length > 0)
	{
		// Phase 4: the item taken off was made while the players were apart; named by its kind.
		PrevItem = ItemInSlotByTemplate(Unit, Slot, name(Request.Values[0]));
		if (PrevItem == none)
		{
			return 'SlotTaken';
		}
	}
	SourceItem = StoredItem(Request.ObjectID, Request.TemplateName);
	if (SourceItem == none)
	{
		return 'NotAvailable';
	}
	SourceRef = SourceItem.GetReference();

	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Equip Item");
	Unit = XComGameState_Unit(NewGameState.ModifyStateObject(class'XComGameState_Unit', Unit.ObjectID));
	XComHQ = XComGameState_HeadquartersXCom(NewGameState.ModifyStateObject(class'XComGameState_HeadquartersXCom', GetXComHQ().ObjectID));
	if (PrevItem != none)
	{
		PrevItem = XComGameState_Item(NewGameState.ModifyStateObject(class'XComGameState_Item', PrevItem.ObjectID));
	}
	if ((PrevItem != none && !Unit.RemoveItemFromInventory(PrevItem, NewGameState))
		|| !Unit.CanAddItemToInventory(Template, Slot, NewGameState, SourceItem.Quantity, SourceItem))
	{
		History.CleanupPendingGameState(NewGameState);
		return 'CannotEquip';
	}
	XComHQ.GetItemFromInventory(NewGameState, SourceRef, NewItem);
	NewItem = XComGameState_Item(NewGameState.ModifyStateObject(class'XComGameState_Item', NewItem.ObjectID));
	// As the screen does: a primary weapon nobody changed takes the soldier's weapon colours.
	if (!NewItem.HasBeenModified() && Slot == eInvSlot_PrimaryWeapon)
	{
		WeaponTemplate = X2WeaponTemplate(NewItem.GetMyTemplate());
		if (WeaponTemplate != none && WeaponTemplate.bUseArmorAppearance)
		{
			NewItem.WeaponAppearance.iWeaponTint = Unit.kAppearance.iArmorTint;
		}
		else
		{
			NewItem.WeaponAppearance.iWeaponTint = Unit.kAppearance.iWeaponTint;
		}
		NewItem.WeaponAppearance.nmWeaponPattern = Unit.kAppearance.nmWeaponPattern;
	}
	if (!Unit.AddItemToInventory(NewItem, Slot, NewGameState, Request.bFlag))
	{
		History.CleanupPendingGameState(NewGameState);
		return 'CannotEquip';
	}
	if (PrevItem != none)
	{
		XComHQ.PutItemInInventory(NewGameState, PrevItem);
		WeaponTemplate = X2WeaponTemplate(PrevItem.GetMyTemplate());
		if (WeaponTemplate != none && (WeaponTemplate.InventorySlot == eInvSlot_PrimaryWeapon || WeaponTemplate.InventorySlot == eInvSlot_SecondaryWeapon))
		{
			DetachWeaponVisual(Unit.ObjectID, PrevItem);
		}
	}
	Unit.ValidateLoadout(NewGameState);
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// UIArmory_Loadout destroys the model of a weapon taken off, after taking it off the
/// soldier's figure; left on the figure it would still show. Only for a figure the Armory has
/// made (UIPawnMgr); the host's own screen makes the figure again when it redraws.
static function DetachWeaponVisual(int UnitID, XComGameState_Item Item)
{
	local XComPresentationLayerBase Pres;
	local XComUnitPawn UnitPawn;
	local XGWeapon Weapon;
	local int i;

	Weapon = XGWeapon(Item.GetVisualizer());
	Pres = class'XComCoop_Util'.static.GetPres();
	if (Weapon == none || Weapon.GetEntity() == none || Pres == none || Pres.GetUIPawnMgr() == none)
	{
		return;
	}
	i = Pres.GetUIPawnMgr().Pawns.Find('PawnRef', UnitID);
	if (i == INDEX_NONE)
	{
		return;
	}
	UnitPawn = Pres.GetUIPawnMgr().Pawns[i].Pawn;
	if (UnitPawn != none)
	{
		UnitPawn.DetachItem(Weapon.GetEntity().Mesh);
		Weapon.Destroy();
	}
}

/// UIArmory_LoadoutItem.OnDropItemClicked: the item back into storage, then ValidateLoadout.
static function name UnequipItem(int UnitID, int ItemID)
{
	local XComGameState_Unit Unit;
	local XComGameState_Item Item;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState NewGameState;

	Unit = CrewSoldier(UnitID);
	Item = XComGameState_Item(`XCOMHISTORY.GetGameStateForObjectID(ItemID));
	if (Unit == none || Item == none)
	{
		return 'Unknown';
	}
	if (Item.OwnerStateObject.ObjectID != UnitID)
	{
		return 'SlotTaken';
	}
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Drop Item From Unit Loadout");
	XComHQ = XComGameState_HeadquartersXCom(NewGameState.ModifyStateObject(class'XComGameState_HeadquartersXCom', GetXComHQ().ObjectID));
	Item = XComGameState_Item(NewGameState.ModifyStateObject(class'XComGameState_Item', ItemID));
	Unit = XComGameState_Unit(NewGameState.ModifyStateObject(class'XComGameState_Unit', UnitID));
	if (!Unit.RemoveItemFromInventory(Item, NewGameState))
	{
		`XCOMHISTORY.CleanupPendingGameState(NewGameState);
		return 'CannotEquip';
	}
	XComHQ.PutItemInInventory(NewGameState, Item);
	Unit.ValidateLoadout(NewGameState);
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// UIArmory_Loadout's "make items available": the same soldiers, the same kind of slots
/// (CHItemSlot mask). The soldiers remember what they had (OldInventoryItems).
static function name StripGear(const out CoopRequest Request)
{
	local XComGameState NewGameState;
	local XComGameState_Unit Unit;
	local array<EInventorySlot> Slots;
	local int i, Count;

	class'CHItemSlot'.static.CollectSlots(Request.Index, Slots);
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Strip Gear");
	for (i = 0; i < Request.Values.Length; i++)
	{
		Unit = CrewSoldier(int(Request.Values[i]));
		if (Unit != none)
		{
			Unit = XComGameState_Unit(NewGameState.ModifyStateObject(class'XComGameState_Unit', Unit.ObjectID));
			Unit.MakeItemsAvailable(NewGameState, true, Slots);
			Count++;
		}
	}
	if (Count == 0)
	{
		`XCOMHISTORY.CleanupPendingGameState(NewGameState);
		return 'Unknown';
	}
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// UIArmory_Loadout.ResetAvailableEquipment: the soldiers get back what they had, as far as it
/// is still in storage.
static function name ResetEquipment(const out CoopRequest Request)
{
	local XComGameState NewGameState;
	local XComGameState_Unit Unit;
	local int i, Count;

	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Reset Available Equipment");
	for (i = 0; i < Request.Values.Length; i++)
	{
		Unit = CrewSoldier(int(Request.Values[i]));
		if (Unit != none && Unit.OldInventoryItems.Length > 0)
		{
			Unit = XComGameState_Unit(NewGameState.ModifyStateObject(class'XComGameState_Unit', Unit.ObjectID));
			Unit.EquipOldItems(NewGameState);
			Count++;
		}
	}
	if (Count == 0)
	{
		// Nothing was made available here, so nothing goes back.
		`XCOMHISTORY.CleanupPendingGameState(NewGameState);
		return '';
	}
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// UIInventory_Implants.InstallImplant: a PCS from storage into the soldier's PCS slot.
static function name InstallPCS(const out CoopRequest Request)
{
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_Unit Unit;
	local XComGameState_Item SourceItem, Implant;
	local StateObjectReference SourceRef;
	local XComGameState NewGameState;

	Unit = CrewSoldier(Request.UnitID);
	if (Unit == none)
	{
		return 'Unknown';
	}
	SourceItem = StoredItem(Request.ObjectID, Request.TemplateName);
	if (SourceItem == none)
	{
		return 'NotAvailable';
	}
	SourceRef = SourceItem.GetReference();
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Install Personal Combat Sim");
	XComHQ = XComGameState_HeadquartersXCom(NewGameState.ModifyStateObject(class'XComGameState_HeadquartersXCom', GetXComHQ().ObjectID));
	Unit = XComGameState_Unit(NewGameState.ModifyStateObject(class'XComGameState_Unit', Unit.ObjectID));
	XComHQ.GetItemFromInventory(NewGameState, SourceRef, Implant);
	if (Implant == none || !Unit.AddItemToInventory(Implant, eInvSlot_CombatSim, NewGameState))
	{
		`XCOMHISTORY.CleanupPendingGameState(NewGameState);
		return 'SlotTaken';
	}
	`XEVENTMGR.TriggerEvent('PCSApplied', Unit, Implant, NewGameState);
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// UIInventory_Implants.RemoveImplant: the PCS is used up, or goes back to storage with the
/// breakthrough that allows reusing them.
static function name RemovePCS(int UnitID, int ItemID)
{
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_Unit Unit;
	local XComGameState_Item Implant;
	local XComGameState NewGameState;

	Unit = CrewSoldier(UnitID);
	Implant = XComGameState_Item(`XCOMHISTORY.GetGameStateForObjectID(ItemID));
	if (Unit == none || Implant == none)
	{
		return 'Unknown';
	}
	if (Implant.OwnerStateObject.ObjectID != UnitID)
	{
		return 'SlotTaken';
	}
	XComHQ = GetXComHQ();
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Remove Personal Combat Sim");
	Unit = XComGameState_Unit(NewGameState.ModifyStateObject(class'XComGameState_Unit', UnitID));
	if (!Unit.RemoveItemFromInventory(Implant, NewGameState))
	{
		`XCOMHISTORY.CleanupPendingGameState(NewGameState);
		return 'CannotEquip';
	}
	if (XComHQ.bReusePCS)
	{
		XComHQ = XComGameState_HeadquartersXCom(NewGameState.ModifyStateObject(class'XComGameState_HeadquartersXCom', XComHQ.ObjectID));
		XComHQ.PutItemInInventory(NewGameState, Implant);
	}
	else
	{
		NewGameState.RemoveStateObject(ItemID);
	}
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// UIArmory_WeaponUpgrade.EquipUpgradeCallback: the upgrade from storage onto the weapon. What
/// was in that slot is lost, or goes back to storage with the continent bonus that reuses them.
static function name UpgradeWeapon(int WeaponID, name UpgradeName, int SlotIndex)
{
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_Item Weapon, UpgradeItem;
	local X2WeaponUpgradeTemplate UpgradeTemplate, OldUpgradeTemplate;
	local XComGameState NewGameState;

	Weapon = XComGameState_Item(`XCOMHISTORY.GetGameStateForObjectID(WeaponID));
	UpgradeTemplate = X2WeaponUpgradeTemplate(class'X2ItemTemplateManager'.static.GetItemTemplateManager().FindItemTemplate(UpgradeName));
	if (Weapon == none || UpgradeTemplate == none)
	{
		return 'Unknown';
	}
	if (!UpgradeTemplate.CanApplyUpgradeToWeapon(Weapon, SlotIndex) || !Weapon.CanWeaponApplyUpgrade(UpgradeTemplate))
	{
		return 'NotAvailable';
	}
	XComHQ = GetXComHQ();
	UpgradeItem = XComHQ.GetItemByName(UpgradeName);
	if (UpgradeItem == none)
	{
		return 'NotAvailable';
	}
	NewGameState = `XCOMHISTORY.CreateNewGameState(true, class'XComGameStateContext_ChangeContainer'.static.CreateEmptyChangeContainer("Weapon Upgrade"));
	Weapon = XComGameState_Item(NewGameState.ModifyStateObject(class'XComGameState_Item', WeaponID));
	OldUpgradeTemplate = Weapon.DeleteWeaponUpgradeTemplate(SlotIndex);
	Weapon.ApplyWeaponUpgradeTemplate(UpgradeTemplate, SlotIndex);
	XComHQ = XComGameState_HeadquartersXCom(NewGameState.ModifyStateObject(class'XComGameState_HeadquartersXCom', XComHQ.ObjectID));
	XComHQ.RemoveItemFromInventory(NewGameState, UpgradeItem.GetReference(), 1);
	if (XComHQ.bReuseUpgrades && OldUpgradeTemplate != none)
	{
		UpgradeItem = OldUpgradeTemplate.CreateInstanceFromTemplate(NewGameState);
		XComHQ.PutItemInInventory(NewGameState, UpgradeItem);
	}
	`XEVENTMGR.TriggerEvent('WeaponUpgraded', Weapon, UpgradeItem, NewGameState);
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// UIArmory_WeaponUpgrade.SubmitCustomizationChanges: the weapon's name and colours.
static function name CustomizeWeapon(const out CoopRequest Request)
{
	local XComGameState_Item Weapon;
	local XComGameState NewGameState;

	Weapon = XComGameState_Item(`XCOMHISTORY.GetGameStateForObjectID(Request.ObjectID));
	if (Weapon == none || Request.Values.Length < 4)
	{
		return 'Unknown';
	}
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Weapon Customize");
	Weapon = XComGameState_Item(NewGameState.ModifyStateObject(class'XComGameState_Item', Weapon.ObjectID));
	Weapon.Nickname = Request.Values[0];
	Weapon.WeaponAppearance.iWeaponTint = int(Request.Values[1]);
	Weapon.WeaponAppearance.iWeaponDeco = int(Request.Values[2]);
	Weapon.WeaponAppearance.nmWeaponPattern = name(Request.Values[3]);
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// XComCharacterCustomization.SubmitUnitCustomizationChanges: the soldier's look, names and
/// country, and the biography. Then a new photo for the lists, as UIArmory_Loadout takes one.
static function name CustomizeUnit(const out CoopRequest Request)
{
	local XComGameState_Unit Unit;
	local XComGameState NewGameState;
	local TAppearance Appearance;
	local array<string> Values;
	local XGGeoscape Geoscape;

	Unit = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(Request.UnitID));
	Values = Request.Values;
	if (Unit == none || Values.Length < APPEARANCE_FIELDS + 5 || !ValuesToAppearance(Values, Appearance))
	{
		return 'Unknown';
	}
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Unit Customize");
	Unit = XComGameState_Unit(NewGameState.ModifyStateObject(class'XComGameState_Unit', Unit.ObjectID));
	Unit.SetTAppearance(Appearance);
	Unit.SetCharacterName(Values[APPEARANCE_FIELDS], Values[APPEARANCE_FIELDS + 1], Values[APPEARANCE_FIELDS + 2]);
	Unit.SetCountry(name(Values[APPEARANCE_FIELDS + 3]));
	Unit.SetBackground(Values[APPEARANCE_FIELDS + 4]);
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	Geoscape = class'XComCoop_Session'.static.GetGeoscape();
	if (Geoscape != none && Geoscape.m_kBase != none && Geoscape.m_kBase.m_kCrewMgr != none)
	{
		Geoscape.m_kBase.m_kCrewMgr.TakeCrewPhotobgraph(Unit.GetReference(), true);
	}
	return '';
}

/// UIArmory_Promotion and UIArmory_PromotionHero (ComfirmAbilityCallback): the ability at that
/// rank and branch, for ability points on the hero screen, with the screens' checks.
static function name PromoteSoldier(const out CoopRequest Request)
{
	local XComGameState_Unit Unit;
	local XComGameState NewGameState;
	local name AbilityName;
	local int i, Cost;

	Unit = CrewSoldier(Request.UnitID);
	if (Unit == none)
	{
		return 'Unknown';
	}
	AbilityName = Unit.GetAbilityName(Request.Index, Request.Index2);
	if (AbilityName == '' || Request.Index >= Unit.GetRank())
	{
		return 'NotAvailable';
	}
	for (i = 0; i < Unit.m_SoldierProgressionAbilties.Length; i++)
	{
		if (Unit.m_SoldierProgressionAbilties[i].iRank == Request.Index && Unit.m_SoldierProgressionAbilties[i].iBranch == Request.Index2)
		{
			// Bought here already.
			return '';
		}
	}
	if (Request.bFlag)
	{
		if (!Unit.MeetsAbilityPrerequisites(AbilityName))
		{
			return 'NotAvailable';
		}
		Cost = AbilityPointCost(Unit, Request.Index, Request.Index2);
		if (Cost > Unit.AbilityPoints + GetXComHQ().GetAbilityPoints())
		{
			return 'CannotAfford';
		}
	}
	NewGameState = `XCOMHISTORY.CreateNewGameState(true, class'XComGameStateContext_ChangeContainer'.static.CreateEmptyChangeContainer(
		Request.bFlag ? "Resistance Hero Promotion" : "Soldier Promotion"));
	Unit = XComGameState_Unit(NewGameState.ModifyStateObject(class'XComGameState_Unit', Unit.ObjectID));
	if (!Unit.BuySoldierProgressionAbility(NewGameState, Request.Index, Request.Index2, Cost))
	{
		`XCOMHISTORY.CleanupPendingGameState(NewGameState);
		return 'CannotAfford';
	}
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// The promote button, as X2StrategyGameRulesetDataStructures.PromoteSoldier does it: the next
/// rank, and for a rookie the class the client's game picked (taken from the class deck as the
/// game would), so both players see the same class. An ability bought at the new rank comes
/// as a PromoteSoldier of its own.
static function name RankUp(const out CoopRequest Request)
{
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_Unit Unit;
	local XComGameState NewGameState;
	local name ClassName;

	Unit = CrewSoldier(Request.UnitID);
	if (Unit == none)
	{
		return 'Unknown';
	}
	if (Unit.GetRank() >= Request.Index)
	{
		// Promoted here already.
		return '';
	}
	if (Unit.IsDead() || Unit.GetRank() + 1 != Request.Index || !Unit.CanRankUpSoldier())
	{
		return 'NotAvailable';
	}
	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState("Soldier Promotion");
	XComHQ = XComGameState_HeadquartersXCom(NewGameState.ModifyStateObject(class'XComGameState_HeadquartersXCom', GetXComHQ().ObjectID));
	Unit = XComGameState_Unit(NewGameState.ModifyStateObject(class'XComGameState_Unit', Unit.ObjectID));
	if (Unit.GetRank() == 0)
	{
		XComHQ.SelectNextSoldierClass(Request.TemplateName);
		ClassName = Request.TemplateName;
	}
	Unit.RankUpSoldier(NewGameState, ClassName);
	if (Unit.GetRank() == 1)
	{
		Unit.ApplySquaddieLoadout(NewGameState, XComHQ);
		Unit.ApplyBestGearLoadout(NewGameState);
	}
	`XEVENTMGR.TriggerEvent('PromotionEvent', Unit, Unit, NewGameState);
	`XCOMGAME.GameRuleset.SubmitGameState(NewGameState);
	return '';
}

/// UIArmory_PromotionHero.GetAbilityPointCost, without the screen.
static function int AbilityPointCost(XComGameState_Unit Unit, int Rank, int Branch)
{
	local array<SoldierClassAbilityType> AbilityTree;
	local bool bPowerfulAbility;

	AbilityTree = Unit.GetRankAbilities(Rank);
	if (Branch < 0 || Branch >= AbilityTree.Length)
	{
		return 0;
	}
	bPowerfulAbility = class'X2StrategyGameRulesetDataStructures'.default.PowerfulAbilities.Find(AbilityTree[Branch].AbilityName) != INDEX_NONE;
	if (!Unit.IsResistanceHero())
	{
		if (!Unit.HasPurchasedPerkAtRank(Rank, 2) && Branch < 2)
		{
			// The free pick of a promotion.
			return 0;
		}
		else if (bPowerfulAbility && Branch >= 2)
		{
			return class'X2StrategyGameRulesetDataStructures'.default.PowerfulAbilityPointCost;
		}
	}
	if (Unit.IsResistanceHero() && (bPowerfulAbility || (Rank >= 6 && Branch < 3)))
	{
		return class'X2StrategyGameRulesetDataStructures'.default.PowerfulAbilityPointCost;
	}
	return class'X2StrategyGameRulesetDataStructures'.default.AbilityPointCosts[Rank];
}

/// UIRecruitSoldiers.OnRecruitSelected: still on the list here, and enough supplies.
static function name RecruitSoldier(int UnitID)
{
	local XComGameState_HeadquartersResistance ResHQ;
	local StateObjectReference RecruitRef;

	ResHQ = XComGameState_HeadquartersResistance(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_HeadquartersResistance'));
	if (ResHQ == none || ResHQ.Recruits.Find('ObjectID', UnitID) == INDEX_NONE)
	{
		return 'NotAvailable';
	}
	if (GetXComHQ().GetSupplies() < ResHQ.GetRecruitSupplyCost())
	{
		return 'CannotAfford';
	}
	RecruitRef.ObjectID = UnitID;
	ResHQ.GiveRecruit(RecruitRef);
	return '';
}

/// UIArmory_MainMenu.OnDismissUnitCallback (XComHQ.FireStaff). Not a soldier the host has open
/// in the Armory right now, nor one on a covert action.
static function name DismissSoldier(int UnitID)
{
	local XComGameState_Unit Unit;
	local StateObjectReference UnitRef;

	Unit = CrewSoldier(UnitID);
	if (Unit == none)
	{
		return 'NotAvailable';
	}
	if (OpenSoldierID() == UnitID)
	{
		return 'SoldierInUse';
	}
	if (Unit.IsOnCovertAction())
	{
		return 'CannotMove';
	}
	UnitRef = Unit.GetReference();
	GetXComHQ().FireStaff(UnitRef);
	return '';
}

/// The soldier this player has open in the Armory or the customization screens, or 0. Both
/// sides use it: the host for dismissals, and both for the soft lock (Session.UpdateSoftLock).
static function int OpenSoldierID()
{
	local XComPresentationLayerBase Pres;
	local UICustomize Customize;
	local UIArmory Armory;

	Pres = class'XComCoop_Util'.static.GetPres();
	if (Pres == none || Pres.ScreenStack == none)
	{
		return 0;
	}
	Customize = UICustomize(Pres.ScreenStack.GetFirstInstanceOf(class'UICustomize'));
	if (Customize != none && Customize.CustomizeManager != none && Customize.CustomizeManager.UpdatedUnitState != none)
	{
		return Customize.CustomizeManager.UpdatedUnitState.ObjectID;
	}
	Armory = UIArmory(Pres.ScreenStack.GetFirstInstanceOf(class'UIArmory'));
	if (Armory != none)
	{
		return Armory.GetUnitRef().ObjectID;
	}
	return 0;
}

// --- Host: the Geoscape (phase 3, step 5) -----------------------------------------------------

/// Host: the Geoscape is open with nothing on top of it, and nothing flies. Time only runs
/// there, and flights only start from there. '' when it is so, otherwise why not.
static function name GeoscapeReady()
{
	local XComHQPresentationLayer HQPres;

	HQPres = `HQPRES;
	if (HQPres == none || HQPres.ScreenStack == none || HQPres.StrategyMap2D == none || !HQPres.ScreenStack.IsInStack(class'UIStrategyMap'))
	{
		return 'NotOnGeoscape';
	}
	if (HQPres.StrategyMap2D.m_eUIState == eSMS_Flight || GetXComHQ().IsCurrentlyInFlight())
	{
		return 'InFlight';
	}
	if (HQPres.ScreenStack.GetCurrentScreen() != HQPres.StrategyMap2D)
	{
		return 'HostBusy';
	}
	return '';
}

/// UIStrategyMap.ToggleScan, as the host's own scan button, at the site the client saw. The
/// time-sensitive mission warning came up on the client already. While this player is inside the
/// Avenger the scan runs here in the background (phase 5, XComCoop_Session.StartBackgroundScan), or
/// waits for the Geoscape as before when that cannot be.
static function name StartScan(int SiteID)
{
	local XComGameState_ScanningSite Site;
	local XGGeoscape Geoscape;
	local name Reason;

	Reason = GeoscapeReady();
	if (Reason == 'NotOnGeoscape')
	{
		Site = GetXComHQ().GetCurrentScanningSite();
		if (Site == none || Site.ObjectID != SiteID || !Site.CanBeScanned())
		{
			return 'NotAvailable';
		}
		return class'XComCoop_Session'.static.Get().StartBackgroundScan(Site);
	}
	if (Reason != '')
	{
		return Reason;
	}
	Site = GetXComHQ().GetCurrentScanningSite();
	if (Site == none || Site.ObjectID != SiteID || !Site.CanBeScanned())
	{
		return 'NotAvailable';
	}
	Geoscape = class'XComCoop_Session'.static.GetGeoscape();
	if (Geoscape == none || Geoscape.IsScanning())
	{
		return '';
	}
	`HQPRES.StrategyMap2D.ToggleScan(true);
	return '';
}

/// The scan button once more, to stop: the client pressed it while the host's game was scanning (the
/// client's own button always reads "scan", for time stands still there; XComCoop_Session.
/// FreezeClientTime tells the two presses apart by the host's clock). Until 05.12.2026 the client
/// could start a scan and not stop it. Nothing to do when this game is not scanning any more.
static function name StopScan()
{
	if (class'XComCoop_Session'.static.Get().StopBackgroundScan("the client stopped it"))
	{
		return '';
	}
	StopScanForFlight();
	return '';
}

/// XComGameState_GeoscapeEntity.ConfirmSelection, as the client confirmed it (its selection
/// prompts came up there). Missions stay with the host in this version (phase 4).
static function name FlyTo(int EntityID)
{
	local XComGameState_GeoscapeEntity Entity;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComCoop_Session Session;
	local name Reason;

	Entity = XComGameState_GeoscapeEntity(`XCOMHISTORY.GetGameStateForObjectID(EntityID));
	if (Entity == none)
	{
		return 'Unknown';
	}
	if (Entity.RequiresSquad())
	{
		return 'MissionHostOnly';
	}
	XComHQ = GetXComHQ();
	if (XComHQ.SelectedDestination.ObjectID == EntityID && (XComHQ.IsCurrentlyInFlight() || XComHQ.CurrentLocation.ObjectID == EntityID))
	{
		// On the way there already (making contact flies there by itself), or there.
		return '';
	}
	Reason = GeoscapeReady();
	if (Reason == 'NotOnGeoscape')
	{
		// Phase 5: while this player is inside the Avenger, it flies in the background
		// (XComCoop_Session.FlyInBackground), with the camera kept inside the Avenger.
		Session = class'XComCoop_Session'.static.Get();
		Reason = Session.BackgroundFlightBlocked();
		if (Reason != '')
		{
			return Reason;
		}
		Session.StopBackgroundScan("the Avenger flies");
		Session.KeepHostCamera();
		Entity.ConfirmSelection();
		Session.PutBackHostCamera();
		Session.FlyInBackground(PlaceName(EntityID));
		return '';
	}
	if (Reason != '')
	{
		return Reason;
	}
	StopScanForFlight();
	Entity.ConfirmSelection();
	return '';
}

/// Host: a flight the client chose ends the host's scan first, as the host's own click on a
/// destination does (the scan button, with the time back at normal speed).
static function StopScanForFlight()
{
	local XGGeoscape Geoscape;

	Geoscape = class'XComCoop_Session'.static.GetGeoscape();
	if (Geoscape != none && Geoscape.IsScanning() && `HQPRES != none && `HQPRES.StrategyMap2D != none)
	{
		`HQPRES.StrategyMap2D.ToggleScan();
	}
}

/// XComGameState_WorldRegion.MakeContactCallback and BuildOutpostCallback, as the host's own
/// "accept" on the region's popup: pays, and flies the Avenger there if it is elsewhere, which
/// only works from the Geoscape.
static function name ChangeRegion(name Kind, int RegionID)
{
	local XComGameState_WorldRegion Region;
	local XComGameState_HeadquartersXCom XComHQ;
	local X2StrategyGameRulesetDataStructures.DynamicPropertySet AlertData;
	local XComCoop_Session Session;
	local name Reason;
	local bool bBackground;

	Region = XComGameState_WorldRegion(`XCOMHISTORY.GetGameStateForObjectID(RegionID));
	if (Region == none)
	{
		return 'Unknown';
	}
	XComHQ = GetXComHQ();
	if (Kind == 'MakeContact')
	{
		if (Region.ResistanceLevel != eResLevel_Unlocked || Region.bCanScanForContact || XComHQ.GetRemainingContactCapacity() <= 0)
		{
			return 'NotAvailable';
		}
		if (!XComHQ.CanAffordAllStrategyCosts(Region.CalcContactCost(), Region.ContactCostScalars))
		{
			return 'CannotAfford';
		}
	}
	else
	{
		if (Region.ResistanceLevel != eResLevel_Contact || Region.bCanScanForOutpost)
		{
			return 'NotAvailable';
		}
		if (!XComHQ.CanAffordAllStrategyCosts(Region.CalcOutpostCost(), Region.OutpostCostScalars))
		{
			return 'CannotAfford';
		}
	}
	if (XComHQ.CurrentLocation.ObjectID != RegionID && !(Kind == 'MakeContact' && XComHQ.bInstantContacts))
	{
		Reason = GeoscapeReady();
		if (Reason == 'NotOnGeoscape')
		{
			// Phase 5: flown in the background while this player is inside the Avenger (as FlyTo).
			Session = class'XComCoop_Session'.static.Get();
			Reason = Session.BackgroundFlightBlocked();
			if (Reason != '')
			{
				return Reason;
			}
			Session.StopBackgroundScan("the Avenger flies");
			bBackground = true;
		}
		else if (Reason != '')
		{
			return Reason;
		}
		else
		{
			StopScanForFlight();
		}
	}
	if (bBackground)
	{
		Session.KeepHostCamera();
	}
	if (Kind == 'MakeContact')
	{
		Region.MakeContactCallback('eUIAction_Accept', AlertData);
	}
	else
	{
		Region.BuildOutpostCallback('eUIAction_Accept', AlertData);
	}
	if (bBackground)
	{
		Session.PutBackHostCamera();
		Session.FlyInBackground(PlaceName(RegionID));
	}
	return '';
}

/// Host: the Resistance Orders are open the way that allows changes (the end of the month).
static function bool HostOrdersOpen()
{
	local UIStrategyPolicy PolicyScreen;

	if (`HQPRES == none || `HQPRES.ScreenStack == none)
	{
		return false;
	}
	PolicyScreen = UIStrategyPolicy(`HQPRES.ScreenStack.GetFirstInstanceOf(class'UIStrategyPolicy'));
	return PolicyScreen != none && PolicyScreen.bResistanceReport;
}

/// Host: the game swaps a changed room's map at once, as the screens do
/// (XGBase.SetAvengerVisibility), but only while the host is on the Avenger. On the Geoscape
/// that would show the rooms; the room stays flagged and is swapped when the host is back.
static function ShowRoomChanges()
{
	local XGGeoscape Geoscape;

	Geoscape = class'XComCoop_Session'.static.GetGeoscape();
	if (Geoscape != none && Geoscape.m_kBase != none && Geoscape.m_kBase.AvengerRoomsVisible)
	{
		Geoscape.m_kBase.SetAvengerVisibility(true);
	}
}

// --- Both: missions alone (phase 4) ----------------------------------------------------------
//
// While one player is on a mission, the other's actions are kept as requests and done afterwards
// on top of the mission's results (Session.KeepQueuedChanges, Session.BuildHostReplay). Two kinds
// cannot wait: those on a soldier who is on the mission, and those on something made in the
// meantime, whose object ID means another object in the other campaign.

/// The object IDs a request names, by kind (0 left out).
static function GetReferencedIDs(const out CoopRequest Request, out array<int> IDs)
{
	local array<string> Parts;
	local int i;

	IDs.Length = 0;
	if (Request.ObjectID != 0) IDs.AddItem(Request.ObjectID);
	if (Request.UnitID != 0) IDs.AddItem(Request.UnitID);
	if (Request.PairUnitID != 0) IDs.AddItem(Request.PairUnitID);
	if (Request.OldID != 0) IDs.AddItem(Request.OldID);
	if (Request.CardID != 0) IDs.AddItem(Request.CardID);
	switch (Request.Kind)
	{
	case 'StripGear':
	case 'ResetEquipment':
	case 'MoveBuildQueue':
		for (i = 0; i < Request.Values.Length; i++)
		{
			IDs.AddItem(int(Request.Values[i]));
		}
		break;
	case 'BlackMarketSell':
		for (i = 0; i < Request.Values.Length; i++)
		{
			Parts = SplitString(Request.Values[i], ":");
			if (Parts.Length > 0)
			{
				IDs.AddItem(int(Parts[0]));
			}
		}
		break;
	}
}

/// Equipment made meanwhile (built in Engineering while the other player was away) has an ID
/// that means nothing, or another object, in the other campaign. Equipping it was refused
/// (01.12.2026: grenades built during the host's mission). An item put on or taken off is named
/// by its kind instead; the other side takes one from its own storage, or finds the one on the
/// soldier in that slot (EquipItem). Its own copy is there by then: the build that made it is
/// done again first. Only EquipItem; the rest of what names a new object still cannot wait.
static function UseTemplatesForNewItems(out CoopRequest Request, int BaseIndex)
{
	local XComGameStateHistory History;
	local XComGameState_Item OldItem;

	if (Request.Kind != 'EquipItem')
	{
		return;
	}
	History = `XCOMHISTORY;
	if (Request.ObjectID > 0 && History.GetGameStateForObjectID(Request.ObjectID, eReturnType_Reference, BaseIndex) == none)
	{
		// StoredItem: 0 takes one of the kind from storage.
		Request.ObjectID = 0;
	}
	if (Request.OldID > 0 && History.GetGameStateForObjectID(Request.OldID, eReturnType_Reference, BaseIndex) == none)
	{
		OldItem = XComGameState_Item(History.GetGameStateForObjectID(Request.OldID));
		if (OldItem != none)
		{
			Request.OldID = 0;
			Request.Values.Length = 0;
			Request.Values.AddItem(string(OldItem.GetMyTemplateName()));
		}
	}
}

/// EquipItem with the item taken off named by its kind (UseTemplatesForNewItems): the soldier's
/// item of that kind in that slot, or none.
static function XComGameState_Item ItemInSlotByTemplate(XComGameState_Unit Unit, EInventorySlot Slot, name TemplateName)
{
	local XComGameState_Item Item;
	local array<XComGameState_Item> Items;

	Items = Unit.GetAllItemsInSlot(Slot);
	foreach Items(Item)
	{
		if (Item.GetMyTemplateName() == TemplateName)
		{
			return Item;
		}
	}
	return none;
}

/// True if the request names an object that did not exist yet at BaseIndex.
static function bool ReferencesNewObjects(const out CoopRequest Request, int BaseIndex)
{
	local XComGameStateHistory History;
	local array<int> IDs;
	local int i;

	History = `XCOMHISTORY;
	GetReferencedIDs(Request, IDs);
	for (i = 0; i < IDs.Length; i++)
	{
		if (IDs[i] > 0 && History.GetGameStateForObjectID(IDs[i], eReturnType_Reference, BaseIndex) == none)
		{
			return true;
		}
	}
	return false;
}

/// True if the request is about one of the soldiers on the mission.
static function bool InvolvesSoldiers(const out CoopRequest Request, const out array<int> Squad)
{
	local array<int> IDs;
	local int i;

	if (Squad.Length == 0)
	{
		return false;
	}
	GetReferencedIDs(Request, IDs);
	for (i = 0; i < IDs.Length; i++)
	{
		if (Squad.Find(IDs[i]) != INDEX_NONE)
		{
			return true;
		}
	}
	return false;
}

/// True for the Geoscape requests: they need time to run, and time stands still during a mission.
static function bool IsGeoscapeRequest(name Kind)
{
	return Kind == 'FlyTo' || Kind == 'Scan' || Kind == 'MakeContact' || Kind == 'BuildOutpost';
}

/// True if the object is a mission site: flying there means starting a mission (phase 4).
static function bool IsMissionSite(int ObjectID)
{
	return XComGameState_MissionSite(`XCOMHISTORY.GetGameStateForObjectID(ObjectID)) != none;
}

// --- Both: text and wire format ---------------------------------------------------------------

/// For the log and the notices: the kind and what it is about, by name where this campaign has it.
static function string Describe(const out CoopRequest Request)
{
	local XComGameStateHistory History;
	local XComGameState_Tech TechState;
	local XComGameState_Reward RewardState;
	local XComGameState_HeadquartersRoom RoomState;
	local XComGameState_CovertAction ActionState;
	local XComGameState_StrategyCard CardState;
	local XComGameState_DarkEvent DarkEventState;
	local X2FacilityTemplate FacilityTemplate;
	local X2FacilityUpgradeTemplate UpgradeTemplate;
	local X2SoldierUnlockTemplate UnlockTemplate;
	local X2ItemTemplate ItemTemplate;
	local X2SoldierClassTemplate ClassTemplate;

	History = `XCOMHISTORY;
	switch (Request.Kind)
	{
	case 'EquipItem':
	case 'InstallPCS':
		ItemTemplate = class'X2ItemTemplateManager'.static.GetItemTemplateManager().FindItemTemplate(Request.TemplateName);
		return UnitName(Request.UnitID) $ " (" $ (ItemTemplate != none ? ItemTemplate.GetItemFriendlyName() : string(Request.TemplateName)) $ ")";
	case 'UnequipItem':
	case 'RemovePCS':
		return UnitName(Request.UnitID) $ " (" $ ItemName(Request.ObjectID) $ ")";
	case 'StripGear':
	case 'ResetEquipment':
		return Repl(default.strSoldiers, "%COUNT", string(Request.Values.Length));
	case 'WeaponUpgrade':
		ItemTemplate = class'X2ItemTemplateManager'.static.GetItemTemplateManager().FindItemTemplate(Request.TemplateName);
		return ItemName(Request.ObjectID) $ " (" $ (ItemTemplate != none ? ItemTemplate.GetItemFriendlyName() : string(Request.TemplateName)) $ ")";
	case 'WeaponCustomize':
		return ItemName(Request.ObjectID);
	case 'UnitCustomize':
	case 'RecruitSoldier':
	case 'DismissSoldier':
		return UnitName(Request.UnitID);
	case 'SquadSlot':
		// Into the squad, or out of it.
		return Request.UnitID != 0 ? ("+ " $ UnitName(Request.UnitID)) : ("- " $ UnitName(Request.OldID));
	case 'PromoteSoldier':
		return DescribePromotion(Request);
	case 'RankUp':
		ClassTemplate = class'X2SoldierClassTemplateManager'.static.GetSoldierClassTemplateManager().FindSoldierClassTemplate(Request.TemplateName);
		return UnitName(Request.UnitID) $ " (" $ (ClassTemplate != none ? ClassTemplate.DisplayName : string(Request.TemplateName)) $ ")";
	case 'Scan':
		return PlaceName(Request.ObjectID) $ (Request.bFlag ? " (stop)" : "");
	case 'FlyTo':
	case 'MakeContact':
	case 'BuildOutpost':
		return PlaceName(Request.ObjectID);
	case 'BlackMarketSell':
		return DescribeSale(Request);
	case 'ResistanceGood':
		RewardState = XComGameState_Reward(History.GetGameStateForObjectID(Request.ObjectID));
		return RewardState != none ? RewardState.GetRewardString() : "reward " $ Request.ObjectID;
	case 'CancelProvingGround':
		return DescribeProject(Request.ObjectID);
	case 'MoveBuildQueue':
		return DescribeFacility(Request.ObjectID);
	case 'FillStaffSlot':
	case 'EmptyStaffSlot':
		return DescribeStaff(Request);
	case 'ClearRoom':
		RoomState = XComGameState_HeadquartersRoom(History.GetGameStateForObjectID(Request.ObjectID));
		if (RoomState != none && RoomState.GetSpecialFeature() != none)
		{
			return RoomState.GetSpecialFeature().UnclearedDisplayName;
		}
		return "room " $ Request.ObjectID;
	case 'UpgradeFacility':
		UpgradeTemplate = X2FacilityUpgradeTemplate(class'X2StrategyElementTemplateManager'.static.GetStrategyElementTemplateManager().FindStrategyElementTemplate(Request.TemplateName));
		return UpgradeTemplate != none ? UpgradeTemplate.DisplayName : string(Request.TemplateName);
	case 'SoldierUnlock':
		UnlockTemplate = X2SoldierUnlockTemplate(class'X2StrategyElementTemplateManager'.static.GetStrategyElementTemplateManager().FindStrategyElementTemplate(Request.TemplateName));
		return UnlockTemplate != none ? UnlockTemplate.DisplayName : string(Request.TemplateName);
	case 'TrainRookie':
	case 'TrainPsiAbility':
		return DescribeTraining(Request);
	case 'CovertActionCost':
	case 'ClearCovertAction':
	case 'LaunchCovertAction':
		ActionState = XComGameState_CovertAction(History.GetGameStateForObjectID(Request.ObjectID));
		return ActionState != none ? ActionState.GetDisplayName() : "covert action " $ Request.ObjectID;
	case 'BondSoldiers':
		return UnitName(Request.UnitID) $ " & " $ UnitName(Request.PairUnitID);
	case 'StopTraining':
		return DescribeStaff(Request);
	case 'CancelProject':
		return DescribeProject(Request.ObjectID);
	case 'PlaceCard':
	case 'RemoveCard':
		CardState = XComGameState_StrategyCard(History.GetGameStateForObjectID(Request.CardID));
		return CardState != none ? CardState.GetDisplayName() : "order " $ Request.CardID;
	case 'RevealDarkEvent':
		DarkEventState = XComGameState_DarkEvent(History.GetGameStateForObjectID(Request.ObjectID));
		return DarkEventState != none ? DarkEventState.GetDisplayName() : "Dark Event " $ Request.ObjectID;
	case 'StartResearch':
	case 'ProvingGround':
		TechState = XComGameState_Tech(History.GetGameStateForObjectID(Request.ObjectID));
		return TechState != none ? TechState.GetDisplayName() : "tech " $ Request.ObjectID;
	case 'BuildFacility':
		FacilityTemplate = X2FacilityTemplate(class'X2StrategyElementTemplateManager'.static.GetStrategyElementTemplateManager().FindStrategyElementTemplate(Request.TemplateName));
		return FacilityTemplate != none ? FacilityTemplate.DisplayName : string(Request.TemplateName);
	case 'BuildItem':
		ItemTemplate = class'X2ItemTemplateManager'.static.GetItemTemplateManager().FindItemTemplate(Request.TemplateName);
		return ItemTemplate != none ? ItemTemplate.GetItemFriendlyName() : string(Request.TemplateName);
	case 'BlackMarketBuy':
		RewardState = XComGameState_Reward(History.GetGameStateForObjectID(Request.ObjectID));
		return RewardState != none ? RewardState.GetRewardString() : "reward " $ Request.ObjectID;
	default:
		return string(Request.Kind);
	}
}

/// Who, and where: "Name (Laboratory)". A GREMLIN by the name the staff slot gives it.
static function string DescribeStaff(const out CoopRequest Request)
{
	local XComGameStateHistory History;
	local XComGameState_StaffSlot SlotState, OwnerSlot;
	local XComGameState_FacilityXCom Facility;
	local XComGameState_HeadquartersRoom Room;
	local XComGameState_Unit UnitState;
	local string Who, Where;

	History = `XCOMHISTORY;
	UnitState = XComGameState_Unit(History.GetGameStateForObjectID(Request.UnitID));
	SlotState = XComGameState_StaffSlot(History.GetGameStateForObjectID(Request.ObjectID));
	Who = UnitState != none ? UnitState.GetFullName() : "unit " $ Request.UnitID;
	if (Request.bGhost && UnitState != none)
	{
		OwnerSlot = UnitState.GetStaffSlot();
		if (OwnerSlot != none && OwnerSlot.GetMyTemplate().GhostName != "")
		{
			Who = Repl(OwnerSlot.GetMyTemplate().GhostName, "%UNITNAME", UnitState.GetFullName());
		}
	}
	if (SlotState != none)
	{
		Facility = SlotState.GetFacility();
		Room = SlotState.GetRoom();
		if (Facility != none)
		{
			Where = Facility.GetMyTemplate().DisplayName;
		}
		else if (Room != none && Room.GetSpecialFeature() != none)
		{
			Where = Room.GetSpecialFeature().UnclearedDisplayName;
		}
	}
	return Where != "" ? Who $ " (" $ Where $ ")" : Who;
}

static function string UnitName(int UnitID)
{
	local XComGameState_Unit UnitState;

	UnitState = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(UnitID));
	return UnitState != none ? UnitState.GetFullName() : "unit " $ UnitID;
}

/// An item by its own name if it has one (a weapon the player named), else its kind.
static function string ItemName(int ItemID)
{
	local XComGameState_Item Item;

	Item = XComGameState_Item(`XCOMHISTORY.GetGameStateForObjectID(ItemID));
	if (Item == none || Item.GetMyTemplate() == none)
	{
		return "item " $ ItemID;
	}
	return Item.Nickname != "" ? Item.Nickname : Item.GetMyTemplate().GetItemFriendlyName(ItemID);
}

/// "Alien Alloy x10, Elerium Core x1" for a sale.
static function string DescribeSale(const out CoopRequest Request)
{
	local array<string> Parts;
	local string Result;
	local int i;

	for (i = 0; i < Request.Values.Length; i++)
	{
		Parts = SplitString(Request.Values[i], ":");
		if (Parts.Length < 2)
		{
			continue;
		}
		if (Result != "")
		{
			Result $= ", ";
		}
		Result $= ItemName(int(Parts[0])) $ " x" $ Parts[1];
	}
	return Result;
}

static function string DescribeFacility(int FacilityID)
{
	local XComGameState_FacilityXCom Facility;

	Facility = XComGameState_FacilityXCom(`XCOMHISTORY.GetGameStateForObjectID(FacilityID));
	return Facility != none ? Facility.GetMyTemplate().DisplayName : "facility " $ FacilityID;
}

/// "Name (Ability)" for a promotion.
static function string DescribePromotion(const out CoopRequest Request)
{
	local XComGameState_Unit Unit;
	local X2AbilityTemplate AbilityTemplate;

	Unit = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(Request.UnitID));
	if (Unit == none)
	{
		return "unit " $ Request.UnitID;
	}
	AbilityTemplate = class'X2AbilityTemplateManager'.static.GetAbilityTemplateManager().FindAbilityTemplate(Unit.GetAbilityName(Request.Index, Request.Index2));
	return AbilityTemplate != none ? Unit.GetFullName() $ " (" $ AbilityTemplate.LocFriendlyName $ ")" : Unit.GetFullName();
}

/// A place on the Geoscape by its name: a region, point of interest, haven, the Black Market,
/// a resource cache (all scanning sites), or a mission.
static function string PlaceName(int EntityID)
{
	local XComGameState_BaseObject Entity;

	Entity = `XCOMHISTORY.GetGameStateForObjectID(EntityID);
	if (XComGameState_ScanningSite(Entity) != none)
	{
		return XComGameState_ScanningSite(Entity).GetDisplayName();
	}
	if (XComGameState_MissionSite(Entity) != none)
	{
		return XComGameState_MissionSite(Entity).GetUIButtonTooltipTitle();
	}
	return "place " $ EntityID;
}

/// What a room, clearing or upgrade project works on: the facility, the room's feature, or
/// the upgrade.
static function string DescribeProject(int ProjectID)
{
	local XComGameStateHistory History;
	local XComGameState_HeadquartersProject Project;
	local XComGameState_FacilityXCom Facility;
	local XComGameState_HeadquartersRoom Room;
	local XComGameState_FacilityUpgrade Upgrade;
	local XComGameState_Tech Tech;

	History = `XCOMHISTORY;
	Project = XComGameState_HeadquartersProject(History.GetGameStateForObjectID(ProjectID));
	if (Project == none)
	{
		return "project " $ ProjectID;
	}
	Facility = XComGameState_FacilityXCom(History.GetGameStateForObjectID(Project.ProjectFocus.ObjectID));
	if (Facility != none)
	{
		return Facility.GetMyTemplate().DisplayName;
	}
	Room = XComGameState_HeadquartersRoom(History.GetGameStateForObjectID(Project.ProjectFocus.ObjectID));
	if (Room != none && Room.GetSpecialFeature() != none)
	{
		return Room.GetSpecialFeature().UnclearedDisplayName;
	}
	Upgrade = XComGameState_FacilityUpgrade(History.GetGameStateForObjectID(Project.ProjectFocus.ObjectID));
	if (Upgrade != none)
	{
		return Upgrade.GetMyTemplate().DisplayName;
	}
	Tech = XComGameState_Tech(History.GetGameStateForObjectID(Project.ProjectFocus.ObjectID));
	if (Tech != none)
	{
		return Tech.GetDisplayName();
	}
	return "project " $ ProjectID;
}

/// Who, and in what: "Name (Ranger)", "Name (Soulfire)".
static function string DescribeTraining(const out CoopRequest Request)
{
	local XComGameState_Unit UnitState;
	local X2SoldierClassTemplate ClassTemplate;
	local X2AbilityTemplate AbilityTemplate;
	local string Who, What;

	UnitState = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(Request.UnitID));
	Who = UnitState != none ? UnitState.GetFullName() : "unit " $ Request.UnitID;
	if (Request.Kind == 'TrainRookie')
	{
		ClassTemplate = class'X2SoldierClassTemplateManager'.static.GetSoldierClassTemplateManager().FindSoldierClassTemplate(Request.TemplateName);
		What = ClassTemplate != none ? ClassTemplate.DisplayName : string(Request.TemplateName);
	}
	else if (UnitState != none)
	{
		AbilityTemplate = class'X2AbilityTemplateManager'.static.GetAbilityTemplateManager().FindAbilityTemplate(UnitState.GetAbilityName(Request.Index, Request.Index2));
		What = AbilityTemplate != none ? AbilityTemplate.LocFriendlyName : "";
	}
	return What != "" ? Who $ " (" $ What $ ")" : Who;
}

/// Host: the line for the notice that the other player did something. %PLAYER is filled in
/// by the caller.
static function string DoneText(name Kind, string Label)
{
	local string Text;

	switch (Kind)
	{
	case 'StartResearch':   Text = default.strDoneStartResearch; break;
	case 'BuildFacility':   Text = default.strDoneBuildFacility; break;
	case 'BuildItem':       Text = default.strDoneBuildItem; break;
	case 'ProvingGround':   Text = default.strDoneProvingGround; break;
	case 'BlackMarketBuy':  Text = default.strDoneBlackMarketBuy; break;
	case 'FillStaffSlot':   Text = default.strDoneFillStaffSlot; break;
	case 'EmptyStaffSlot':  Text = default.strDoneEmptyStaffSlot; break;
	case 'ClearRoom':       Text = default.strDoneClearRoom; break;
	case 'UpgradeFacility': Text = default.strDoneUpgradeFacility; break;
	case 'SoldierUnlock':   Text = default.strDoneSoldierUnlock; break;
	case 'TrainRookie':     Text = default.strDoneTrainRookie; break;
	case 'TrainPsiAbility': Text = default.strDoneTrainPsiAbility; break;
	case 'CovertActionCost':    Text = default.strDoneCovertActionCost; break;
	case 'ClearCovertAction':   Text = default.strDoneClearCovertAction; break;
	case 'LaunchCovertAction':  Text = default.strDoneLaunchCovertAction; break;
	case 'BondSoldiers':    Text = default.strDoneBondSoldiers; break;
	case 'StopTraining':    Text = default.strDoneStopTraining; break;
	case 'CancelProject':   Text = default.strDoneCancelProject; break;
	case 'PlaceCard':       Text = default.strDonePlaceCard; break;
	case 'RemoveCard':      Text = default.strDoneRemoveCard; break;
	case 'RevealDarkEvent': Text = default.strDoneRevealDarkEvent; break;
	case 'EquipItem':       Text = default.strDoneEquipItem; break;
	case 'UnequipItem':     Text = default.strDoneUnequipItem; break;
	case 'StripGear':       Text = default.strDoneStripGear; break;
	case 'ResetEquipment':  Text = default.strDoneResetEquipment; break;
	case 'InstallPCS':      Text = default.strDoneInstallPCS; break;
	case 'RemovePCS':       Text = default.strDoneRemovePCS; break;
	case 'WeaponUpgrade':   Text = default.strDoneWeaponUpgrade; break;
	case 'WeaponCustomize': Text = default.strDoneWeaponCustomize; break;
	case 'UnitCustomize':   Text = default.strDoneUnitCustomize; break;
	case 'PromoteSoldier':  Text = default.strDonePromoteSoldier; break;
	case 'RankUp':          Text = default.strDoneRankUp; break;
	// Only a mark in the campaign: no banner.
	case 'SeenHeroPromotion':   return "";
	case 'RecruitSoldier':  Text = default.strDoneRecruitSoldier; break;
	case 'DismissSoldier':  Text = default.strDoneDismissSoldier; break;
	case 'Scan':            Text = default.strDoneScan; break;
	case 'FlyTo':           Text = default.strDoneFlyTo; break;
	case 'MakeContact':     Text = default.strDoneMakeContact; break;
	case 'BuildOutpost':    Text = default.strDoneBuildOutpost; break;
	case 'BlackMarketSell': Text = default.strDoneBlackMarketSell; break;
	case 'ResistanceGood':  Text = default.strDoneResistanceGood; break;
	case 'CancelProvingGround': Text = default.strDoneCancelProvingGround; break;
	case 'MoveBuildQueue':  Text = default.strDoneMoveBuildQueue; break;
	case 'SquadSlot':       Text = default.strDoneSquadSlot; break;
	default:                return Label;
	}
	return Repl(Text, "%WHAT", Label);
}

/// Client: why the host refused, for the notice. %PLAYER is filled in by the caller.
static function string ReasonText(name Reason)
{
	switch (Reason)
	{
	case 'NotAvailable':    return default.strReasonNotAvailable;
	case 'CannotAfford':    return default.strReasonCannotAfford;
	case 'Busy':            return default.strReasonBusy;
	case 'NoPower':         return default.strReasonNoPower;
	case 'NoStaff':         return default.strReasonNoStaff;
	case 'SlotTaken':       return default.strReasonSlotTaken;
	case 'CannotMove':      return default.strReasonCannotMove;
	case 'OrdersClosed':    return default.strReasonOrdersClosed;
	case 'HostNotReady':    return default.strReasonHostNotReady;
	case 'CannotEquip':     return default.strReasonCannotEquip;
	case 'SoldierInUse':    return default.strReasonSoldierInUse;
	case 'NotOnGeoscape':   return default.strReasonNotOnGeoscape;
	case 'HostBusy':        return default.strReasonHostBusy;
	case 'InFlight':        return default.strReasonInFlight;
	case 'WaitsForGeoscape':    return default.strReasonWaitsForGeoscape;
	case 'HostFlewFirst':   return default.strReasonHostFlewFirst;
	case 'MissionHostOnly': return default.strReasonMissionHostOnly;
	case 'NotInRegion': return default.strReasonNotInRegion;
	case 'MissionInProgress':   return default.strReasonMissionInProgress;
	case 'BothPlayersMission':  return default.strReasonBothPlayersMission;
	case 'SquadChanged':    return default.strReasonSquadChanged;
	case 'TryAgain':        return default.strReasonTryAgain;
	case 'NotDuringMission':    return default.strReasonNotDuringMission;
	case 'SoldierOnMission':    return default.strReasonSoldierOnMission;
	case 'MadeMeanwhile':   return default.strReasonMadeMeanwhile;
	case 'NotConnected':    return default.strReasonNotConnected;
	case 'SquadSelectClosed':   return default.strReasonSquadSelectClosed;
	case 'NotYourPlace':    return default.strReasonNotYourPlace;
	case 'AlreadyInSquad':  return default.strReasonAlreadyInSquad;
	case 'PlaceChanged':    return default.strReasonPlaceChanged;
	default:                return default.strReasonUnknown;
	}
}

/// CMD_REQUEST: id, kind, base index, object, template, unit, pair unit, old unit, ghost,
/// index, second index, flag, card, then the number of values and the values.
static function Write(const out CoopRequest Request, out array<byte> Data)
{
	local int i;

	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Request.Id, Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Request.Kind), Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Request.BaseIndex, Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Request.ObjectID, Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_String(string(Request.TemplateName), Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Request.UnitID, Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Request.PairUnitID, Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Request.OldID, Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(Request.bGhost, Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Request.Index, Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Request.Index2, Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Bool(Request.bFlag, Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Request.CardID, Data);
	class'XComGameStateNetworkManager'.static.AddCommandParam_Int(Request.Values.Length, Data);
	for (i = 0; i < Request.Values.Length; i++)
	{
		class'XComGameStateNetworkManager'.static.AddCommandParam_String(Request.Values[i], Data);
	}
}

/// Reads what Write wrote. Data is consumed. False if it is cut short.
static function bool Read(out array<byte> Data, out CoopRequest Request)
{
	local int Count, i;

	Request.Values.Length = 0;
	if (Data.Length == 0) return false;
	Request.Id = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Data);
	if (Data.Length == 0) return false;
	Request.Kind = name(class'XComGameStateNetworkManager'.static.GetCommandParam_String(Data));
	if (Data.Length == 0) return false;
	Request.BaseIndex = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Data);
	if (Data.Length == 0) return false;
	Request.ObjectID = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Data);
	if (Data.Length == 0) return false;
	Request.TemplateName = name(class'XComGameStateNetworkManager'.static.GetCommandParam_String(Data));
	if (Data.Length == 0) return false;
	Request.UnitID = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Data);
	if (Data.Length == 0) return false;
	Request.PairUnitID = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Data);
	if (Data.Length == 0) return false;
	Request.OldID = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Data);
	if (Data.Length == 0) return false;
	Request.bGhost = class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(Data);
	if (Data.Length == 0) return false;
	Request.Index = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Data);
	if (Data.Length == 0) return false;
	Request.Index2 = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Data);
	if (Data.Length == 0) return false;
	Request.bFlag = class'XComGameStateNetworkManager'.static.GetCommandParam_Bool(Data);
	if (Data.Length == 0) return false;
	Request.CardID = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Data);
	if (Data.Length == 0) return false;
	Count = class'XComGameStateNetworkManager'.static.GetCommandParam_Int(Data);
	for (i = 0; i < Count; i++)
	{
		if (Data.Length == 0) return false;
		Request.Values.AddItem(class'XComGameStateNetworkManager'.static.GetCommandParam_String(Data));
	}
	return true;
}

static function XComGameState_HeadquartersXCom GetXComHQ()
{
	return XComGameState_HeadquartersXCom(`XCOMHISTORY.GetSingleGameStateObjectForClass(class'XComGameState_HeadquartersXCom'));
}
