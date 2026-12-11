//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_Util.uc
//  PURPOSE: Small shared helpers: Steam IDs, addresses, the online interfaces, the
//           presentation layer and a fingerprint of the campaign history.
//---------------------------------------------------------------------------------------
class XComCoop_Util extends Object;

static function OnlineGameInterfaceXCom GetGameInterface()
{
	local OnlineSubsystem OnlineSub;

	OnlineSub = class'GameEngine'.static.GetOnlineSubsystem();
	if (OnlineSub == none)
	{
		return none;
	}
	return OnlineGameInterfaceXCom(OnlineSub.GameInterface);
}

/// Turns Steam's P2P relay on or off for this player's own Steam connection.
///
/// XCOM turns relay off when Steam starts: UOnlineSubsystemSteamworks' init calls
/// SteamNetworking()->AllowP2PPacketRelay(false) (XCom2.exe, found 22.11.2026). Without relay
/// two players only reach each other if their routers let a direct connection through, and
/// that failed between two ordinary home networks: the host never saw a request
/// (docs/KARTLEGGING-NETTVERK.md). Steam game servers keep relay on.
/// bForceClient=true: the player's own connection even when a Steam game server exists.
/// Steam applies the setting to connections made after the call.
static function SetSteamRelay(bool bAllow)
{
	local OnlineGameInterfaceXCom GameInterface;

	GameInterface = GetGameInterface();
	if (GameInterface != none)
	{
		GameInterface.AllowP2PPacketRelay(bAllow, true);
	}
}

static function OnlinePlayerInterface GetPlayerInterface()
{
	local OnlineSubsystem OnlineSub;

	OnlineSub = class'GameEngine'.static.GetOnlineSubsystem();
	if (OnlineSub == none)
	{
		return none;
	}
	return OnlineSub.PlayerInterface;
}

static function bool GetMyId(out UniqueNetId MyId)
{
	local OnlinePlayerInterface PlayerInterface;

	PlayerInterface = GetPlayerInterface();
	return PlayerInterface != none && PlayerInterface.GetUniquePlayerId(0, MyId);
}

static function string GetMyName()
{
	local OnlinePlayerInterface PlayerInterface;

	PlayerInterface = GetPlayerInterface();
	return PlayerInterface != none ? PlayerInterface.GetPlayerNickname(0) : "";
}

static function string IdToHex(UniqueNetId Id)
{
	return class'OnlineSubsystem'.static.UniqueNetIdToHexString(Id);
}

/// The Steam name of a friend, or "" if the ID is not on the friends list.
static function string GetFriendName(UniqueNetId Id)
{
	local OnlinePlayerInterface PlayerInterface;
	local array<OnlineFriend> Friends;
	local int i;

	PlayerInterface = GetPlayerInterface();
	if (PlayerInterface == none)
	{
		return "";
	}
	PlayerInterface.GetFriendsList(0, Friends);
	for (i = 0; i < Friends.Length; i++)
	{
		if (Friends[i].UniqueId == Id)
		{
			return Friends[i].NickName;
		}
	}
	return "";
}

/// Turns a player ID into the "steam.<SteamID64>" address the Steam net driver expects
/// (format string "steam.%I64u" in XCom2.exe). Accepts the hex form from
/// UniqueNetIdToHexString (with or without 0x), a 17-digit decimal SteamID64, or a full
/// "steam." address. Returns "" for invalid input.
static function string ToSteamAddress(string Id)
{
	local string Decimal;

	if (Left(Id, 6) ~= "steam.")
	{
		return Id;
	}
	if (Left(Id, 2) ~= "0x")
	{
		Id = Mid(Id, 2);
	}
	// A SteamID64 is 17 decimal digits; the hex form is shorter.
	if (Len(Id) == 17 && IsDigits(Id))
	{
		return "steam." $ Id;
	}

	Decimal = HexToDecimal(Id);
	return Decimal != "" ? "steam." $ Decimal : "";
}

static function string IdToSteamAddress(UniqueNetId Id)
{
	return ToSteamAddress(IdToHex(Id));
}

/// Converts a hex string of any length to decimal. UnrealScript ints are 32-bit, so this
/// works on decimal digits instead. Returns "" for invalid input.
static function string HexToDecimal(string Hex)
{
	local array<int> Digits;   // least significant first
	local int i, j, Value, Carry;
	local string Result;

	if (Hex == "")
	{
		return "";
	}

	Digits.AddItem(0);
	for (i = 0; i < Len(Hex); i++)
	{
		Carry = InStr("0123456789ABCDEF", Caps(Mid(Hex, i, 1)));
		if (Carry < 0)
		{
			return "";
		}
		for (j = 0; j < Digits.Length; j++)
		{
			Value = Digits[j] * 16 + Carry;
			Carry = Value / 10;
			Digits[j] = Value - Carry * 10;
		}
		while (Carry > 0)
		{
			Digits.AddItem(Carry - (Carry / 10) * 10);
			Carry = Carry / 10;
		}
	}

	for (i = Digits.Length - 1; i >= 0; i--)
	{
		Result $= string(Digits[i]);
	}
	return Result;
}

