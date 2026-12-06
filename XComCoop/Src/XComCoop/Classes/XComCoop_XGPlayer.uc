//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_XGPlayer.uc
//  PURPOSE: Phase 5: the host's game does not select the client's soldiers by itself.
//
//           The game picks the next soldier that can act in two places: when everything has been
//           shown and the soldier under control is done (XComTacticalController.
//           OnVisualizationIdle, through the list from GetUnits), and when the rules look for a
//           soldier with actions left (X2TacticalGameRuleset.ActionsAvailable, which calls
//           OnUnitActionPhase_ActionsAvailable). It knows one XCOM player, so it picked the
//           client's soldiers too. The session took such a selection away again
//           (GuardHostSelection), but the selection had already moved the host's cursor and camera
//           to that soldier and shown its action points. Once the host's own soldiers were done,
//           that happened after everything the client did.
//
//           Both places ask the player object, and nothing else can be put between them and the
//           selection, so the mod has its own: Config/XComEngine.ini names this class in the
//           place of XGPlayer (ModClassOverrides). It is the game's player in everything else, and
//           outside a co-op mission it changes nothing.
//---------------------------------------------------------------------------------------
class XComCoop_XGPlayer extends XGPlayer;

/// Once per mission, when the game makes its player object: the log says that this class stands in
/// for the game's (the only way to see that the override in XComEngine.ini took).
function Init( bool bLoading=false )
{
	super.Init(bLoading);
	`log("XComCoop: the game's player object is the co-op one (" $ Name $ ")",, 'XComCoop');
}

/// The game's own cycling to the next soldier asks for the soldiers without the panicked ones
/// (XComTacticalController.Visualizer_CycleToNextAvailableUnit: Tab, and the next soldier when the
/// one under control is done). There the soldiers the host is kept off are left out.
simulated function GetUnits(out array<XComGameState_Unit> Units, bool bSkipTurrets=false, bool bSkipPanicked=false, bool bSkipUnselectable=false)
{
	local XComCoop_Session Session;
	local int i;

	super.GetUnits(Units, bSkipTurrets, bSkipPanicked, bSkipUnselectable);
	if (!bSkipPanicked)
	{
		return;
	}
	Session = class'XComCoop_Session'.static.Get();
	for (i = Units.Length - 1; i >= 0; i--)
	{
		if (Units[i] != none && Session.HostKeepsOffUnit(Units[i].ObjectID))
		{
			Units.Remove(i, 1);
		}
	}
}

/// The End Turn button on the game's HUD, and the game's key for it where it gets this far
/// (XComTacticalController.PerformEndTurn). In the client's game no turn runs, so the game's own way
/// would only take the soldier out of the player's hands and end nothing; there the press is this
/// player's word to the host that it is done (Session.RequestEndTurn). Everywhere else it is the game's.
simulated function bool EndTurn(EPlayerEndTurnType eEndTurnType)
{
	local XComCoop_Session Session;

	Session = class'XComCoop_Session'.static.Get();
	if (eEndTurnType == ePlayerEndTurnType_PlayerInput && Session.ClientEndsTurnThroughHost())
	{
		Session.RequestEndTurn();
		return false;
	}
	return super.EndTurn(eEndTurnType);
}

/// The rules found a soldier with actions left and want it under control: the one under control now
/// if it can go on, otherwise the next in the squad that can (X2TacticalGameRuleset.ActionsAvailable).
/// When that next one is a soldier the host is kept off, the host gets the next of its own that can
/// act instead, or keeps what it has.
simulated function OnUnitActionPhase_ActionsAvailable(XComGameState_Unit UnitState)
{
	local XComCoop_Session Session;
	local int Pick;

	Session = class'XComCoop_Session'.static.Get();
	if (UnitState != none && Session.HostKeepsOffUnit(UnitState.ObjectID))
	{
		Pick = m_kPlayerController != none ? Session.NextHostUnitWithActions(m_kPlayerController.ControllingUnit.ObjectID) : 0;
		if (Pick == 0 || Session.HostKeepsOffUnit(Pick))
		{
			return;
		}
		UnitState = XComGameState_Unit(`XCOMHISTORY.GetGameStateForObjectID(Pick));
		if (UnitState == none)
		{
			return;
		}
	}
	super.OnUnitActionPhase_ActionsAvailable(UnitState);
}
