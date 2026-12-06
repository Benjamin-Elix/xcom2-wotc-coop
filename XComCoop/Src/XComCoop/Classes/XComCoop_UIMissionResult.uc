//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UIMissionResult.uc
//  PURPOSE: Phase 5: how the host's mission ended, on the client's screen.
//
//           The host gets the game's own end of a mission: the summary, or "mission failed"
//           when the squad is lost. The client's game only shows the host's mission and ends
//           nothing itself, so it stood in a battlefield where nothing moved, with a banner that
//           was gone after a few seconds, until the host was back on the Avenger. On 05.12.2026
//           the client's player took that for the game being stuck.
//           This box stays up from the moment the mission's last frames have been shown until
//           the map is left: the result in the game's own words (UIMissionSummary's, so in the
//           player's language), and what happens next.
//
//           It belongs to the tactical HUD and goes with it. The session makes it by looking the
//           HUD up and keeps no reference to it (XComCoop_Session.ShowMissionResult). It takes no
//           input.
//---------------------------------------------------------------------------------------
class XComCoop_UIMissionResult extends UIPanel;

// Layout in pixels (screen layout, not gameplay settings).
const PANEL_NAME = 'XComCoopMissionResult';
const PANEL_WIDTH = 760;
const PANEL_HEIGHT = 170;
// From the top of the screen, in the middle.
const PANEL_Y = 180;
const PADDING = 20;
const TITLE_HEIGHT = 64;
const TITLE_FONT_SIZE = 44;
const BODY_FONT_SIZE = 22;

var UIBGBox BG;
var UIText TitleText;
var UIText BodyText;

/// TitleState: the colour of the title, one of the game's EUIState values.
simulated function XComCoop_UIMissionResult InitMissionResult(string Title, string Body, int TitleState)
{
	InitPanel(PANEL_NAME);
	SetAnchor(class'UIUtilities'.const.ANCHOR_TOP_CENTER);
	SetPosition(-PANEL_WIDTH / 2, PANEL_Y);

	BG = Spawn(class'UIBGBox', self).InitBG('BG', 0, 0, PANEL_WIDTH, PANEL_HEIGHT);
	BG.DisableNavigation();

	TitleText = Spawn(class'UIText', self).InitText('Title');
	TitleText.SetPosition(PADDING, PADDING);
	TitleText.SetSize(PANEL_WIDTH - 2 * PADDING, TITLE_HEIGHT);
	TitleText.SetHtmlText(class'UIUtilities_Text'.static.AlignCenter(
		class'UIUtilities_Text'.static.GetColoredText(Title, TitleState, TITLE_FONT_SIZE)));
	TitleText.DisableNavigation();

	BodyText = Spawn(class'UIText', self).InitText('Body');
	BodyText.SetPosition(PADDING, PADDING + TITLE_HEIGHT);
	BodyText.SetSize(PANEL_WIDTH - 2 * PADDING, PANEL_HEIGHT - TITLE_HEIGHT - 2 * PADDING);
	BodyText.SetHtmlText(class'UIUtilities_Text'.static.AlignCenter(
		class'UIUtilities_Text'.static.GetColoredText(Body, eUIState_Normal, BODY_FONT_SIZE)));
	BodyText.DisableNavigation();
	return self;
}

defaultproperties
{
	// Not part of the HUD's keyboard and controller navigation.
	bIsNavigable = false
}
