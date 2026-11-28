# Adds Pillar to Discord on this Windows PC: Stable, PTB and Canary.
#
#   powershell -ExecutionPolicy Bypass -File install.ps1             add Pillar to every Discord found
#   powershell -ExecutionPolicy Bypass -File install.ps1 status      show what is installed where
#   powershell -ExecutionPolicy Bypass -File install.ps1 uninstall   remove Pillar again
#   powershell -ExecutionPolicy Bypass -File install.ps1 repair      put the line back where an update removed it
#
# Or, without downloading anything first, in PowerShell:
#   irm https://getpillar.dev/win.ps1 | iex
#
# It copies a few small scripts into Pillar's own folder (%APPDATA%\Prism\loader)
# and adds one line to a loader file Discord keeps in your user folder. Discord
# itself is not modified. Close Discord completely before running.
#
# Discord replaces that loader file when it updates itself, so install also
# adds a scheduled task, "Pillar repair", that runs "repair" at sign-in and
# every fifteen minutes. It only puts that one line back, never downloads
# anything, and uninstall removes it. No administrator rights are needed.

param([string]$Action = "install")
$ErrorActionPreference = "Stop"

$Mark = "// prism-loader"
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Prism = Join-Path $env:APPDATA "Prism"
$Loader = Join-Path $Prism "loader"
$TaskName = "Pillar repair"
$Utf8 = New-Object System.Text.UTF8Encoding $false   # no byte-order mark

if (@("install", "uninstall", "status", "repair") -notcontains $Action) {
  Write-Host "usage: install.ps1 [install|uninstall|status|repair]"
  exit 2
}

# repair runs on its own; with Pillar removed it has nothing to do.
if ($Action -eq "repair" -and -not (Test-Path (Join-Path $Loader "main.js"))) { exit 0 }

if ($Action -eq "install") {
  $files = @("main.js", "preload.js", "verify.js", "..\signing-keys.txt", "install.ps1")
  foreach ($f in $files) {
    if (-not (Test-Path (Join-Path $Here $f))) {
      Write-Host "Missing $(Join-Path $Here $f). Run this from the desktop folder of prism-loader."
      exit 1
    }
  }
  New-Item -ItemType Directory -Force -Path $Loader | Out-Null
  foreach ($f in $files) {
    $from = (Resolve-Path (Join-Path $Here $f)).Path
    $to = Join-Path $Loader (Split-Path -Leaf $f)
    # Skipped when it already is that copy (repair runs from there).
    if ($from -ne $to) { Copy-Item -Force $from $to }
  }
}

# The path goes inside a JavaScript string: backslashes and quotes escaped.
$escaped = (Join-Path $Loader "main.js").Replace("\", "\\").Replace('"', '\"')
$Line = "try{require(`"$escaped`")}catch(e){console.error(`"[Prism] loader failed`",e)} $Mark"

# Where each Discord keeps its loader file:
#   newer: %LOCALAPPDATA%\Discord\app-<version>\modules\discord_desktop_core-<n>\discord_desktop_core\index.js
#   older: %APPDATA%\discord\<version>\modules\discord_desktop_core\index.js
$builds = @(
  @{ Name = "Discord"; Local = "Discord"; Roaming = "discord" },
  @{ Name = "Discord PTB"; Local = "DiscordPTB"; Roaming = "discordptb" },
  @{ Name = "Discord Canary"; Local = "DiscordCanary"; Roaming = "discordcanary" }
)

function Read-Text($path) { return [System.IO.File]::ReadAllText($path) }
function Write-Text($path, $text) {
  $tmp = "$path.prism-tmp"
  [System.IO.File]::WriteAllText($tmp, $text, $Utf8)
  Move-Item -Force $tmp $path
}
function Without-Mark($text) {
  return (($text -split "`n") | Where-Object { -not $_.Contains($Mark) }) -join "`n"
}

