# esro-bot.ps1 - ESRO bot: launch, log in, enter the world, apply settings, keep the
# session alive, reconnect when the server drops it, and write a log the user can send back.
#
# Run it from an elevated PowerShell:
#   powershell -ExecutionPolicy Bypass -File esro-bot.ps1
#
# What is proven on real runs: launching the client, typing the account and password,
# the PIN keypad, leaving character creation, selecting the character, entering the world,
# opening the macro panel, turning Auto-Hunt on, and looting items.
# What is NOT implemented, and is logged as refused rather than faked: movement, Auto Store,
# and the companion's Auto-Loot switch (its window has never been found).
# The Auto-Potion thresholds are read from the client and never written.

param(
  [string]$ConfigPath = '',
  [string]$LogsRoot = ''
)

$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'esro-lib.ps1')

# ---------------------------------------------------------------- config

function New-DefaultConfig([string]$path) {
  $example = Join-Path $here 'config.example.json'
  if (Test-Path $example) {
    Copy-Item $example $path -Force
  } else {
    Write-Host ("missing " + $example + " and no config at " + $path)
  }
}

$logsRoot = if ($LogsRoot) { $LogsRoot } else { Join-Path $here 'logs' }
New-Item -ItemType Directory -Force $logsRoot | Out-Null
Start-Logging $logsRoot
Write-Action 'start' ('bot ' + $script:BotVersion + ' starting')

if (-not $ConfigPath) { $ConfigPath = Join-Path $here 'config.json' }
if (-not (Test-Path $ConfigPath)) {
  New-DefaultConfig $ConfigPath
  Write-Action 'config' ('no config found, wrote a fresh one at ' + $ConfigPath + ' - fill in account, password and PIN, then run again')
  Write-SessionTail 'stopped: no config'
  Write-Host ('Log: ' + $script:LogPath)
  exit 1
}

try {
  $config = Get-Content $ConfigPath -Raw | ConvertFrom-Json
} catch {
  Write-Problem ('config.json could not be read: ' + $_.Exception.Message)
  Write-SessionTail 'stopped: bad config'
  Write-Host ('Log: ' + $script:LogPath)
  exit 1
}

if ($env:ESRO_PASS) { $config.account.password = $env:ESRO_PASS }
if (-not $config.account.username -or -not $config.account.password) {
  Write-Problem 'config.json has no account username or password'
  Write-SessionTail 'stopped: no credentials'
  Write-Host ('Log: ' + $script:LogPath)
  exit 1
}
Write-Action 'config' ('loaded ' + $ConfigPath)

$clientRoot = $config.client.root
if ($env:ESRO_CLIENT_ROOT) { $clientRoot = $env:ESRO_CLIENT_ROOT }
$launcher = Join-Path $clientRoot $config.client.launcher
Write-Action 'client' ('client folder ' + $clientRoot)

$stopFile = Join-Path $here 'STOP'
if (Test-Path $stopFile) { Remove-Item $stopFile -Force -ErrorAction SilentlyContinue }

# ---------------------------------------------------------------- helpers

$script:MainWindow = $null
$script:MainProcess = $null
$script:Rect = $null
$script:Result = 'unknown'
$script:HeaderWritten = $false

function Get-Rect($handle) {
  $r = New-Object W+RECT
  [void][W]::GetWindowRect($handle, [ref]$r)
  return $r
}

function Stop-GameProcesses {
  foreach ($pn in @($config.client.process, 'Silkroad', 'MacroAutoLogin', 'replacer')) {
    Get-Process -Name $pn -ErrorAction SilentlyContinue | ForEach-Object {
      Write-Action 'cleanup' ('closing leftover ' + $_.ProcessName + ' (pid ' + $_.Id + ')')
      try { $_.Kill() } catch { }
    }
  }
  Start-Sleep -Seconds 3
}