static function bool IsDigits(string Text)
{
	local int i;

	for (i = 0; i < Len(Text); i++)
	{
		if (InStr("0123456789", Mid(Text, i, 1)) < 0)
		{
			return false;
		}
	}
	return Text != "";
}

/// A player name the game's font can draw. Steam names may hold symbols the font lacks
/// (stars, asterisk-like signs, emoji), which show as empty boxes (27.11.2026: a name that
/// starts with U+272A, a circled star). Stars and asterisk-like signs become a plain "*",
/// the closest the font has. Other symbols are dropped: special spaces, symbols up to the
/// dingbats, the invisible Hangul filler, private use, surrogates (emoji) and full-width
/// forms. Dashes, quotes and letters of other alphabets are kept. Returns the name
/// unchanged if nothing would be left.
static function string DisplayName(string PlayerName)
{
	local string Result;
	local int i, Code;

	for (i = 0; i < Len(PlayerName); i++)
	{
		Code = Asc(Mid(PlayerName, i, 1));
		if (IsStarLike(Code))
		{
			Result $= "*";
			continue;
		}
		if (((Code >= 0x2000 && Code <= 0x2BFF) && !(Code >= 0x2010 && Code <= 0x2027))
			|| Code == 0x3164
			|| (Code >= 0xD800 && Code <= 0xF8FF)
			|| (Code >= 0xFF00 && Code <= 0xFFEF))
		{
			continue;
		}
		Result $= Mid(PlayerName, i, 1);
	}
	// Drop the spaces the removed symbols leave at either end.
	Result = TrimSpaces(Result);
	return Result != "" ? Result : PlayerName;
}

/// Stars and asterisk-like signs: the stars in Miscellaneous Symbols (U+2605-2606), the
/// star and asterisk dingbats (U+2721-274B), and the asterisk look-alikes elsewhere.
static function bool IsStarLike(int Code)
{
	return (Code >= 0x2605 && Code <= 0x2606)
		|| (Code >= 0x2721 && Code <= 0x274B)
		|| Code == 0x2217 || Code == 0x204E || Code == 0x2051 || Code == 0x2042
		|| Code == 0x066D || Code == 0xFE61 || Code == 0xFF0A;
}

/// Text without spaces, tabs or line breaks at either end.
static function string TrimSpaces(string Text)
{
	while (Len(Text) > 0 && Asc(Left(Text, 1)) <= 32)
	{
		Text = Mid(Text, 1);
	}
	while (Len(Text) > 0 && Asc(Right(Text, 1)) <= 32)
	{
		Text = Left(Text, Len(Text) - 1);
	}
	return Text;
}

/// True for an IPv4 address, optionally with ":port" ("25.1.2.3", "127.0.0.1:7777").
/// Only checks the characters and the shape; the connection tells whether it is right.
static function bool LooksLikeIPAddress(string Text)
{
	local array<string> Parts;
	local string Host;
	local int Colon, i;

	Colon = InStr(Text, ":");
	Host = Colon == INDEX_NONE ? Text : Left(Text, Colon);
	if (Colon != INDEX_NONE && !IsDigits(Mid(Text, Colon + 1)))
	{
		return false;
	}
	ParseStringIntoArray(Host, Parts, ".", false);
	if (Parts.Length != 4)
	{
		return false;
	}
	for (i = 0; i < Parts.Length; i++)
	{
		if (!IsDigits(Parts[i]) || Len(Parts[i]) > 3)
		{
			return false;
		}
	}
	return true;
}

