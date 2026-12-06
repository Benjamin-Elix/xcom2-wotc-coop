# Starts two copies of the game on this PC, to test co-op alone. One hosts, the other joins over
# 127.0.0.1, and both logs are on this PC:
#   first copy  -> Launch.log
#   second copy -> Launch_2.log
#
# The game will only start when it can create its single-instance mutex (UnrealEngine3_8) itself; a
# second copy finds the first one's and exits with code 1 within 0.2 s, before it writes any log
# (found 06.12.2026). So once the first copy is up, this script closes that mutex inside it
# (instance-lock.cs), and the second copy creates its own. The game files are not touched.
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
    # How long to wait at most for the first copy to create its mutex.
    [int] $LockWaitSeconds = 30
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
Add-Type -Path (Join-Path $PSScriptRoot "instance-lock.cs")

$common = @("-review", "-noRedScreens", "-allowConsole", "-windowed", "-ResX=$Width", "-ResY=$Height")

Write-Host "Starting the first copy (the host; log: Launch.log)..."
$first = Start-Process -FilePath $exe -WorkingDirectory $binaries -ArgumentList ($common + @("-WinX=0", "-WinY=0")) -PassThru

$deadline = (Get-Date).AddSeconds($LockWaitSeconds)
$released = $false
while (!$released -and (Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 500
    if ($first.HasExited) {
        throw "The first copy closed by itself (code $($first.ExitCode))."
    }
    $result = [CoopInstanceLock]::Release($first.Id, "\UnrealEngine3_8")
    $released = ($result | Where-Object { $_ -like "released *" }).Count -gt 0
}
if (!$released) {
    throw "The first copy has no single-instance lock after $LockWaitSeconds s: $result"
}
Write-Host "Released the first copy's single-instance lock."

Write-Host "Starting the second copy (the client; log: Launch_2.log)..."
$second = Start-Process -FilePath $exe -WorkingDirectory $binaries -ArgumentList ($common + @("-WinX=$Width", "-WinY=0", "LOG=Launch_2.log")) -PassThru
Start-Sleep -Seconds 5
if ($second.HasExited) {
    throw "The second copy closed by itself (code $($second.ExitCode))."
}

Write-Host ""
Write-Host "Host copy:   load a campaign, then Esc -> CO-OP -> USE IP (or CoopHostLocal)."
Write-Host "Client copy: CO-OP -> JOIN BY IP -> 127.0.0.1 (or CoopJoinLocal). Do not save in this copy."
