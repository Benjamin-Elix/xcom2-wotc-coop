//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UISquadSelect.uc
//  PURPOSE: Phase 5, step 6: the client's copy of the host's squad select (DESIGN.md, phase 5).
//
//           When the host chooses the squad for a mission for both players, the client's game
//           opens this screen (XComCoop_Session.TryOpenSquadSelectCopy). It is the game's own
//           squad select, with the soldiers walking up and the same line-up, showing the squad
//           as the host's campaign has it. The right side of the line-up is this player's: those
//           places it fills, empties and equips. The left side is the host's and is locked here
//           (XComCoop_Session.IsMySquadSlot). The host launches; this screen has READY instead.
//
//           The game's squad select works on the campaign directly: it fills the squad, clears
//           backpacks, and keeps a change to the headquarters ready to store (UpdateState). Here
//           the campaign is the host's, so everything that writes is replaced:
//           - Opening and redrawing read only (InitScreen, UpdateData). The host's game has
//             done what the game does when squad select opens.
//           - A place filled or emptied (ChangeSlot) is a game state of this game's own with a
//             name of its own. The session finds it like any other action of the client's player,
//             sends it to the host as a request ('SquadSlot') and keeps it until the host's
//             version comes with the mirroring, so nothing blinks.
//           - The soldier's screens opened from here (Armory, loadout) are the game's own; what
//             the player does there goes to the host as it does from the Avenger.
//           - Nothing is launched from here, and backing out leaves the mission alone
//             (CloseScreen, GoToGeoscape).
//
//           The session keeps no reference to this screen: it looks it up when the host's update
//           has changed the squad (RefreshFromCampaign) or the host's squad select is gone
//           (CloseForHost).
//---------------------------------------------------------------------------------------
class XComCoop_UISquadSelect extends UISquadSelect dependson(XComCoop_Session);

// The squad and how its soldiers look, as last drawn with their figures (RefreshFromCampaign).
var string LastSquadSignature;
// CloseScreen has run: the walk away plays, or its fallback timer waits.
var bool bClosing;
// The host launched the mission (CloseForLaunch): the soldiers walk to the Skyranger, and the Geoscape
// comes next.
var bool bLaunchedByHost;

// The READY button: the small line and the large one, before and after it is pressed.
var localized string strReadyOffTitle;
var localized string strReadyOff;
var localized string strReadyOnTitle;
var localized string strReadyOn;

// --- Opening ------------------------------------------------------------------------------------

/// UISquadSelect.InitScreen without what writes to the campaign: no events, no squad fitted to the
/// mission, no squad filled in. The host's game did all of that when its squad select opened.
simulated function InitScreen(XComPlayerController InitController, UIMovie InitMovie, optional name InitName)
{
	local int ListX, ListWidth;

	super(UIScreen).InitScreen(InitController, InitMovie, InitName);

	Navigator.HorizontalNavigation = true;

	m_kMissionInfo = Spawn(class'UISquadSelectMissionInfo', self).InitMissionInfo();
	m_kPawnMgr = Spawn(class'UIPawnMgr', Owner);

	XComHQ = class'UIUtilities_Strategy'.static.GetXComHQ();
	SoldierSlotCount = class'X2StrategyGameRulesetDataStructures'.static.GetMaxSoldiersAllowedOnMission(GetMissionState());
	// One squad: a mission that takes several is the host's alone to choose (Session.ShareSquadSelect).
	SquadCount = 1;
	SquadMinimums.Length = 0;
	SquadMinimums.AddItem(1);
	if (SoldierSlotCount > MaxDisplayedSlots)
	{
		SoldierSlotCount = MaxDisplayedSlots;
	}

	ListWidth = GetTotalSlots() * (class'UISquadSelect_ListItem'.default.width + LIST_ITEM_PADDING);
	ListX = Clamp((Movie.UI_RES_X / 2) - (ListWidth / 2), 10, Movie.UI_RES_X / 2);

	m_kSlotList = Spawn(class'UIList_SquadEditor', self);
	m_kSlotList.InitList('', ListX, -435, Movie.UI_RES_X - 20, 310, true).AnchorBottomLeft();
	m_kSlotList.itemPadding = LIST_ITEM_PADDING;

	`XSTRATEGYSOUNDMGR.PlaySquadSelectMusic();

	bDisableEdit = false;
	bDisableDismiss = false;
	bDisableLoadout = false;

	// Make sure the kismet variables are up to date
	WorldInfo.MyKismetVariableMgr.RebuildVariableMap();

	UpdateData();
	UpdateNavHelp();
	UpdateMissionInfo();
	UpdateSitRep();
	CreateOrUpdateLaunchButton();
	class'XComCoop_Session'.static.Get().EnsureSquadSelectPanel(self);

	// As the game: a moment for the soldiers' figures before they walk up.
	SetTimer(0.1f, false, nameof(StartPreMissionCinematic));
	XComHeadquartersController(`HQPRES.Owner).SetInputState('None');
	// The screen is hidden while the soldiers walk up, and takes all input meanwhile.
	SetTimer(class'XComCoop_Config'.default.SquadSelectWalkupSeconds, false, nameof(EnsureShown));
}

