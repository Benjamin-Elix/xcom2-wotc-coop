//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UILootListener.uc
//  PURPOSE: Phase 5: the loot window opens only for the player whose soldier picked the loot up.
//
//           The loot is taken when the game state is made; the window only lists it and waits
//           for OK, and the soldier's action waits with it (X2Action_Loot, which has no time
//           limit). On the other player's game it would wait for that player to press OK for a
//           soldier that is not theirs. There it is closed at once, the way the game closes it
//           by itself in a replay (UIInventoryTactical.AutoclickButton); the soldier still picks
//           the loot up on the map. Holds no reference to the screen.
//---------------------------------------------------------------------------------------
class XComCoop_UILootListener extends UIScreenListener;

event OnInit(UIScreen Screen)
{
	local UIInventoryTactical Loot;

	Loot = UIInventoryTactical(Screen);
	if (Loot == none || Loot.m_Looter == none || !class'XComCoop_Config'.default.bOtherPlayersLootWindowCloses)
	{
		return;
	}
	if (!class'XComCoop_Session'.static.Get().IsOtherPlayersUnit(Loot.m_Looter.ObjectID))
	{
		return;
	}
	`log("XComCoop: the loot window of " $ Loot.m_Looter.GetName(eNameType_Full) $ " (the other player's soldier) closes by itself",, 'XComCoop');
	Loot.LootingSound = none;
	Loot.Hide();
	// Not from inside the screen's own start-up: on a timer of the screen's own, as the game does it.
	Loot.SetTimer(FMax(0.01, class'XComCoop_Config'.default.OtherPlayersLootCloseSeconds), false, 'AutoclickButton');
}

defaultproperties
{
	// None, and the screen is cast in OnInit (CLAUDE.md): another mod's version of it counts too.
	ScreenClass = none
}
