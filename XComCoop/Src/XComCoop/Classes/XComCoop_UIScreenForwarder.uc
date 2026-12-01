//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UIScreenForwarder.uc
//  PURPOSE: Phase 2: some moments that come once in a campaign are screens the host's game
//           pushes by itself, not popups from the queue: a faction met (or more influence
//           with it), a Chosen met, and a soldier class's intro movie. The client never saw
//           them (29.11.2026, the faction reveal). On the host this hands them to the
//           session, which sends them with the popups (XComCoop_Session.OnScreenShown); the
//           client shows its own copy (XComCoop_Session.ShowHostScreen).
//
//           The end of the month: the Resistance Report, the report on the Chosen and the
//           Dark Events (each opens the next when it closes; each comes on its own).
//           Phase 3: the Resistance Orders, when they open for changes at the end of the
//           month, and when they close again (XComCoop_Session.OnOrdersOpened/Closed).
//
//           Keeps no reference to the screen (the listener lives for the whole game).
//---------------------------------------------------------------------------------------
class XComCoop_UIScreenForwarder extends UIScreenListener;

event OnInit(UIScreen Screen)
{
	local XComCoop_Session Session;
	local UIFactionPopup FactionPopup;
	local UIChosenEncountered ChosenScreen;
	local UISoldierIntroCinematic Cinematic;
	local name ClassName;

	Session = class'XComCoop_Session'.static.Get();
	if (!Session.bIsHost)
	{
		return;
	}
	if (UIStrategyPolicy(Screen) != none)
	{
		if (UIStrategyPolicy(Screen).bResistanceReport)
		{
			Session.OnOrdersOpened();
		}
		return;
	}
	// The end of the month only: the same screens open from the Geoscape at any time too.
	if (UIResistanceReport(Screen) != none)
	{
		Session.OnScreenShown('UIResistanceReport', 0);
		return;
	}
	if (UIResistanceReport_ChosenEvents(Screen) != none)
	{
		if (!UIResistanceReport_ChosenEvents(Screen).bSimpleView)
		{
			Session.OnScreenShown('UIResistanceReport_ChosenEvents', 0);
		}
		return;
	}
	if (UIAdventOperations(Screen) != none)
	{
		if (UIAdventOperations(Screen).bResistanceReport)
		{
			Session.OnScreenShown('UIAdventOperations', 0);
		}
		return;
	}
	FactionPopup = UIFactionPopup(Screen);
	if (FactionPopup != none)
	{
		Session.OnScreenShown('UIFactionPopup', FactionPopup.FactionRef.ObjectID, FactionPopup.bInfluenceIncreased);
		return;
	}
	ChosenScreen = UIChosenEncountered(Screen);
	if (ChosenScreen != none)
	{
		Session.OnScreenShown('UIChosenEncountered', ChosenScreen.ChosenRef.ObjectID);
		return;
	}
	// Class intros only. Armor intros use the same screen with events of their own.
	Cinematic = UISoldierIntroCinematic(Screen);
	if (Cinematic != none && Cinematic.StartEventBase == Cinematic.default.StartEventBase)
	{
		ClassName = name(Mid(string(Cinematic.StartClassIntro), Len(Cinematic.StartEventBase)));
		if (ClassName != '')
		{
			Session.OnScreenShown('UISoldierIntroCinematic', Cinematic.SoldierRef.ObjectID, false, ClassName);
		}
	}
}

event OnRemoved(UIScreen Screen)
{
	local XComCoop_Session Session;

	Session = class'XComCoop_Session'.static.Get();
	if (Session.bIsHost && UIStrategyPolicy(Screen) != none && UIStrategyPolicy(Screen).bResistanceReport)
	{
		Session.OnOrdersClosed();
	}
}

defaultproperties
{
	// Every screen: the ones above are told apart in OnInit.
	ScreenClass = none;
}