function Start-Client {
  if (-not (Test-Path $launcher)) {
    Write-Problem ('launcher not found at ' + $launcher)
    return $false
  }
  # If the game or its launcher is already up, wait for the game window instead of killing
  # anything: the launcher may be mid-patch and killing it there could leave the client broken.
  $clientUp = Get-Process -Name $config.client.process -ErrorAction SilentlyContinue
  $launcherUp = Get-Process -Name ([System.IO.Path]::GetFileNameWithoutExtension($config.client.launcher)) -ErrorAction SilentlyContinue
  if ($clientUp -or $launcherUp) {
    Write-Action 'launch' 'the game or its launcher is already running; waiting for the game window instead of starting it again'
    for ($w = 0; $w -lt 36; $w++) {
      $p0 = Get-Process -Name $config.client.process -ErrorAction SilentlyContinue | Select-Object -First 1
      if ($p0) {
        $w0 = Get-GameWindow $p0.Id
        if ($w0) {
          $script:MainProcess = $p0
          $script:MainWindow = $w0.H
          $script:Rect = Get-Rect $w0.H
          $geometry = Get-ClientGeometry $w0
          Write-Action 'launch' ('using the client that is already running: ' + $geometry)
          Write-SessionHeader $config $geometry
          if ($config.client.expectedWindow -and (('' + $w0.W + 'x' + $w0.Hh) -ne $config.client.expectedWindow)) {
            Write-Problem ('client window is ' + $w0.W + 'x' + $w0.Hh + ' but the coordinates in this bot were measured at ' + $config.client.expectedWindow + '; clicks may land in the wrong place')
          }
          return $true
        }
      }
      Start-Sleep -Seconds 5
    }
    Write-Action 'launch' 'nothing appeared after waiting three minutes; starting the game from scratch'
  }
  Stop-GameProcesses
  for ($attempt = 1; $attempt -le 3; $attempt++) {
    $existing = Get-Process -Name $config.client.process -ErrorAction SilentlyContinue
    if ($existing) { break }
    Write-Action 'launch' ('starting ' + $config.client.launcher + ' (attempt ' + $attempt + ')')
    try { $lp = Start-Process -FilePath $launcher -WorkingDirectory $clientRoot -PassThru } catch { Write-Problem ('launcher would not start: ' + $_.Exception.Message); return $false }
    for ($t = 0; $t -lt 60; $t += 5) {
      Start-Sleep -Seconds 5
      $p = Get-Process -Name $config.client.process -ErrorAction SilentlyContinue | Select-Object -First 1
      if ($p) { break }
    }
    $p = Get-Process -Name $config.client.process -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($p) { break }
    Write-Action 'launch' ('client did not appear within 60 seconds, trying the launcher again')
  }
  $proc = Get-Process -Name $config.client.process -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $proc) {
    Write-Problem 'the game client never started'
    return $false
  }
  $script:MainProcess = $proc
  for ($t = 0; $t -lt 40; $t++) {
    $win = Get-GameWindow $proc.Id
    if ($win) { break }
    Start-Sleep -Seconds 1
  }
  if (-not $win) {
    Write-Problem 'the client window never appeared'
    return $false
  }
  $script:MainWindow = $win.H
  $script:Rect = Get-Rect $win.H
  $geometry = Get-ClientGeometry $win
  Write-Action 'launch' ('client window is up: ' + $geometry)
  Write-SessionHeader $config $geometry
  if ($config.client.expectedWindow -and (('' + $win.W + 'x' + $win.Hh) -ne $config.client.expectedWindow)) {
    Write-Problem ('client window is ' + $win.W + 'x' + $win.Hh + ' but the coordinates in this bot were measured at ' + $config.client.expectedWindow + '; clicks may land in the wrong place')
  }
  return $true
}

function Wait-ScreenChange([long]$before, [int]$seconds, [long]$threshold) {
  for ($i = 0; $i -lt ($seconds * 2); $i++) {
    Start-Sleep -Milliseconds 500
    $now = Get-ShotSignature $script:MainWindow
    if ([Math]::Abs($now - $before) -gt $threshold) { return $true }
  }
  return $false
}

