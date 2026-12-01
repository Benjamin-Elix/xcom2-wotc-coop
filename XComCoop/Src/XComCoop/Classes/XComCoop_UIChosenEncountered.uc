//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UIChosenEncountered.uc
//  PURPOSE: Phase 2: the client's copy of the host's "Chosen encountered" screen, shown by
//           XComCoop_Session.ShowHostScreen. The game's screen triggers the Chosen's "met"
//           event while it builds itself; the host's game already did that, so this copy
//           builds the same screen without it.
//---------------------------------------------------------------------------------------
class XComCoop_UIChosenEncountered extends UIChosenEncountered;

simulated function OnInit()
{
	// Not UIChosenEncountered.OnInit: it hides the Geoscape's map without checking that it
	// is there, and the client may be on the Avenger.
	super(UIScreen).OnInit();
	if (`HQPRES.StrategyMap2D != none)
	{
		`HQPRES.StrategyMap2D.Hide();
	}
	BuildScreen();
}

/// As UIChosenEncountered.BuildScreen, without the "Chosen met" event.
simulated function BuildScreen()
{
	local XComGameState_AdventChosen ChosenState;
	local XGParamTag ParamTag;

	ChosenState = XComGameState_AdventChosen(`XCOMHISTORY.GetGameStateForObjectID(ChosenRef.ObjectID));
	if (ChosenState == none)
	{
		return;
	}
	`XSTRATEGYSOUNDMGR.PlayPersistentSoundEvent(ChosenState.GetMyTemplate().FanfareEvent);

	ParamTag = XGParamTag(`XEXPANDCONTEXT.FindTag("XGParam"));
	ParamTag.StrValue0 = ChosenState.GetChosenName();

	AS_UpdateData(ChosenState.GetChosenPosterImage(),
		"",
		string(ChosenState.Level),
		Caps(ChosenState.GetChosenClassName()),
		ChosenState.GetChosenName(),
		Caps(ChosenState.GetChosenNickname()),
		`XEXPAND.ExpandString(ChosenEncounteredBody));

	`HQPRES.m_kAvengerHUD.NavHelp.AddContinueButton(OnContinue);
	MC.FunctionVoid("AnimateIn");

	AS_SetInfoPanelIcon(ChosenState.GetChosenIcon());
}
