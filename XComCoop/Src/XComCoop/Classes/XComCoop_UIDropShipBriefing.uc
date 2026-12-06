//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_UIDropShipBriefing.uc
//  PURPOSE: Phase 5, client: the screen in the Skyranger on the way to a mission that the host
//           started for both players (XComCoop_Session.TrySkyrangerScene).
//
//           The game's own screen reads the battle data of the mission being loaded. That
//           mission is being set up in the host's game; the history here is still the
//           campaign as the host left the Avenger, where the battle data (if any) is the
//           mission before. So this copy reads the mission that squad select was for
//           (XComHQ.MissionRef), which is in the campaign here.
//
//           The game's screen also keeps a list of the tips shown in the history's start
//           state. There is none here, and nothing of the host's campaign may be changed, so
//           the tips are picked at random. The game's "press any key to launch" never shows:
//           this game leaves for the mission by itself when the host's game has it.
//
//           The picture of the mission: the game's is that of the mission's main building, and
//           that building is chosen when the host's game builds the map (XComParcelManager.
//           ChooseObjectiveParcel, XComPlayerController.UpdateUIBriefingScreen). That is while
//           this game rides here, and the connection is closed for the host's load. So this
//           screen shows the picture the game has for the mission's area, or the game's own
//           fallback picture, and the host's own as soon as the host's mission can be reached
//           (Session.HandleMissionImage). On 06.12.2026 the screen showed none.
//
//           Read from the game's code (UIDropShipBriefing_MissionStart); not yet seen running
//           with two players (built 05.12.2026, the picture 06.12.2026).
//---------------------------------------------------------------------------------------
class XComCoop_UIDropShipBriefing extends UIDropShipBriefing_MissionStart;

// The picture asked for last (LoadMissionImage).
var string AskedImagePath;

simulated function InitScreen(XComPlayerController InitController, UIMovie InitMovie, optional name InitName)
{
	super.InitScreen(InitController, InitMovie, InitName);
	LoadMissionImage(class'XComCoop_Session'.static.Get().MissionImagePath());
}

/// Loads the picture, as the game does (XComPlayerController.UpdateUIBriefingScreen), and shows it when it is in.
function LoadMissionImage(string ImagePath)
{
	if (ImagePath == "" || ImagePath == AskedImagePath || !class'XComCoop_Config'.default.bClientMissionImage)
	{
		return;
	}
	AskedImagePath = ImagePath;
	`CONTENT.RequestObjectAsync(ImagePath, self, OnMissionImageLoaded);
}

function OnMissionImageLoaded(Object LoadedObject)
{
	if (LoadedObject != none && PathName(LoadedObject) ~= AskedImagePath)
	{
		SetMapImage(PathName(LoadedObject));
	}
}

function UpdateBriefingScreen()
{
	local XComCoop_Session Session;
	local XComGameStateHistory History;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_MissionSite MissionState;
	local GeneratedMissionData GeneratedMission;
	local X2MissionTemplate MissionTemplate;
	local string OpName, Place, Briefing, Objective0, Objective1, Objective2;
	local int NumObjectives;

	Session = class'XComCoop_Session'.static.Get();
	History = `XCOMHISTORY;
	XComHQ = XComGameState_HeadquartersXCom(History.GetSingleGameStateObjectForClass(class'XComGameState_HeadquartersXCom', true));
	if (XComHQ != none && XComHQ.MissionRef.ObjectID != 0)
	{
		MissionState = XComGameState_MissionSite(History.GetGameStateForObjectID(XComHQ.MissionRef.ObjectID));
	}
	if (MissionState != none)
	{
		GeneratedMission = MissionState.GeneratedMission;
		OpName = GeneratedMission.BattleOpName;
		if (`PARCELMGR != none)
		{
			Place = MissionState.GetLocationDescription();
		}
		MissionTemplate = class'X2MissionTemplateManager'.static.GetMissionTemplateManager().FindMissionTemplate(GeneratedMission.Mission.MissionName);
	}
	if (MissionTemplate != none)
	{
		Briefing = MissionTemplate.Briefing;
		NumObjectives = MissionTemplate.GetNumObjectives();
		Objective0 = NumObjectives > 0 ? MissionTemplate.GetObjectiveText(0, GeneratedMission.MissionQuestItemTemplate) : "";
		Objective1 = NumObjectives > 1 ? MissionTemplate.GetObjectiveText(1, GeneratedMission.MissionQuestItemTemplate) : "";
		Objective2 = NumObjectives > 2 ? MissionTemplate.GetObjectiveText(2, GeneratedMission.MissionQuestItemTemplate) : "";
	}

	MC.BeginFunctionOp("updatePreBriefing");
	MC.QueueString(m_strOpLabel);
	MC.QueueString(OpName);
	MC.QueueString(m_strLocationLabel);
	MC.QueueString(Place);
	MC.QueueString(m_strBriefingLabel);
	MC.QueueString(Briefing);
	MC.QueueString(m_strObjectiveLabel);
	MC.QueueString(Objective0);
	MC.QueueString(Objective1);
	MC.QueueString(Objective2);
	MC.QueueString(m_strCurrentTip);
	MC.QueueString(Repl(Session.strSkyrangerWaiting, "%PLAYER", Session.OtherName()));
	MC.QueueString(m_strSplashTitle);
	MC.QueueString(m_strSplashLabel);
	MC.EndOp();
}

/// The game's timer: here it only changes the tip now and then.
simulated function OnCheckLoading()
{
	TipCycle = (TipCycle + 1) % 10;
	if (TipCycle == 0)
	{
		m_strCurrentTip = GetTip(eTip_Tactical);
		MC.FunctionString("updateTip", m_strCurrentTip);
	}
}

function string GetTip(ETipTypes eTip)
{
	local int Count;

	Count = class'XGLocalizedData'.default.GameplayTips_Tactical.Length;
	if (Count == 0)
	{
		return "";
	}
	return class'XGLocalizedData'.default.m_strTipLabel @ class'XGLocalizedData'.default.GameplayTips_Tactical[Rand(Count)];
}
