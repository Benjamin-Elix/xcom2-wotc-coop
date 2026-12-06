//---------------------------------------------------------------------------------------
//  FILE:    XComCoop_Interaction.uc
//  PURPOSE: A tick that outlives map changes.
//
//           The session's timers run on an actor of the current map (XComCoop_Timers) and end
//           with it. On a map nothing has asked for a timer on yet, nothing of the mod runs
//           until something comes over the network. Phase 5 moves between maps on its own (the
//           transition map before and after a mission), so the session has to notice a new map
//           by itself (XComCoop_Session.GlobalTick, OnMapChanged).
//
//           The engine ticks every interaction of the game viewport once a frame
//           (UGameViewportClient::Tick), on every map. This one is added once
//           (XComCoop_Session.EnsureInteraction) and lives as long as the game. It takes no
//           input (none of the input delegates is set) and holds no reference to anything.
//---------------------------------------------------------------------------------------
class XComCoop_Interaction extends Interaction;

event Tick(float DeltaTime)
{
	class'XComCoop_Session'.static.Get().GlobalTick(DeltaTime);
}
