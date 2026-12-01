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
//           Strategy listeners are registered on every strategy load (also the client's load
//           of the host's campaign). The client's event manager changes with every update from
//           the host, so EnsureRegistered checks that this listener is still there.
//---------------------------------------------------------------------------------------
class X2EventListener_XComCoop extends X2EventListener;

static function array<X2DataTemplate> CreateTemplates()
{
	local array<X2DataTemplate> Templates;

	Templates.AddItem(CreateClientGeoscapeListener());
	return Templates;
}

static function CHEventListenerTemplate CreateClientGeoscapeListener()
{
	local CHEventListenerTemplate Template;

	`CREATE_X2TEMPLATE(class'CHEventListenerTemplate', Template, 'XComCoop_ClientGeoscape');
	Template.RegisterInStrategy = true;
	Template.AddCHEvent('PreventGeoscapeTick', OnPreventGeoscapeTick, ELD_Immediate);
	return Template;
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