/// The screen is shown by an event at the end of the soldiers' walk up ('PreM_LineupUI', and only if
/// this screen is on top just then). Hidden, it still takes all input, so the player could do
/// nothing at all if that event never came here. After SquadSelectWalkupSeconds it shows anyway,
/// the way the event shows it.
simulated function EnsureShown()
{
	local UISquadSelect_ListItem ListItem;
	local int i, j;

	if (bReceivedWalkupEvent || bClosing)
	{
		return;
	}
	`log("XComCoop_UISquadSelect: the walk up never showed the screen; showing it now",, 'XComCoop');
	bReceivedWalkupEvent = true;
	Show();
	UpdateNavHelp();
	for (i = 0; i < SlotListOrder.Length; ++i)
	{
		for (j = 0; j < m_kSlotList.ItemCount; ++j)
		{
			ListItem = UISquadSelect_ListItem(m_kSlotList.GetItem(j));
			if (ListItem != none && ListItem.bIsVisible && ListItem.SlotIndex == SlotListOrder[i])
			{
				ListItem.AnimateIn(float(i));
			}
		}
	}
	GotoState('Cinematic_PawnsIdling');
}

/// The mission's name, objective and reward; not the event the game sends for one kind of mission
/// (the host's game sent it).
simulated function UpdateMissionInfo()
{
	local GeneratedMissionData MissionData;
	local XComGameState_MissionSite MissionState;

	MissionData = XComHQ.GetGeneratedMissionData(XComHQ.MissionRef.ObjectID);
	MissionState = GetMissionState();
	if (MissionState == none)
	{
		return;
	}
	m_kMissionInfo.UpdateData(MissionData.BattleOpName,
		MissionState.GetMissionObjectiveText(),
		MissionState.GetMissionDifficultyLabel(),
		MissionState.GetRewardAmountString());
}

/// The notices the game raises once the soldiers have walked up (wounded soldiers allowed, the
/// stronghold warning) are the host's to answer.
function CheckForWalkupAlerts()
{
}

// --- Drawing ------------------------------------------------------------------------------------

/// The squad as the campaign has it: the host's version, with this player's own change on top while
/// one is on its way to the host. Nothing is filled in, cleared or stored here.
simulated function UpdateData(optional bool bFillSquad)
{
	XComHQ = class'UIUtilities_Strategy'.static.GetXComHQ();
	UpdateState = none;
	PendingSoldier.ObjectID = 0;
	if (XComHQ == none || m_kSlotList == none)
	{
		return;
	}
	DrawSlots(true);
	bDirty = false;
	LastSquadSignature = SquadSignature();
}

/// The places of the line-up, in the order on screen, and with bFigures the soldiers standing in
/// them. A place that is the host's is locked: no edit, no dismiss, no loadout.
simulated function DrawSlots(bool bFigures)
{
	local XComCoop_Session Session;
	local UISquadSelect_ListItem ListItem;
	local int SlotIndex, SquadIndex, ListItemIndex;
	local bool bLocked;

	Session = class'XComCoop_Session'.static.Get();
	if (bFigures)
	{
		ClearPawns();
	}

	// Add slots in the list if necessary.
	while (m_kSlotList.ItemCount < GetTotalSlots())
	{
		m_kSlotList.CreateItem(class'UISquadSelect_ListItem').InitPanel();
	}

	ListItemIndex = 0;

	// As the game: the first and last places are shown disabled until their upgrades are bought,
	// and one is added and hidden to keep the list in line with the figures.
	if (ShowExtraSlot1() && !UnlockedExtraSlot1())
	{
		UISquadSelect_ListItem(m_kSlotList.GetItem(ListItemIndex++)).DisableSlot();
	}
	if (ShowExtraSlot2() && !UnlockedExtraSlot2())
	{
		UISquadSelect_ListItem(m_kSlotList.GetItem(m_kSlotList.ItemCount - 1)).DisableSlot();
	}
	if (ShowExtraSlot1() && !ShowExtraSlot2())
	{
		UISquadSelect_ListItem(m_kSlotList.GetItem(m_kSlotList.ItemCount - 1)).Hide();
	}

	if (bFigures)
	{
		UnitPawns.Length = SoldierSlotCount;
	}
	for (SlotIndex = 0; SlotIndex < SlotListOrder.Length; ++SlotIndex)
	{
		SquadIndex = SlotListOrder[SlotIndex];

		// The slot list may hold more places than this mission has.
		if (SquadIndex >= SoldierSlotCount)
		{
			continue;
		}
		if (bFigures)
		{
			if (SquadIndex < XComHQ.Squad.Length && XComHQ.Squad[SquadIndex].ObjectID > 0)
			{
				UnitPawns[SquadIndex] = CreatePawn(XComHQ.Squad[SquadIndex], SquadIndex);
			}
			else
			{
				UnitPawns[SquadIndex] = none;
			}
		}
		ListItem = UISquadSelect_ListItem(m_kSlotList.GetItem(ListItemIndex));
		if (ListItem != none)
		{
			bLocked = !Session.IsMySquadSlot(SquadIndex);
			ListItem.UpdateData(SquadIndex, bLocked, bLocked, bLocked);
		}
		++ListItemIndex;
	}
}

/// Who stands where, and how each soldier looks (XComCoop_Session.UnitLookSignature: the soldier and
/// what shows of its equipment).
simulated function string SquadSignature()
{
	local XComGameState_HeadquartersXCom HQ;
	local XComGameState_Unit Unit;
	local string Signature;
	local int i;

	HQ = class'UIUtilities_Strategy'.static.GetXComHQ();
	if (HQ == none)
	{
		return "";
	}
	for (i = 0; i < SoldierSlotCount; i++)
	{
		Signature $= "|";
		if (i < HQ.Squad.Length && HQ.Squad[i].ObjectID > 0)
		{
			Unit = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(HQ.Squad[i].ObjectID));
			if (Unit != none)
			{
				Signature $= class'XComCoop_Session'.static.UnitLookSignature(Unit);
			}
		}
	}
	return Signature;
}

/// The session (RefreshOpenScreen), after an update from the host or after one of this player's own
/// changes went again: the squad as the campaign has it now. The soldiers' figures only when the
/// squad or a soldier's look changed; making them again blinks.
simulated function RefreshFromCampaign()
{
	if (bClosing || m_kSlotList == none)
	{
		return;
	}
	if (SquadSignature() != LastSquadSignature)
	{
		UpdateData();
	}
	else
	{
		XComHQ = class'UIUtilities_Strategy'.static.GetXComHQ();
		if (XComHQ != none)
		{
			DrawSlots(false);
		}
	}
	UpdateNavHelp();
}

/// The game's own asks the change it keeps ready; there is none here.
function bool IsUnitOnSquad(StateObjectReference UnitRef)
{
	local int i;

	if (XComHQ == none)
	{
		return false;
	}
	for (i = 0; i < XComHQ.Squad.Length; i++)
	{
		if (XComHQ.Squad[i].ObjectID == UnitRef.ObjectID)
		{
			return true;
		}
	}
	return false;
}

// --- What the game's squad select writes ---------------------------------------------------------

/// The game keeps a change to the headquarters ready here. This screen keeps none: it reads.
simulated function CreatePendingStates()
{
	XComHQ = class'UIUtilities_Strategy'.static.GetXComHQ();
	UpdateState = none;
}

/// Nothing is kept ready, so nothing is stored (the game calls this whenever the screen loses focus).
simulated function StoreGameStateChanges()
{
	PendingSoldier.ObjectID = 0;
	UpdateState = none;
}

/// A soldier into the selected place, or out of it (no soldier given): the list of soldiers and a
/// place's DISMISS call this. Only this player's own places. The change is a game state of this
/// game's own; the session sends it to the host as a request and keeps it until the host's version
/// of the squad comes (XComCoop_Requests.RecognizeSquadSlot, Session.RollbackLocalChanges).
simulated function ChangeSlot(optional StateObjectReference UnitRef)
{
	local XComCoop_Session Session;
	local XComGameState NewGameState;
	local XComGameState_HeadquartersXCom NewHQ;
	local int i;

	Session = class'XComCoop_Session'.static.Get();
	if (bClosing || !Session.IsMySquadSlot(m_iSelectedSlot))
	{
		// The host's place; an empty one still offers the list of soldiers.
		class'UIUtilities_Sound'.static.PlayNegativeSound();
		Session.ShowBanner(Session.strSquadSelectTitle, Repl(Session.strSquadSelectNotYourPlace, "%PLAYER", Session.OtherName()), eUIState_Warning);
		return;
	}
	XComHQ = class'UIUtilities_Strategy'.static.GetXComHQ();
	if (XComHQ == none)
	{
		return;
	}
	if (m_iSelectedSlot < XComHQ.Squad.Length && XComHQ.Squad[m_iSelectedSlot].ObjectID == UnitRef.ObjectID)
	{
		return;
	}
	if (UnitRef.ObjectID != 0)
	{
		for (i = 0; i < XComHQ.Squad.Length; i++)
		{
			if (XComHQ.Squad[i].ObjectID == UnitRef.ObjectID)
			{
				// Already in the squad, in another place.
				class'UIUtilities_Sound'.static.PlayNegativeSound();
				return;
			}
		}
	}

	NewGameState = class'XComGameStateContext_ChangeContainer'.static.CreateChangeState(class'XComCoop_Requests'.const.SQUAD_SLOT_CHANGE);
	NewHQ = XComGameState_HeadquartersXCom(NewGameState.ModifyStateObject(class'XComGameState_HeadquartersXCom', XComHQ.ObjectID));
	if (NewHQ.Squad.Length <= m_iSelectedSlot)
	{
		NewHQ.Squad.Length = m_iSelectedSlot + 1;
	}
	NewHQ.Squad[m_iSelectedSlot] = UnitRef;
	`GAMERULES.SubmitGameState(NewGameState);

	// The session sends it at its next look (MirrorGuard, within MirrorGuardSeconds). Not from here:
	// this runs inside the click of the list of soldiers, which the session may redraw.
	UpdateData();
	Movie.Pres.PlayUISound(eSUISound_MenuSelect);
}

