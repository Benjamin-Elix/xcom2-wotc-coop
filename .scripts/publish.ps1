Param(
    [string] $SteamUser,    # your Steam login name; asked for if left out. Not stored anywhere.
    [string] $SteamCmd,     # path to steamcmd.exe; default C:\steamcmd\steamcmd.exe, then PATH
    [string] $SdkPath,      # the path ending in "XCOM 2 War of the Chosen SDK"; found in the Steam libraries if left out
    [string] $ChangeNote    # the Workshop change note; default: the build ID
)
# Publishes the built mod to its Workshop item (SteamPublishID in XComCoop.x2proj) with Valve's
# steamcmd, and changes only the files and the change note. The title, the description, the preview
# picture, the tags and who can see the item stay as they are on Steam: they are set there, by hand.
# ModBuddy's Publish cannot leave them alone (see the end of build.ps1).
#
# Build first (build.ps1, or Ctrl+Shift+B in ModBuddy). steamcmd asks for the password and the Steam
# Guard code itself, the first time; nothing of that passes through this script.
#   powershell -ExecutionPolicy Bypass -File .scripts\publish.ps1
# steamcmd: https://developer.valvesoftware.com/wiki/SteamCMD (unzip to C:\steamcmd).

$ErrorActionPreference = "Stop"
$repo = Split-Path (Split-Path $MyInvocation.MyCommand.Path)

# --- The Workshop item and the build ------------------------------------------------------------
$x2proj = New-Object System.Xml.XmlDocument
$x2proj.Load((Join-Path $repo "XComCoop\XComCoop.x2proj"))
$msbuild = New-Object System.Xml.XmlNamespaceManager($x2proj.NameTable)
$msbuild.AddNamespace("m", "http://schemas.microsoft.com/developer/msbuild/2003")
$publishedId = $x2proj.SelectSingleNode("/m:Project/m:PropertyGroup/m:SteamPublishID", $msbuild).InnerText.Trim()
if ($publishedId -notmatch '^\d+$') {
    throw "No Workshop item ID (SteamPublishID) in XComCoop.x2proj."
}

if ([string]::IsNullOrEmpty($SdkPath)) {
    $steam = (Get-ItemProperty "HKCU:\Software\Valve\Steam" -ErrorAction SilentlyContinue).SteamPath
    $libraries = @()
    if ($steam) {
        $libraries += $steam
        $vdfPath = Join-Path $steam "steamapps\libraryfolders.vdf"
        if (Test-Path $vdfPath) {
            foreach ($m in (Select-String -Path $vdfPath -Pattern '"path"\s+"([^"]+)"' -AllMatches).Matches) {
                $libraries += $m.Groups[1].Value -replace '\\\\', '\'
            }
        }
    }
    foreach ($library in ($libraries | Select-Object -Unique)) {
        $candidate = Join-Path $library "steamapps\common\XCOM 2 War of the Chosen SDK"
        if (Test-Path (Join-Path $candidate "XComGame")) {
            $SdkPath = $candidate
            break
        }
    }
}
# The same folder ModBuddy uploads: <SDK>\XComGame\Mods\XComCoop, where the build puts the mod.
$content = Join-Path $SdkPath "XComGame\Mods\XComCoop"
if ([string]::IsNullOrEmpty($SdkPath) -or !(Test-Path (Join-Path $content "Script\XComCoop.u"))) {
    throw "No built mod at '$content'. Build it first, or pass -SdkPath."
}

$buildId = ""
$buildInfo = Join-Path $repo "XComCoop\Src\XComCoop\Classes\XComCoop_BuildInfo.uc"
if (Test-Path $buildInfo) {
    $match = Select-String -Path $buildInfo -Pattern 'BUILD_ID = "([^"]+)"'
    if ($match) {
        $buildId = $match.Matches[0].Groups[1].Value
    }
}
if ([string]::IsNullOrEmpty($ChangeNote)) {
    $ChangeNote = if ($buildId) { "Build $buildId" } else { "Update" }
}

# --- steamcmd -----------------------------------------------------------------------------------
if ([string]::IsNullOrEmpty($SteamCmd)) {
    $SteamCmd = "C:\steamcmd\steamcmd.exe"
    if (!(Test-Path $SteamCmd)) {
        $onPath = Get-Command steamcmd.exe -ErrorAction SilentlyContinue
        if ($onPath) {
            $SteamCmd = $onPath.Source
        }
    }
}
if (!(Test-Path $SteamCmd)) {
    throw "steamcmd.exe not found. Download it from https://developer.valvesoftware.com/wiki/SteamCMD, unzip it to C:\steamcmd, or pass -SteamCmd."
}
if ([string]::IsNullOrEmpty($SteamUser)) {
    $SteamUser = Read-Host "Steam login name (the one you log in to Steam with)"
}

# Only the fields below are sent; the ones left out (title, description, previewfile, tags,
# visibility) keep what the Workshop item has. Backslashes are escaped, as in Valve's example.
function Format-VdfString([string] $s) {
    return '"' + (($s -replace '\\', '\\') -replace '"', '\"') + '"'
}
$vdf = Join-Path $env:TEMP "XComCoop_workshop_item.vdf"
$lines = @(
    '"workshopitem"',
    '{',
    "`t""appid""`t""268500""",
    "`t""publishedfileid""`t""$publishedId""",
    "`t""contentfolder""`t$(Format-VdfString $content)",
    "`t""changenote""`t$(Format-VdfString $ChangeNote)",
    '}'
)
[System.IO.File]::WriteAllLines($vdf, $lines, (New-Object System.Text.UTF8Encoding($false)))

Write-Host "Publishing '$content' to Workshop item $publishedId ($ChangeNote)."
Write-Host "Title, description and picture on Steam are left as they are."
& $SteamCmd +login $SteamUser +workshop_build_item $vdf +quit
$exitCode = $LASTEXITCODE
Remove-Item $vdf -ErrorAction SilentlyContinue
if ($exitCode -ne 0) {
    throw "steamcmd failed (exit code $exitCode). See its output above."
}
Write-Host "Done. Check the item's 'Updated' time on its Workshop page."