function Invoke-Login {
  [void](Set-Foreground $script:MainWindow)
  $before = Get-ShotSignature $script:MainWindow
  Write-Action 'login' 'typing the account name and password'
  Invoke-ClientClick $script:Rect 432 368 'the account field on the login form'
  Start-Sleep -Milliseconds 700
  [W]::TypeText($config.account.username)
  Start-Sleep -Milliseconds 500
  Invoke-ClientKey 0x09 'tab to the password field'
  Start-Sleep -Milliseconds 400
  [W]::TypeText($config.account.password)
  Start-Sleep -Milliseconds 500
  Invoke-ClientKey 0x0D 'submit the login form'
  $changed = Wait-ScreenChange $before 20 100000
  if ($changed) {
    Write-Action 'login' 'the login form was accepted'
  } else {
    Write-Action 'login' 'the screen did not change after the login form; going on to the PIN step anyway'
  }
  Save-SessionShot $script:MainWindow 'after-login'
  return $changed
}

function Invoke-Pin {
  if (-not $config.account.pin) {
    Write-Action 'pin' 'no PIN in the config; skipping the PIN step'
    return $true
  }
  $digits = [string]$config.account.pin
  $keypad = @{ '1' = @(404, 246); '2' = @(461, 246); '3' = @(518, 246); '4' = @(404, 298); '5' = @(461, 298); '6' = @(518, 298); '7' = @(404, 350); '8' = @(461, 350); '9' = @(518, 350); '0' = @(461, 398) }
  [void](Set-Foreground $script:MainWindow)
  Write-Action 'pin' 'opening the character lock'
  Invoke-ClientClick $script:Rect 537 588 'the button that opens the character lock'
  Start-Sleep -Milliseconds 1500
  Save-SessionShot $script:MainWindow 'pin-dialog'
  $entered = 0
  foreach ($ch in $digits.ToCharArray()) {
    $k = [string]$ch
    if (-not $keypad.ContainsKey($k)) {
      Write-Problem ('the PIN contains a character that is not on the keypad: ' + $k)
      break
    }
    $pt = $keypad[$k]
    Invoke-ClientClick $script:Rect $pt[0] $pt[1] ('PIN digit ' + ($entered + 1))
    Start-Sleep -Milliseconds 1500
    $entered = $entered + 1
  }
  Write-Action 'pin' ('entered ' + $entered + ' of ' + $digits.Length + ' digits')
  Save-SessionShot $script:MainWindow 'pin-entered'
  for ($i = 1; $i -le 3; $i++) {
    Invoke-ClientClick $script:Rect 330 375 'confirm the character lock'
    Start-Sleep -Seconds 3
    Save-SessionShot $script:MainWindow ('pin-confirm-' + $i)
  }
  Write-Action 'pin' 'character lock submitted'
  return ($entered -eq $digits.Length)
}

function Invoke-CharacterSelect {
  [void](Set-Foreground $script:MainWindow)
  Write-Action 'character' 'leaving the character creation screen'
  Invoke-ClientClick $script:Rect 210 250 'leave region select'
  Start-Sleep -Seconds 5
  Invoke-ClientClick $script:Rect 745 588 'cancel out of character creation to reach the character list'
  Start-Sleep -Seconds 4
  Save-SessionShot $script:MainWindow 'character-list'
  Write-Action 'character' ('selecting the character and pressing Start (' + $config.character.name + ')')
  Invoke-ClientClick $script:Rect 403 300 'select the character in the list'
  Start-Sleep -Seconds 2
  $before = Get-ShotSignature $script:MainWindow
  Invoke-ClientClick $script:Rect 531 588 'the Start button'
  return $before
}

function Wait-World([long]$charSelectSignature) {
  Write-Action 'world' 'waiting for the world to load'
  for ($i = 0; $i -lt 60; $i++) {
    Start-Sleep -Seconds 1
    if (Test-DisconnectBox $script:MainWindow) {
      Write-Action 'world' 'the client showed the disconnect box before the world loaded'
      return $false
    }
    $now = Get-ShotSignature $script:MainWindow
    if ([Math]::Abs($now - $charSelectSignature) -gt 30000) {
      Start-Sleep -Seconds 6
      Save-SessionShot $script:MainWindow 'world-entry'
      Write-Action 'world' 'the screen changed away from character select; assuming the world is up (not pixel-verified)'
      return $true
    }
  }
  Write-Problem 'the world never loaded within 60 seconds'
  return $false
}

