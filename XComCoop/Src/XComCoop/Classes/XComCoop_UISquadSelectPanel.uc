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
//---------------------------------------------------------------------------------------
class XComCoop_UISquadSelectPanel extends UIPanel dependson(XComCoop_Session);

// Layout in pixels (screen layout, not gameplay settings).
const PANEL_NAME = 'XComCoopSquadSelectPanel';
const PANEL_WIDTH = 760;
// From the top, under the together button (XComCoop_Session.TOGETHER_BUTTON_Y).
const PANEL_Y = 108;
const PANEL_HEIGHT = 66;
const PADDING = 10;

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
}

defaultproperties
{
	// Not part of the screen's keyboard and controller navigation.
	bIsNavigable = false
}