// --- What only the host does ---------------------------------------------------------------------

simulated function bool CanLaunchMission()
{
	return false;
}

simulated function OnLaunchMission(UIButton Button)
{
}

simulated function OnNextSquad(UIButton Button)
{
}

simulated function OnSimCombat()
{
}

// The three "make available" buttons and the recovery boost change every soldier of the crew at
// once; they stay with the host's squad select.
simulated function OnManageEquipmentPressed()
{
}

simulated function OnStripItems()
{
}

simulated function OnStripGear()
{
}

simulated function OnStripWeapons()
{
}

simulated function OnBoostSoldier()
{
}

/// Where the game has LAUNCH MISSION, this screen has READY: it tells the host that this player's
/// side of the squad is done (XComCoop_Session.ToggleSquadReady). The host launches when it wants.
function CreateOrUpdateLaunchButton()
{
	if (LaunchButton == none)
	{
		LaunchButton = Spawn(class'UILargeButton', self);
		LaunchButton.bAnimateOnInit = false;
	}
	if (class'XComCoop_Session'.static.Get().bClientSquadReady)
	{
		LaunchButton.InitLargeButton(, strReadyOn, strReadyOnTitle, OnReadyClicked);
	}
	else
	{
		LaunchButton.InitLargeButton(, strReadyOff, strReadyOffTitle, OnReadyClicked);
	}
	LaunchButton.AnchorBottomRight();
	LaunchButton.DisableNavigation();
	LaunchButton.ShowBG(true);
	LaunchButton.SetDisabled(false);
}

