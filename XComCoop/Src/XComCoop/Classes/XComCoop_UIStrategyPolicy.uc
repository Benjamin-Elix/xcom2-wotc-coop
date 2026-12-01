//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UIStrategyPolicy.uc
//  PURPOSE: Phase 3: the client's copy of the Resistance Orders while the host has them open
//           at the end of the month (XComCoop_Session.ShowHostScreen). The client moves cards
//           as usual; each move goes to the host as a request (XComCoop_Requests.ChangeCard).
//           The host's own screen keeps the orders the month started with and puts the new
//           ones into play when the host continues, so this copy does neither, and it closes
//           when the host's does (XComCoop_Session.HandleOrders). The popups for new orders
//           and the intro to the orders come from the host's screen, so this one does not
//           show them as well (they came twice, 29.11.2026).
//---------------------------------------------------------------------------------------
class XComCoop_UIStrategyPolicy extends UIStrategyPolicy;

/// As UIStrategyPolicy.OnInit, without the popups for new orders and the intro to them.
simulated function OnInit()
{
	super(UIScreen).OnInit();

	InitializeDecks();
	InitializeStrategyData();
	RefreshAllDecks();

	MC.FunctionBool("SetResistanceReportMode", bResistanceReport);

	CardCatcher = Spawn(class'UIPanel', self);
	CardCatcher.InitPanel('CardCatcherBGMC');
	CardCatcher.ProcessMouseEvents(OnMouseEventCardCatcher);
	CardCatcher.bShouldPlayGenericUIAudioEvents = false;

	DeckCatcher = Spawn(class'UIPanel', self);
	DeckCatcher.InitPanel('DeckCatcherBGMC');
	DeckCatcher.ProcessMouseEvents(OnMouseEventDeckCatcher);
	DeckCatcher.bShouldPlayGenericUIAudioEvents = false;

	DeckPageArrowNext = Spawn(class'UIPanel', self);
	DeckPageArrowNext.InitPanel('DeckPageArrowNext');
	DeckPageArrowNext.Hide();

	DeckPageArrowPrev = Spawn(class'UIPanel', self);
	DeckPageArrowPrev.InitPanel('DeckPageArrowPrev');
	DeckPageArrowPrev.Hide();

	RefreshPageArrows();

	if (bIsFocused)
	{
		UpdateNavHelp();
	}
	if (!bResistanceReport)
	{
		bEnableDragging = false;
		MC.FunctionVoid("DisableDragging");
	}
	// With a controller the hand is chosen first, or the first column if the hand is empty.
	if (`ISCONTROLLERACTIVE)
	{
		DisableNavigation();
		if (Hand.GetItemCount() <= 0)
		{
			m_bSelectingHand = false;
			HighlightDeckRow(false);
			SelectColumn(0);
		}
	}
}

function InitializeStrategyData()
{
	// The host's screen stored the old orders.
}

simulated function OnClickedContinue()
{
	// The host's Continue puts the orders into play.
	CloseScreen();
}

simulated function CloseScreen()
{
	`HQPRES.m_kAvengerHUD.NavHelp.ClearButtonHelp();
	// Not UIStrategyPolicy.CloseScreen: at the end of the month it opens the covert actions,
	// which the host does in its own campaign.
	super(UIScreen).CloseScreen();
}