/// Makes the next strategy map load take the "loaded a save" path (XComHeadquartersGame.StartMatch)
/// without crashing. Returns false when that is not possible on this PC (no saves at all).
///
/// StartMatch calls the native FinishLoadGame when bPerformingStandardLoad is set.
/// FinishLoadGame looks up the save list (OnlineSub's ContentCache.SaveGames) with
/// ONLINEEVENTMGR.LoadGameContentCacheIndex and never checks it (XCom2.exe, found 27.11.2026).
/// LoadGame sets the index to the save it loads and FinishLoadGame sets it to -1 when done, so
/// after any load in the same game session the next FinishLoadGame reads outside the list and
/// the game crashes. A freshly started game has 0, which is why the first co-op load worked.
/// Index 0 is the first save in the list; FinishLoadGame only frees the save data cached for it.
static function bool PrepareStandardLoad()
{
	local array<OnlineSaveGame> Saves;

	`ONLINEEVENTMGR.GetSaveGames(Saves);
	if (Saves.Length == 0)
	{
		// The list is empty, so no index is valid.
		return false;
	}
	`ONLINEEVENTMGR.LoadGameContentCacheIndex = 0;
	`ONLINEEVENTMGR.bPerformingStandardLoad = true;
	return true;
}

static function XComPresentationLayerBase GetPres()
{
	local XComPlayerController PC;

	PC = XComPlayerController(class'WorldInfo'.static.GetWorldInfo().GetALocalPlayerController());
	return PC != none ? PC.Pres : none;
}

static function bool IsInShell()
{
	return XComShellPresentationLayer(GetPres()) != none;
}

/// True on the Avenger / Geoscape (strategy), false in the main menu and in missions.
static function bool IsInStrategy()
{
	return XComHeadquartersGame(class'WorldInfo'.static.GetWorldInfo().Game) != none;
}

/// In a mission (a tactical map), on either side: the host playing it, or the client watching it.
/// The main menu does not count: its XComShellGRI extends XComTacticalGRI.
static function bool IsInTactical()
{
	local GameReplicationInfo GRI;

	GRI = class'WorldInfo'.static.GetWorldInfo().GRI;
	return XComTacticalGRI(GRI) != none && XComShellGRI(GRI) == none;
}

static function bool IsConnected()
{
	return `XCOMNETMANAGER.HasConnections();
}

/// Seconds since the current map was loaded. Only for measuring times on one map.
static function float Now()
{
	return class'WorldInfo'.static.GetWorldInfo().RealTimeSeconds;
}

/// "12.3" for 12.345
static function string FormatSeconds(float Seconds)
{
	local int Tenths;

	Tenths = int(Seconds * 10.0 + 0.5);
	return (Tenths / 10) $ "." $ (Tenths % 10);
}

/// "312 KB" for 319381 bytes, "1.2 MB" for 1234567.
static function string FormatBytes(int Bytes)
{
	local int Tenths;

	if (Bytes < 1024 * 1024)
	{
		return ((Bytes + 512) / 1024) $ " KB";
	}
	Tenths = int(float(Bytes) / 104857.6 + 0.5);
	return (Tenths / 10) $ "." $ (Tenths % 10) $ " MB";
}

// --- Fingerprint of a history ----------------------------------------------------------------

/// A short summary of a history that both PCs can compare. Fields are separated by '|'.
static function string HistoryFingerprint(XComGameStateHistory History)
{
	local XComGameState_BaseObject Obj;
	local XComGameState_HeadquartersXCom XComHQ;
	local XComGameState_GameTime GameTime;
	local int NumObjects, IdSum, MaxId;
	local string Result;

	// bUnlimitedSearch: also count objects from before the last start state.
	foreach History.IterateByClassType(class'XComGameState_BaseObject', Obj,, true)
	{
		NumObjects++;
		IdSum += Obj.ObjectID;
		MaxId = Max(MaxId, Obj.ObjectID);
	}

	Result = "frames=" $ (History.GetCurrentHistoryIndex() + 1)
		$ "|objects=" $ NumObjects
		$ "|idsum=" $ IdSum
		$ "|maxid=" $ MaxId;

	foreach History.IterateByClassType(class'XComGameState_HeadquartersXCom', XComHQ)
	{
		Result $= "|soldiers=" $ XComHQ.GetNumberOfSoldiers() $ "|supplies=" $ XComHQ.GetSupplies();
		break;
	}

	foreach History.IterateByClassType(class'XComGameState_GameTime', GameTime)
	{
		Result $= "|date=" $ GameTime.CurrentTime.m_iYear $ "-" $ Pad(GameTime.CurrentTime.m_iMonth, 2) $ "-" $ Pad(GameTime.CurrentTime.m_iDay, 2)
			$ "|hour=" $ int(GameTime.CurrentTime.m_fTime / 3600.0);
		break;
	}

	return Result;
}

/// Lists the fields that differ between two fingerprints, as "[sent -> received]".
static function string DescribeDifference(string Sent, string Received)
{
	local array<string> SentParts, ReceivedParts;
	local string Result;
	local int i;

	ParseStringIntoArray(Sent, SentParts, "|", true);
	ParseStringIntoArray(Received, ReceivedParts, "|", true);
	for (i = 0; i < Max(SentParts.Length, ReceivedParts.Length); i++)
	{
		if (i >= SentParts.Length || i >= ReceivedParts.Length || SentParts[i] != ReceivedParts[i])
		{
			Result $= "[" $ (i < SentParts.Length ? SentParts[i] : "-") $ " -> " $ (i < ReceivedParts.Length ? ReceivedParts[i] : "-") $ "] ";
		}
	}
	return Result;
}

static function string Pad(int Value, int Width)
{
	local string Text;

	Text = string(Value);
	while (Len(Text) < Width)
	{
		Text = "0" $ Text;
	}
	return Text;
}

static function Say(string Msg)
{
	class'X2DownloadableContentInfo_XComCoop'.static.Say(Msg);
}
