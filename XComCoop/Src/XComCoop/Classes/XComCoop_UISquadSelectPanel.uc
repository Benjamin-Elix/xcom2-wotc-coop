//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UISquadSelectPanel.uc
//  PURPOSE: Phase 5, step 6: the co-op lines at the top of squad select while the squad is
//           chosen together, on the host's squad select (the game's own screen) and on the
//           client's copy of it (XComCoop_UISquadSelect).
//
//           Host: whose soldiers stand in the other player's places, and whether that player
//           has pressed READY. Client: which soldiers are its own, and that the host launches.
//
//           The panel belongs to the squad select screen and asks the session with its own
//           timer (XComCoop_Session.SquadSelectPanelInfo); the session keeps no reference to it
//           and makes it by name (XComCoop_Session.EnsureSquadSelectPanel). On the host the same
//           timer lets the session look at the screen it sits on (SquadSelectTick): the list of
//           the client's soldiers, the launch, and the lock on the client's places. It takes no
//           keyboard or controller input (not navigable).
//
//           The same timer puts a name over each place in the line-up (UpdatePlaceTags): whose place
//           it is, and whether the other player is equipping the soldier there
//           (XComCoop_Session.SquadPlaceTag). The names are children of the screen's own places,
//           found again by name each time.
//---------------------------------------------------------------------------------------
class XComCoop_UISquadSelectPanel extends UIPanel dependson(XComCoop_Session);

// Layout in pixels (screen layout, not gameplay settings).
const PANEL_NAME = 'XComCoopSquadSelectPanel';
const PANEL_WIDTH = 760;
// From the top, under the together button (XComCoop_Session.TOGETHER_BUTTON_Y).
const PANEL_Y = 108;
const PANEL_HEIGHT = 66;
const PADDING = 10;
// The name over a place: its name as a child of the place, and how far above the place it stands.
const TAG_NAME = 'XComCoopPlaceTag';
const TAG_Y = -30;
const TAG_HEIGHT = 28;

var UIBGBox BG;
var UIText StatusText;
// What was last drawn; the panel only draws again when that changes.
var string LastDrawn;

simulated function XComCoop_UISquadSelectPanel InitSquadSelectPanel()
{
	InitPanel(PANEL_NAME);
	AnchorTopCenter();
	SetPosition(-PANEL_WIDTH / 2, PANEL_Y);

	BG = Spawn(class'UIBGBox', self).InitBG('BG', 0, 0, PANEL_WIDTH, PANEL_HEIGHT);
	BG.DisableNavigation();

	StatusText = Spawn(class'UIText', self).InitText('Status');
	StatusText.SetPosition(PADDING, PADDING);
	StatusText.SetSize(PANEL_WIDTH - 2 * PADDING, PANEL_HEIGHT - PADDING);
	StatusText.DisableNavigation();

	Hide();
	SetTimer(class'XComCoop_Config'.default.SquadSelectPanelRefreshSeconds, true, nameof(Poll));
	return self;
}

/// Asks the session what to show, and draws it when it changed.
simulated function Poll()
{
	local XComCoop_Session Session;
	local string Status;

	Session = class'XComCoop_Session'.static.Get();
	// Host: the client's soldiers, the launch, the lock on the client's places.
	Session.SquadSelectTick(UISquadSelect(Screen));
	if (!Session.SquadSelectPanelInfo(Status))
	{
		if (bIsVisible)
		{
			Hide();
		}
		LastDrawn = "";
		return;
	}
	if (!bIsVisible)
	{
		Show();
	}
	if (Status != LastDrawn)
	{
		LastDrawn = Status;
		StatusText.SetHtmlText(Status);
	}
	UpdatePlaceTags(Session);
}

/// The name over each place of the line-up (XComCoop_Session.SquadPlaceTag), drawn only when it changed.
simulated function UpdatePlaceTags(XComCoop_Session Session)
{
	local UISquadSelect SquadSelect;
	local UISquadSelect_ListItem ListItem;
	local UIText PlaceTag;
	local string Text;
	local int i;

	SquadSelect = UISquadSelect(Screen);
	if (SquadSelect == none || SquadSelect.m_kSlotList == none)
	{
		return;
	}
	for (i = 0; i < SquadSelect.m_kSlotList.ItemCount; i++)
	{
		ListItem = UISquadSelect_ListItem(SquadSelect.m_kSlotList.GetItem(i));
		if (ListItem == none || !ListItem.bIsInited)
		{
			continue;
		}
		Text = (ListItem.bIsVisible && !ListItem.bDisabled) ? Session.SquadPlaceTag(ListItem.SlotIndex) : "";
		PlaceTag = UIText(ListItem.GetChildByName(TAG_NAME, false));
		if (Text == "")
		{
			if (PlaceTag != none && PlaceTag.bIsVisible)
			{
				PlaceTag.Hide();
			}
			continue;
		}
		Text = class'UIUtilities_Text'.static.AlignCenter(Text);
		if (PlaceTag == none)
		{
			PlaceTag = ListItem.Spawn(class'UIText', ListItem);
			PlaceTag.InitText(TAG_NAME);
			PlaceTag.SetPosition(0, TAG_Y);
			PlaceTag.SetSize(ListItem.Width, TAG_HEIGHT);
			PlaceTag.DisableNavigation();
		}
		if (PlaceTag.Text != Text)
		{
			PlaceTag.SetHtmlText(Text);
		}
		if (!PlaceTag.bIsVisible)
		{
			PlaceTag.Show();
		}
	}
}

defaultproperties
{
	// Not part of the screen's keyboard and controller navigation.
	bIsNavigable = false
}