$found = 0
foreach ($b in $builds) {
  $indexes = @()
  $local = Join-Path $env:LOCALAPPDATA $b.Local
  if (Test-Path $local) {
    $indexes += Get-ChildItem -Path $local -Directory -Filter "app-*" -ErrorAction SilentlyContinue | ForEach-Object {
      Get-ChildItem -Path (Join-Path $_.FullName "modules") -Directory -Filter "discord_desktop_core-*" -ErrorAction SilentlyContinue | ForEach-Object {
        Join-Path $_.FullName "discord_desktop_core\index.js"
      }
    }
  }
  $roaming = Join-Path $env:APPDATA $b.Roaming
  if (Test-Path $roaming) {
    $indexes += Get-ChildItem -Path $roaming -Directory -ErrorAction SilentlyContinue | ForEach-Object {
      Join-Path $_.FullName "modules\discord_desktop_core\index.js"
    }
  }
  foreach ($index in $indexes) {
    if (-not (Test-Path $index)) { continue }
    $found++
    $version = (Split-Path -Leaf (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $index))))) -replace "^app-", ""
    if ($index -like "$roaming*") { $version = Split-Path -Leaf (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $index))) }
    $label = "$($b.Name) $version"
    $text = Read-Text $index
    $has = $text.Contains($Mark)
    switch ($Action) {
      "status" {
        if ($has) { Write-Host "${label}: Pillar installed" } else { Write-Host "${label}: not installed" }
      }
      "install" {
        Write-Text $index ($Line + "`n" + (Without-Mark $text))
        Write-Host "${label}: Pillar added"
      }
      "repair" {
        if (-not $has) {
          Write-Text $index ($Line + "`n" + $text)
          Add-Content -Path (Join-Path $Prism "repair.log") -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm') ${label}: Pillar put back after a Discord update"
        }
      }
      "uninstall" {
        if ($has) {
          Write-Text $index (Without-Mark $text)
          Write-Host "${label}: Pillar removed"
        } else {
          Write-Host "${label}: nothing to remove"
        }
      }
    }
  }
}

if ($found -eq 0) {
  if ($Action -eq "repair") { exit 0 }
  Write-Host "No Discord install found."
  Write-Host "Open Discord (Stable, PTB or Canary) once so it finishes setting itself up, close it, and run this again."
  exit 1
}

function Stop-RepairTask {
  try { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop } catch { }
}

function Start-RepairTask {
  $script = Join-Path $Loader "install.ps1"
  # conhost --headless runs it without flashing a window every fifteen minutes.
  $taskArgs = "--headless powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`" repair"
  $act = New-ScheduledTaskAction -Execute "conhost.exe" -Argument $taskArgs
  $every = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 15)
  $logon = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
  $about = "Puts Pillar back after Discord updates itself. Downloads nothing."
  Stop-RepairTask
  try {
    Register-ScheduledTask -TaskName $TaskName -Description $about -Action $act -Trigger @($every, $logon) -Settings $settings -ErrorAction Stop | Out-Null
  } catch {
    # Some PCs don't let ordinary accounts add a sign-in trigger; the timer alone still works.
    Register-ScheduledTask -TaskName $TaskName -Description $about -Action $act -Trigger $every -Settings $settings -ErrorAction Stop | Out-Null
  }
}

switch ($Action) {
  "install" {
    try { Start-RepairTask } catch { Write-Host "Couldn't add the repair task ($($_.Exception.Message)); run this again after Discord updates." }
    Write-Host ""
    if ($env:PILLAR_REOPENS) { Write-Host "Done." } else { Write-Host "Done. Close Discord completely (right-click its tray icon, Quit) and open it again." }
    Write-Host "Pillar is at the bottom of Discord's settings sidebar."
    Write-Host "It puts itself back after Discord updates."
    Write-Host "Pillar's files and log are in: $Prism"
  }
  "uninstall" {
    Stop-RepairTask
    if (Test-Path $Loader) { Remove-Item -Recurse -Force $Loader }
    Write-Host ""
    if ($env:PILLAR_REOPENS) { Write-Host "Done." } else { Write-Host "Done. Close Discord completely and open it again." }
    Write-Host "Your Pillar settings are still in $Prism; delete that folder to remove them too."
  }
}