function Invoke-MacroSettings {
  [void](Set-Foreground $script:MainWindow)
  Write-Action 'settings' 'opening the macro panel'
  Invoke-ClientClick $script:Rect 778 313 'open the macro panel'
  Start-Sleep -Milliseconds 1500
  Save-SessionShot $script:MainWindow 'macro-panel'

  if ($config.features.autoHunt) {
    Write-Action 'settings' 'turning Auto-Hunt on'
    Invoke-ClientClick $script:Rect 418 373 'the Auto-Hunt switch'
    Start-Sleep -Milliseconds 1500
    Save-SessionShot $script:MainWindow 'auto-hunt'
  } else {
    Write-Action 'settings' 'Auto-Hunt left alone because the config says so'
  }

  if ($config.features.readPotionThresholds) {
    Write-Action 'settings' 'reading the Auto-Potion thresholds (nothing is changed)'
    Invoke-ClientClick $script:Rect 492 256 'open the Auto-Potion dialog'
    Start-Sleep -Milliseconds 1500
    Save-SessionShot $script:MainWindow 'potion-dialog'
    $hp = Measure-SliderRow $script:MainWindow 244 240 570
    $mp = Measure-SliderRow $script:MainWindow 319 240 570
    Write-Detail ('potion HP ' + $hp)
    Write-Detail ('potion MP ' + $mp)
    if ($hp -match 'pct=([0-9.]+)') {
      Write-Action 'settings' ('Auto-Potion HP threshold is ' + $matches[1] + '% (read from the client, not changed)')
    } else {
      Write-Action 'settings' ('Auto-Potion HP threshold could not be read (' + $hp + ')')
    }
    if ($mp -match 'pct=([0-9.]+)') {
      Write-Action 'settings' ('Auto-Potion MP threshold is ' + $matches[1] + '% (read from the client, not changed)')
    } else {
      Write-Action 'settings' ('Auto-Potion MP threshold could not be read (' + $mp + ')')
    }
    Invoke-ClientClick $script:Rect 382 621 'cancel the Auto-Potion dialog so nothing is written'
    Start-Sleep -Milliseconds 1000
    Save-SessionShot $script:MainWindow 'potion-cancelled'
  }

  if ($config.features.autoLoot) {
    Write-Action 'settings' 'Auto-Loot was asked for but this bot has not found the companion loot window; nothing was switched'
  }
  if ($config.features.movement) {
    Write-Action 'settings' 'movement was asked for but is not implemented yet; the character will not be moved'
  }
  if ($config.features.autoStore) {
    Write-Action 'settings' 'Auto Store was asked for but is not implemented yet; nothing will be sold or stored'
  }

  Write-Action 'settings' 'closing the macro panel'
  Invoke-ClientClick $script:Rect 778 313 'close the macro panel'
  Start-Sleep -Milliseconds 1000
  Save-SessionShot $script:MainWindow 'macro-closed'
}

function Watch-Session([int]$minutes) {
  Write-Action 'watch' ('watching the session; the bot will reconnect if the server drops it' + $(if ($minutes -gt 0) { ' (limit ' + $minutes + ' minutes)' } else { '' }))
  $started = Get-Date
  $lastBeat = Get-Date
  $beatEvery = [int]$config.session.heartbeatSeconds
  if ($beatEvery -le 0) { $beatEvery = 30 }
  while ($true) {
    Start-Sleep -Milliseconds 250
    if (Test-Path $stopFile) {
      Write-Action 'watch' 'stop file found, stopping'
      return 'stopped'
    }
    if ($minutes -gt 0 -and ((Get-Date) - $started).TotalMinutes -ge $minutes) {
      Write-Action 'watch' 'time limit reached, stopping'
      return 'stopped'
    }
    if (Test-DisconnectBox $script:MainWindow) {
      Save-SessionShot $script:MainWindow 'disconnected'
      $sock = Get-GameSocket $script:MainProcess.Id
      Write-Action 'watch' ('the server disconnected the session (socket: ' + $sock + ')')
      Write-Detail ('disconnect at ' + (Get-Date).ToString('HH:mm:ss.fff') + ' socket=' + $sock + ' clientAlive=' + (-not $script:MainProcess.HasExited))
      return 'dropped'
    }
    $alive = $true
    try { $alive = -not $script:MainProcess.HasExited } catch { $alive = $false }
    if (-not $alive) {
      Write-Action 'watch' 'the client process closed itself'
      return 'dropped'
    }
    if (((Get-Date) - $lastBeat).TotalSeconds -ge $beatEvery) {
      $lastBeat = Get-Date
      Write-Action 'watch' ('still in the world, socket ' + (Get-GameSocket $script:MainProcess.Id))
    }
  }
}

