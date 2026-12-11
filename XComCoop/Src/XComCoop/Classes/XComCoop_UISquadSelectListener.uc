//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UISquadSelectListener.uc
//  PURPOSE: Squad select in co-op. One mission at a time (DESIGN.md, chapter 4).
//
//           Client: launching a mission loads a new map and leaves the mirrored campaign, which
//           cannot be undone like other changes. Phase 4: a mission the client chose on the
//           Geoscape asks the host first (XComCoop_Session.AskForMission); while it asks or leads
//           the mission, squad select stays open. Otherwise (the host is on a mission, or the
//           mission came some other way) it closes with a message.
//           Host (phase 4): while the client leads a mission, squad select closes with a message.
//
//           Phase 5, step 4: when squad select stays open, the session adds its button for
//           "together or alone" to the screen (XComCoop_Session.OnSquadSelectOpened).
//           Step 6: the host's squad select for a mission for both players is shared with the
//           client from there (ShareSquadSelect); the client's copy of it (XComCoop_UISquadSelect)
//           is left alone here.
//
//           OnRemoved tells the session whether the squad was launched or the player backed out.
//           Keeps no reference to the screen (the listener lives for the whole game).
//
//           ScreenClass is none and the screen is cast here (CLAUDE.md). A squad select that
//           another mod put in the game's place (a class override) is a subclass. The game
//           compares ScreenClass in machine code, and modders report that such a screen does not
//           count as the class it replaced, so a listener set to class'UISquadSelect' may never
//           hear of it. The client's guard above must hold there too.
//---------------------------------------------------------------------------------------
class XComCoop_UISquadSelectListener extends UIScreenListener dependson(XComCoop_Session);

var localized string strTitle;
var localized string strText;
var localized string strHostAwayText;
var localized string strClientMissionText;

event OnInit(UIScreen Screen)
{
	local XComCoop_Session Session;

	if (UISquadSelect(Screen) == none)
	{
		return;
	}
	if (XComCoop_UISquadSelect(Screen) != none)
	{
		// Phase 5, step 6: the client's copy of the host's squad select. It asks for no mission and
		// launches none; the session opened it and closes it.
		return;
	}
	Session = class'XComCoop_Session'.static.Get();
	if (Session.bIsHost)
	{
		if (Session.bClientMission)
		{
			Screen.CloseScreen();
			Session.ShowMessage(strTitle, Repl(strClientMissionText, "%PLAYER", Session.OtherName()));
			return;
		}
		// Phase 5, step 4: together or alone, chosen here.
		Session.OnSquadSelectOpened(Screen);
		return;
	}
	// Also while the host is on a mission: the campaign here is still the host's.
	if (Session.SessionState != eCoopState_InCampaign && Session.SessionState != eCoopState_HostAway)
	{
		return;
	}
	if (Session.SessionState == eCoopState_InCampaign && !Session.bSharedSquadAsked && !Session.bMissionAsked && !Session.bLocalMission)
	{
		Session.TryAskForMission();
	}
	if (Session.SessionState == eCoopState_InCampaign && Session.bSharedSquadAsked)
	{
		// Phase 5 (06.12.2026): the player chose this mission, and its squad is chosen on the host's squad
		// select, for both (Session.AskSharedSquadSelect); this one gives way.
		Screen.CloseScreen();
		return;
	}
	if (Session.SessionState == eCoopState_InCampaign && (Session.bMissionAsked || Session.bLocalMission))
	{
		// Phase 4: the client leads (or has asked to lead) this mission. Phase 5, step 4: alone, or
		// together in the host's game, chosen here.
		Session.OnSquadSelectOpened(Screen);
		return;
	}
	Screen.CloseScreen();
	Session.ShowMessage(strTitle, Repl(Session.SessionState == eCoopState_HostAway ? strHostAwayText : strText, "%PLAYER", Session.OtherName()));
}

event OnRemoved(UIScreen Screen)
{
	local UISquadSelect SquadSelect;

	SquadSelect = UISquadSelect(Screen);
	if (SquadSelect != none && XComCoop_UISquadSelect(Screen) == none)
	{
		class'XComCoop_Session'.static.Get().OnSquadSelectRemoved(SquadSelect.bLaunched);
	}
}

defaultproperties
{
	ScreenClass = none;
}
