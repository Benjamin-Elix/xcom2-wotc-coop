//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_Prefs.uc
//  PURPOSE: What the player chose last on the co-op screen, so the next time starts the
//           same way: the address typed in JOIN BY IP, and whether the host used IP or Steam.
//
//           These are not settings (those live in XComCoop.ini via XComCoop_Config). The
//           game writes them to the player's own Documents\My Games\XCOM2 War of the
//           Chosen\XComGame\Config\XComCoopPrefs.ini. The mod ships no default file, so a
//           new build of the mod never resets them.
//---------------------------------------------------------------------------------------
class XComCoop_Prefs extends Object config(CoopPrefs);

var config string LastJoinAddress;  // the address typed last in JOIN BY IP
var config bool bHostOverIP;        // the host's last choice: IP (true) or Steam (false)

static function RememberJoinAddress(string Address)
{
	if (default.LastJoinAddress == Address)
	{
		return;
	}
	default.LastJoinAddress = Address;
	StaticSaveConfig();
}

static function RememberHostOverIP(bool bOverIP)
{
	if (default.bHostOverIP == bOverIP)
	{
		return;
	}
	default.bHostOverIP = bOverIP;
	StaticSaveConfig();
}
