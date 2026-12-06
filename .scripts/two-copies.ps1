# Starts two copies of the game on this PC, to test co-op alone. One hosts, the other joins over
# 127.0.0.1, and both logs are on this PC:
#   first copy  -> Launch.log
#   second copy -> Launch_2.log
#
# In the first copy (the host): load a campaign, then Esc -> CO-OP -> USE IP on the Avenger
# (or CoopHostLocal in the console).
# In the second copy (the client): CO-OP -> JOIN BY IP -> 127.0.0.1 in the main menu
# (or CoopJoinLocal in the console).
#
# Both copies share the My Games folder (settings and saves), so do not save in the copy that
# joins. Both use the same Steam account, so only plain IP can be tested this way, not Steam.
#
# The game is started the way the Alternative Mod Launcher starts it; the mods are the ones it
# last wrote to XComModOptions.ini.
param(
    [string] $GamePath = "E:\SteamLibrary\steamapps\common\XCOM 2\XCom2-WarOfTheChosen",
    [int] $Width = 1280,
    [int] $Height = 720,
    # The first copy must be up before the second starts: it takes Launch.log and the first-copy lock.
    [int] $SecondCopyDelaySeconds = 25
)

$ErrorActionPreference = "Stop"

$binaries = Join-Path $GamePath "Binaries\Win64"
$exe = Join-Path $binaries "XCom2.exe"
if (!(Test-Path $exe)) {
    throw "No game at '$exe'. Pass -GamePath."
}
if (Get-Process XCom2 -ErrorAction SilentlyContinue) {
    throw "XCOM 2 is already running. Close it first, so the first copy here is the one that writes Launch.log."
}

$common = @("-review", "-noRedScreens", "-allowConsole", "-windowed", "-ResX=$Width", "-ResY=$Height")

Write-Host "Starting the first copy (the host; log: Launch.log)..."
Start-Process -FilePath $exe -WorkingDirectory $binaries -ArgumentList ($common + @("-WinX=0", "-WinY=0"))

Write-Host "Waiting $SecondCopyDelaySeconds s before the second copy..."
Start-Sleep -Seconds $SecondCopyDelaySeconds

Write-Host "Starting the second copy (the client; log: Launch_2.log)..."
Start-Process -FilePath $exe -WorkingDirectory $binaries -ArgumentList ($common + @("-WinX=$Width", "-WinY=0"))

Write-Host ""
Write-Host "Host copy:   load a campaign, then Esc -> CO-OP -> USE IP (or CoopHostLocal)."
Write-Host "Client copy: CO-OP -> JOIN BY IP -> 127.0.0.1 (or CoopJoinLocal). Do not save in this copy."
