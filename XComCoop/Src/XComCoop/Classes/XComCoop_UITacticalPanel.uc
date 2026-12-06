//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UITacticalPanel.uc
//  PURPOSE: Phase 5: the co-op panel in a mission, at the left edge of the tactical HUD.
//
//           Client: a line that says what is going on (your orders, the enemy's turn, who is
//           ready to end the turn), one button per soldier of this player's, and END TURN.
//           The game's own ways to change soldier (Tab, clicking one) and its End Turn do not
//           work while a client gives orders (XComCoop_WatchReplayMgr: the tutorial hook, and
//           the client's rules run no turn), so these buttons do it. The console commands
//           CoopSoldier and CoopEndTurn do the same.
//           Host: the line only (which soldiers are the other player's, who is ready).
//
//           All of it comes from XComCoop_Session.TacticalPanelInfo. The panel belongs to the
//           tactical HUD and asks the session with its own timer; the session keeps no reference
//           to it and makes it by looking the HUD up (XComCoop_Session.EnsureTacticalPanel).
//           It takes no keyboard or controller input (not navigable), so nothing the HUD does
//           with keys changes.
//---------------------------------------------------------------------------------------
class XComCoop_UITacticalPanel extends UIPanel dependson(XComCoop_Session);

// Layout in pixels (screen layout, not gameplay settings).
const PANEL_NAME = 'XComCoopTacticalPanel';
const PANEL_X = 20;
// From the middle of the left edge.
const PANEL_Y = -170;
const PANEL_WIDTH = 400;
const PADDING = 10;
const STATUS_HEIGHT = 78;
const BUTTON_STEP = 36;
const END_TURN_GAP = 10;
// More soldiers than this have no button (CoopSoldier still reaches them).
const MAX_SOLDIER_BUTTONS = 8;

var UIBGBox BG;
var UIText StatusText;
var array<UIButton> SoldierButtons;
// The soldier each button stands for, in the same order.
var array<int> ButtonUnitIDs;
var UIButton EndTurnButton;
// What was last drawn; the panel only draws again when that changes.
var string LastDrawn;

var localized string strEndTurn;
var localized string strEndTurnReady;

simulated function XComCoop_UITacticalPanel InitTacticalPanel()
{
	InitPanel(PANEL_NAME);
	SetAnchor(class'UIUtilities'.const.ANCHOR_MIDDLE_LEFT);
	SetPosition(PANEL_X, PANEL_Y);

	BG = Spawn(class'UIBGBox', self).InitBG('BG', 0, 0, PANEL_WIDTH, STATUS_HEIGHT);
	BG.DisableNavigation();

	StatusText = Spawn(class'UIText', self).InitText('Status');
	StatusText.SetPosition(PADDING, PADDING);
	StatusText.SetSize(PANEL_WIDTH - 2 * PADDING, STATUS_HEIGHT - PADDING);
	StatusText.DisableNavigation();

	EndTurnButton = Spawn(class'UIButton', self).InitButton('EndTurn', strEndTurn, OnEndTurnClicked);
	EndTurnButton.DisableNavigation();
	EndTurnButton.Hide();

	Hide();
	SetTimer(class'XComCoop_Config'.default.TacticalPanelRefreshSeconds, true, nameof(Poll));
	return self;
}

/// Asks the session what to show, and draws it when it changed.
simulated function Poll()
{
	local XComCoop_Session Session;
	local array<int> IDs;
	local array<string> Labels;
	local UIButton Button;
	local string Status, Drawn;
	local int ActiveID, EndTurnState, i, NextY;

	Session = class'XComCoop_Session'.static.Get();
	if (!Session.TacticalPanelInfo(Status, IDs, ActiveID, EndTurnState))
	{
		if (bIsVisible)
		{
			Hide();
		}
		LastDrawn = "";
		return;
	}
	if (IDs.Length > MAX_SOLDIER_BUTTONS)
	{
		IDs.Length = MAX_SOLDIER_BUTTONS;
	}
	Drawn = Status $ "|" $ ActiveID $ "|" $ EndTurnState;
	for (i = 0; i < IDs.Length; i++)
	{
		Labels.AddItem(Session.PanelSoldierLabel(IDs[i]));
		Drawn $= "|" $ IDs[i] $ ":" $ Labels[i];
	}
	if (!bIsVisible)
	{
		Show();
	}
	if (Drawn == LastDrawn)
	{
		return;
	}
	LastDrawn = Drawn;

	StatusText.SetHtmlText(Status);
	NextY = STATUS_HEIGHT;
	ButtonUnitIDs = IDs;
	for (i = 0; i < IDs.Length; i++)
	{
		if (i >= SoldierButtons.Length)
		{
			Button = Spawn(class'UIButton', self).InitButton(name("Soldier" $ i), Labels[i], OnSoldierClicked);
			Button.DisableNavigation();
			SoldierButtons.AddItem(Button);
		}
		SoldierButtons[i].SetText(Labels[i]);
		SoldierButtons[i].SetSelected(IDs[i] == ActiveID);
		SoldierButtons[i].SetPosition(PADDING, NextY);
		SoldierButtons[i].Show();
		NextY += BUTTON_STEP;
	}
	for (i = IDs.Length; i < SoldierButtons.Length; i++)
	{
		SoldierButtons[i].Hide();
	}
	if (EndTurnState == 0)
	{
		EndTurnButton.Hide();
	}
	else
	{
		NextY += END_TURN_GAP;
		EndTurnButton.SetText(EndTurnState == 2 ? strEndTurnReady : strEndTurn);
		EndTurnButton.SetDisabled(EndTurnState == 2);
		EndTurnButton.SetPosition(PADDING, NextY);
		EndTurnButton.Show();
		NextY += BUTTON_STEP;
	}
	BG.SetSize(PANEL_WIDTH, NextY + PADDING);
}

simulated function OnSoldierClicked(UIButton Button)
{
	local int i;

	i = SoldierButtons.Find(Button);
	if (i != INDEX_NONE && i < ButtonUnitIDs.Length)
	{
		class'XComCoop_Session'.static.Get().PanelSelectSoldier(ButtonUnitIDs[i]);
		// The selection shows at the next poll.
		LastDrawn = "";
	}
}

simulated function OnEndTurnClicked(UIButton Button)
{
	class'XComCoop_Session'.static.Get().RequestEndTurn();
	LastDrawn = "";
}

defaultproperties
{
	// Not part of the HUD's keyboard and controller navigation.
	bIsNavigable = false
}