function Close-Session {
  if ($script:MainWindow) {
    try {
      Write-Action 'close' 'closing the client so the session ends cleanly'
      [void][W]::PostMessage($script:MainWindow, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
      Start-Sleep -Seconds 8
      if ($script:MainProcess -and -not $script:MainProcess.HasExited) { $script:MainProcess.Kill() }
      Start-Sleep -Seconds 4
    } catch { Write-Detail ('close error ' + $_) }
  }
}

function Save-SessionBundle {
  $zip = $script:SessionDir + '.zip'
  try {
    if (Test-Path $zip) { Remove-Item $zip -Force }
    Compress-Archive -Path (Join-Path $script:SessionDir '*') -DestinationPath $zip -Force
    Write-Action 'log' ('session bundle written: ' + $zip)
  } catch { Write-Detail ('zip failed ' + $_) }
  return $zip
}

# ---------------------------------------------------------------- main

$exitCode = 0
try {
  $reconnects = 0
  $attempt = 0
  while ($true) {
    $attempt = $attempt + 1
    Write-Action 'session' ('starting session attempt ' + $attempt)
    if (-not (Start-Client)) {
      $script:Result = 'stopped: the client would not start'
      $exitCode = 1
      break
    }
    [void](Invoke-Login)
    [void](Invoke-Pin)
    Start-Sleep -Seconds 4
    Save-SessionShot $script:MainWindow 'after-pin'
    $charSig = Invoke-CharacterSelect
    if (-not (Wait-World $charSig)) {
      Write-Action 'session' 'could not reach the world on this attempt'
      Close-Session
      $script:Result = 'stopped: could not reach the world'
      $exitCode = 1
      break
    }
    Invoke-MacroSettings
    $outcome = Watch-Session ([int]$config.session.maxMinutes)
    if ($outcome -eq 'stopped') {
      $script:Result = 'stopped by the user or by the time limit'
      break
    }
    Close-Session
    $reconnects = $reconnects + 1
    if (-not $config.session.reconnectOnDrop) {
      $script:Result = 'stopped: the session was dropped and reconnecting is turned off in the config'
      break
    }
    if ($reconnects -gt [int]$config.session.maxReconnects) {
      $script:Result = ('stopped: dropped ' + $reconnects + ' times, which is the limit in the config')
      break
    }
    $delay = [int]$config.session.reconnectDelaySeconds
    if ($delay -lt 5) { $delay = 5 }
    Write-Action 'reconnect' ('waiting ' + $delay + ' seconds before logging back in (drop ' + $reconnects + ' of ' + $config.session.maxReconnects + ')')
    Start-Sleep -Seconds $delay
  }
} catch {
  Write-Problem ('the bot stopped on an error: ' + $_.Exception.Message)
  Write-Detail ('stack ' + $_.ScriptStackTrace)
  $script:Result = 'stopped on an error'
  $exitCode = 1
} finally {
  Close-Session
  if (-not $script:HeaderWritten -and $config) { Write-SessionHeader $config 'client window never appeared' }
  Write-SessionTail $script:Result
  $zip = Save-SessionBundle
  Write-Host ''
  Write-Host ('Session log : ' + $script:LogPath)
  Write-Host ('Send this   : ' + $zip)
}
exit $exitCode
