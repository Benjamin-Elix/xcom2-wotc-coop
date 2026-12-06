//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UIDropShipBriefingEnd.uc
//  PURPOSE: Phase 5, client: the screen in the Skyranger on the way back from a mission played in
//           the host's game (XComCoop_Session.TrySkyrangerScene): the mission's result, who dealt
//           the most damage, who moved the furthest, and the line said in the Skyranger. The game's
//           own screen (UIDropShipBriefing_MissionEnd) reads all of it from the mission's history,
//           which the client's game still has there.
//
//           The game's screen keeps a list of the tips shown in the history's start state. There
//           is none here, and nothing of the host's campaign may be changed, so the tips are picked
//           at random (as in XComCoop_UIDropShipBriefing). It never says "press any key": this game
//           leaves when the host's campaign comes.
//
//           Not yet seen running (built 06.12.2026).
//---------------------------------------------------------------------------------------
class XComCoop_UIDropShipBriefingEnd extends UIDropShipBriefing_MissionEnd;

function string GetTip(ETipTypes eTip)
{
	local int Count;

	Count = class'XGLocalizedData'.default.GameplayTips_Strategy.Length;
	if (Count == 0)
	{
		return "";
	}
	return class'XGLocalizedData'.default.m_strTipLabel @ class'XGLocalizedData'.default.GameplayTips_Strategy[Rand(Count)];
}