simulated function OnReadyClicked(UIButton Button)
{
	if (bClosing)
	{
		return;
	}
	class'XComCoop_Session'.static.Get().ToggleSquadReady();
	CreateOrUpdateLaunchButton();
	Movie.Pres.PlayUISound(eSUISound_MenuSelect);
}

/// Back, and BUILD ITEMS as on the game's own. Not the buttons that change the whole crew.
simulated function UpdateNavHelp()
{
	local UINavigationHelp NavHelp;

	if (!bIsFocused || `HQPRES == none || bClosing)
	{
		return;
	}
	NavHelp = `HQPRES.m_kAvengerHUD.NavHelp;
	NavHelp.ClearButtonHelp();
	NavHelp.AddBackButton(CloseScreen);
	if (class'XComGameState_HeadquartersXCom'.static.IsObjectiveCompleted('T0_M5_WelcomeToEngineering'))
	{
		NavHelp.AddLeftHelp(m_strBuildItems, class'UIUtilities_Input'.static.GetGamepadIconPrefix() $ class'UIUtilities_Input'.const.ICON_Y_TRIANGLE,
			OnBuildItems, false, m_strTooltipBuildItems);
	}
	NavHelp.Show();
}

// --- Closing ------------------------------------------------------------------------------------

/// Backing out here leaves the mission alone: the game's own would call the mission off, give
/// stripped equipment back and send special soldiers home. The soldiers walk away as when a squad
/// select is cancelled, and the screen goes when that is over (the event 'PreM_Exit', GoToGeoscape),
/// or after SquadSelectCloseSeconds if the event never comes.
simulated function CloseScreen()
{
	if (bClosing)
	{
		return;
	}
	bClosing = true;
	`XCOMGRI.DoRemoteEvent('PreM_Cancel');
	if (`HQPRES != none)
	{
		`HQPRES.m_kAvengerHUD.NavHelp.ClearButtonHelp();
	}
	Hide();
	SetTimer(class'XComCoop_Config'.default.SquadSelectCloseSeconds, false, nameof(GoToGeoscape));
	// The player closed it while the host still chooses: it opens again only when asked.
	class'XComCoop_Session'.static.Get().OnSquadSelectCopyClosed();
}

/// The session: the host's squad select is gone (launched, backed out of, or for the host alone
/// now), so this copy goes too, with the soldier's screens opened from it.
simulated function CloseForHost()
{
	if (bClosing)
	{
		return;
	}
	if (Movie.Stack.GetCurrentScreen() != self)
	{
		Movie.Stack.PopUntil(self);
	}
	CloseScreen();
}

/// The session: the host has launched the mission. As in the host's game (UISquadSelect.CloseScreen with
/// bLaunched): the soldiers turn and walk to the Skyranger ('PreM_GoToDeparture'), or to the Avenger's
/// defence when the mission needs no flight. The screen goes when that is over ('PreM_Exit',
/// GoToGeoscape), or after SquadSelectLaunchCloseSeconds. On 06.12.2026 the client's soldiers walked away
/// as when squad select is backed out of. Nothing of the campaign changes here: the host's game sends the
/// Skyranger.
simulated function CloseForLaunch()
{
	local XComGameState_MissionSite MissionState;

	if (bClosing)
	{
		return;
	}
	if (Movie.Stack.GetCurrentScreen() != self)
	{
		Movie.Stack.PopUntil(self);
	}
	bClosing = true;
	bLaunchedByHost = true;
	// The game's own flag for this: no input, and the camera is left alone (OnReceiveFocus).
	bLaunched = true;
	MissionState = GetMissionState();
	if (MissionState != none && MissionState.GetMissionSource() != none && !MissionState.GetMissionSource().bRequiresSkyrangerTravel)
	{
		`XCOMGRI.DoRemoteEvent('PreM_GoToAvengerDefense');
	}
	else
	{
		`XCOMGRI.DoRemoteEvent('PreM_GoToDeparture');
	}
	if (`HQPRES != none)
	{
		`HQPRES.m_kAvengerHUD.NavHelp.ClearButtonHelp();
	}
	Hide();
	SetTimer(class'XComCoop_Config'.default.SquadSelectLaunchCloseSeconds, false, nameof(GoToGeoscape));
}

/// The end of the walk away (OnRemoteEvent, 'PreM_Exit'), or the fallback timer: the screen goes.
/// Nothing of what the game's own does here to the mission (cancelled, or the Skyranger sent). After
/// the host's launch, on to the Geoscape for the Skyranger's flight (Session.FollowSkyrangerFlight).
function GoToGeoscape()
{
	local XComGameState_MissionSite MissionState;
	local bool bFlight;

	ClearTimer(nameof(GoToGeoscape));
	if (!Movie.Stack.IsInStack(self.Class))
	{
		return;
	}
	if (bLaunchedByHost)
	{
		MissionState = GetMissionState();
		bFlight = MissionState == none || MissionState.GetMissionSource() == none || MissionState.GetMissionSource().bRequiresSkyrangerTravel;
		`XCOMGRI.DoRemoteEvent('CIN_UnhideArmoryStaff');
		Movie.Stack.Pop(self);
		if (bFlight)
		{
			class'XComCoop_Session'.static.Get().FollowSkyrangerFlight();
		}
		return;
	}
	// Show the armory staff again now that this is done.
	`XCOMGRI.DoRemoteEvent('CIN_UnhideArmoryStaff');
	// The music of where this player was before.
	if (Movie.Stack.IsInStack(class'UIStrategyMap'))
	{
		`XSTRATEGYSOUNDMGR.PlayGeoscapeMusic();
	}
	else
	{
		`XSTRATEGYSOUNDMGR.PlayBaseViewMusic();
	}
	Movie.Stack.Pop(self);
}
