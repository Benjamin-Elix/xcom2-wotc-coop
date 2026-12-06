Param(
    [string] $SteamUser,    # your Steam login name; asked for if left out. Not stored anywhere.
    [string] $SteamCmd,     # path to steamcmd.exe; default C:\steamcmd\steamcmd.exe, then PATH
    [string] $SdkPath,      # the path ending in "XCOM 2 War of the Chosen SDK"; found in the Steam libraries if left out
    [string] $ChangeNote,   # the Workshop change note; default: the build ID
    [switch] $Picture,      # send XComCoop\ModPreview.jpg as the preview picture (no files)
    [switch] $Text          # send the project's description, replacing the one on Steam (no files)
)
# Publishes the built mod to its Workshop item (SteamPublishID in XComCoop.x2proj) with Valve's
# steamcmd, and changes only the files and the change note. The title, the description, the preview
# picture, the tags and who can see the item stay as they are on Steam, where the user edits them.
# ModBuddy's Publish cannot leave them alone (see the end of build.ps1).
#
# -Picture and -Text change the page instead, and then no files are sent. -Picture sends
# XComCoop\ModPreview.jpg. -Text sends <Description> from XComCoop.x2proj (BBCode) and replaces the
# text on Steam, so use it only when the project's text should go up.
#
# Build first (build.ps1, or Ctrl+Shift+B in ModBuddy). steamcmd asks for the password and the Steam
# Guard code itself, the first time; nothing of that passes through this script.
#   powershell -ExecutionPolicy Bypass -File .scripts\publish.ps1
#   powershell -ExecutionPolicy Bypass -File .scripts\publish.ps1 -Picture -Text
# steamcmd: https://developer.valvesoftware.com/wiki/SteamCMD (unzip to C:\steamcmd).

$ErrorActionPreference = "Stop"
$repo = Split-Path (Split-Path $MyInvocation.MyCommand.Path)
$pageOnly = $Picture -or $Text

# --- The Workshop item ----------------------------------------------------------------------------
$x2proj = New-Object System.Xml.XmlDocument
$x2proj.Load((Join-Path $repo "XComCoop\XComCoop.x2proj"))
$msbuild = New-Object System.Xml.XmlNamespaceManager($x2proj.NameTable)
$msbuild.AddNamespace("m", "http://schemas.microsoft.com/developer/msbuild/2003")
$publishedId = $x2proj.SelectSingleNode("/m:Project/m:PropertyGroup/m:SteamPublishID", $msbuild).InnerText.Trim()
if ($publishedId -notmatch '^\d+$') {
    throw "No Workshop item ID (SteamPublishID) in XComCoop.x2proj."
}

# --- The page: picture and text -------------------------------------------------------------------
if ($Picture) {
    # Steam takes a preview picture of less than 1 MB.
    $preview = Join-Path $repo "XComCoop\ModPreview.jpg"
    if (!(Test-Path $preview)) {
        throw "No XComCoop\ModPreview.jpg."
    }
    $previewBytes = (Get-Item $preview).Length
    if ($previewBytes -ge 1MB) {
        throw "XComCoop\ModPreview.jpg is $previewBytes bytes; Steam takes less than 1 MB."
    }
}
if ($Text) {
    # steamcmd reads the item file as Valve KeyValues. Whether it turns \" and \\ back into " and \
    # is not documented, so the text may hold neither. Its line breaks go in as they are, inside the
    # quotes. Steam takes at most 8000 bytes; older KeyValues readers cut a value at 4096.
    $descriptionNode = $x2proj.SelectSingleNode("/m:Project/m:PropertyGroup/m:Description", $msbuild)
    $description = ""
    if ($descriptionNode) {
        $description = ($descriptionNode.InnerText -replace "`r`n", "`n").Trim()
    }
    if ([string]::IsNullOrWhiteSpace($description)) {
        throw "No <Description> in XComCoop.x2proj."
    }
    if ($description -match '["\\]') {
        throw "The <Description> in XComCoop.x2proj has a double quote or a backslash. Write it without them."
    }
    $descriptionBytes = [System.Text.Encoding]::UTF8.GetByteCount($description)
    if ($descriptionBytes -gt 8000) {
        throw "The <Description> in XComCoop.x2proj is $descriptionBytes bytes; Steam takes at most 8000."
    }
    if ($descriptionBytes -gt 4000) {
        Write-Warning "The text is $descriptionBytes bytes. Check on the Workshop page that it arrived whole."
    }
}

# --- The build ------------------------------------------------------------------------------------
$content = ""
if (!$pageOnly) {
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
    if ([string]::IsNullOrEmpty($SdkPath) -or !(Test-Path (Join-Path $SdkPath "XComGame\Mods\XComCoop\Script\XComCoop.u"))) {
        throw "No built mod in '$SdkPath\XComGame\Mods\XComCoop'. Build it first, or pass -SdkPath."
    }
    $content = Join-Path $SdkPath "XComGame\Mods\XComCoop"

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
}

# --- steamcmd -------------------------------------------------------------------------------------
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

# Only the fields below are sent; the ones left out keep what the Workshop item has. Backslashes are
# escaped, as in Valve's example.
function Format-VdfString([string] $s) {
    return '"' + (($s -replace '\\', '\\') -replace '"', '\"') + '"'
}
$vdf = Join-Path $env:TEMP "XComCoop_workshop_item.vdf"
$lines = @(
    '"workshopitem"',
    '{',
    "`t""appid""`t""268500""",
    "`t""publishedfileid""`t""$publishedId"""
)
if (!$pageOnly) {
    $lines += "`t""contentfolder""`t$(Format-VdfString $content)"
    $lines += "`t""changenote""`t$(Format-VdfString $ChangeNote)"
}
if ($Picture) {
    $lines += "`t""previewfile""`t$(Format-VdfString $preview)"
}
if ($Text) {
    $lines += "`t""description""`t$(Format-VdfString $description)"
}
$lines += '}'
[System.IO.File]::WriteAllLines($vdf, $lines, (New-Object System.Text.UTF8Encoding($false)))

if ($pageOnly) {
    if ($Picture) {
        Write-Host "Sending XComCoop\ModPreview.jpg as the picture of Workshop item $publishedId."
    }
    if ($Text) {
        Write-Host "Sending the text from XComCoop.x2proj ($descriptionBytes bytes) to Workshop item $publishedId. It replaces the text on Steam."
    }
    Write-Host "No files are sent."
} else {
    Write-Host "Publishing '$content' to Workshop item $publishedId ($ChangeNote)."
    Write-Host "The title, the text and the picture on Steam are left as they are."
}
& $SteamCmd +login $SteamUser +workshop_build_item $vdf +quit
$exitCode = $LASTEXITCODE
Remove-Item $vdf -ErrorAction SilentlyContinue
if ($exitCode -ne 0) {
    throw "steamcmd failed (exit code $exitCode). See its output above."
}
Write-Host "Done. Reload the item's Workshop page and check what you sent."
