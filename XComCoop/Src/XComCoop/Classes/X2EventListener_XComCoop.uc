//---------------------------------------------------------------------------------------
//  FILE:    X2EventListener_XComCoop.uc
//  PURPOSE: Listeners for Highlander events.
//
//           PreventGeoscapeTick (Highlander issue #425, XGGeoscape.Tick): asked every frame
//           in which time would pass on the Geoscape. While the client watches the host's
//           campaign, the answer is yes, so its Geoscape only redraws (the paused branch,
//           UpdateUIVisualsOnly): no time, no alien and resistance updates, and no game board
//           updates (XComStrategyMap.UpdateGameBoard), which start reveal sequences and popups.
//           Only the host runs the campaign. Keeping the time scale at PAUSED on a timer was
//           not enough: the game resumes time whenever the map gets focus, for example when a
//           popup closes, and the frames before the timer ran again showed the client's own
//           "Resistance Faction Located" over and over (28.11.2026).
//
//           OverridePersonnelStatus (Highlander issue #322, UIUtilities_Strategy.
//           GetPersonnelStatusSeparate): a soldier on the other player's mission shows as
//           "ON MISSION", greyed, in the soldier lists, as one on a covert action does.
//
//           Strategy listeners are registered on every strategy load (also the client's load
//           of the host's campaign). The client's event manager changes with every update from
//           the host, so EnsureRegistered checks that this listener is still there.
//
//           Tactical (phase 5, step 1): OnTacticalBeginPlay and PlayerTurnBegun tell the host
//           that its mission is under way, so it can listen for the client
//           (Session.StartMissionServer); TacticalGameEnd that it is over. Both only come where
//           the rules run, on the host: the client that watches only replays.
//---------------------------------------------------------------------------------------
class X2EventListener_XComCoop extends X2EventListener;

var localized string strOnMission;

static function array<X2DataTemplate> CreateTemplates()
{
	local array<X2DataTemplate> Templates;

	Templates.AddItem(CreateClientGeoscapeListener());
	Templates.AddItem(CreateTacticalListener());
	return Templates;
}

static function CHEventListenerTemplate CreateTacticalListener()
{
	local CHEventListenerTemplate Template;

	`CREATE_X2TEMPLATE(class'CHEventListenerTemplate', Template, 'XComCoop_Tactical');
	Template.RegisterInTactical = true;
	Template.AddCHEvent('OnTacticalBeginPlay', OnMissionUnderWay, ELD_OnStateSubmitted);
	// Also after a tactical save was loaded, where OnTacticalBeginPlay does not come.
	Template.AddCHEvent('PlayerTurnBegun', OnMissionUnderWay, ELD_OnStateSubmitted);
	Template.AddCHEvent('TacticalGameEnd', OnMissionEnded, ELD_Immediate);
	// Highlander issue #457: a new mission's start state has its units, and its first frame is shown next.
	Template.AddCHEvent('PostAliensSpawned', OnStartStateUnitsSpawned, ELD_Immediate);
	return Template;
}

static function EventListenerReturn OnMissionUnderWay(Object EventData, Object EventSource, XComGameState GameState, Name EventID, Object CallbackData)
{
	class'XComCoop_Session'.static.Get().StartMissionServer();
	if (EventID == 'OnTacticalBeginPlay')
	{
		// A new mission (not a loaded one): its drop from the Skyranger may wait for the other player.
		class'XComCoop_Session'.static.Get().BeginDropHold();
	}
	return ELR_NoInterrupt;
}

static function EventListenerReturn OnStartStateUnitsSpawned(Object EventData, Object EventSource, XComGameState GameState, Name EventID, Object CallbackData)
{
	class'XComCoop_Session'.static.Get().OnStartStateUnitsSpawned();
	return ELR_NoInterrupt;
}

static function EventListenerReturn OnMissionEnded(Object EventData, Object EventSource, XComGameState GameState, Name EventID, Object CallbackData)
{
	class'XComCoop_Session'.static.Get().OnTacticalGameEnded();
	return ELR_NoInterrupt;
}

static function CHEventListenerTemplate CreateClientGeoscapeListener()
{
	local CHEventListenerTemplate Template;

	`CREATE_X2TEMPLATE(class'CHEventListenerTemplate', Template, 'XComCoop_ClientGeoscape');
	Template.RegisterInStrategy = true;
	Template.AddCHEvent('PreventGeoscapeTick', OnPreventGeoscapeTick, ELD_Immediate);
	Template.AddCHEvent('OverridePersonnelStatus', OnOverridePersonnelStatus, ELD_Immediate);
	return Template;
}

/// Data: [Status, TimeLabel, TimeValueOverride, TimeNum, State, HideTime, DoTimeConversion].
static function EventListenerReturn OnOverridePersonnelStatus(Object EventData, Object EventSource, XComGameState GameState, Name EventID, Object CallbackData)
{
	local XComLWTuple Tuple;
	local XComGameState_Unit Unit;

	Tuple = XComLWTuple(EventData);
	Unit = XComGameState_Unit(EventSource);
	if (Tuple == none || Unit == none || Tuple.Id != 'OverridePersonnelStatus' || Tuple.Data.Length < 7)
	{
		return ELR_NoInterrupt;
	}
	if (!class'XComCoop_Session'.static.Get().IsOnOtherPlayersMission(Unit.ObjectID))
	{
		return ELR_NoInterrupt;
	}
	Tuple.Data[0].s = default.strOnMission;
	Tuple.Data[1].s = "";
	Tuple.Data[2].s = "";
	Tuple.Data[3].i = 0;
	Tuple.Data[4].i = class'XComCoop_Session'.static.OnMissionUIState();
	Tuple.Data[5].b = true;
	Tuple.Data[6].b = false;
	return ELR_NoInterrupt;
}

static function EventListenerReturn OnPreventGeoscapeTick(Object EventData, Object EventSource, XComGameState GameState, Name EventID, Object CallbackData)
{
	local XComLWTuple Tuple;

	Tuple = XComLWTuple(EventData);
	if (Tuple == none || Tuple.Id != 'PreventGeoscapeTick' || Tuple.Data.Length == 0)
	{
		return ELR_NoInterrupt;
	}
	if (class'XComCoop_Session'.static.Get().ShouldFreezeGeoscape())
	{
		Tuple.Data[0].b = true;
	}
	return ELR_NoInterrupt;
}

/// Registers the listener again if the event manager no longer has it. Returns true if it had
/// to (for the log).
static function bool EnsureRegistered()
{
	local X2EventListenerTemplate Template;
	local X2EventManager EventManager;
	local Object TemplateObject;

	Template = class'X2EventListenerTemplateManager'.static.GetEventListenerTemplateManager().FindEventListenerTemplate('XComCoop_ClientGeoscape');
	EventManager = `XEVENTMGR;
	if (Template == none || EventManager == none)
	{
		return false;
	}
	TemplateObject = Template;
	if (EventManager.IsRegistered(TemplateObject, 'PreventGeoscapeTick', ELD_Immediate, OnPreventGeoscapeTick))
	{
		return false;
	}
	Template.RegisterForEvents();
	return true;
}
