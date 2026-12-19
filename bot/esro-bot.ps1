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

# Nothing may touch the game until the engine is known to be complete.
$engineProblems = @(Test-Engine)
if ($engineProblems.Count -gt 0) {
  foreach ($p in $engineProblems) { Write-Problem ('engine incomplete: ' + $p) }
  Write-Action 'start' 'the game was not touched'
  Write-SessionTail 'stopped: the engine is incomplete'
  Write-Host ('Log: ' + $script:LogPath)
  exit 1
}
Write-Action 'start' 'engine check passed: every native type and helper is present'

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
$script:Window = $null
$script:Rect = $null
$script:Result = 'unknown'
$script:HeaderWritten = $false
$script:LeaveClientAlone = $false
# ---------------------------------------------------------------- ui geometry
# No window size is assumed anywhere. Every point below is expressed relative to the
# measured client window: the middle of it, or one of its edges. The offsets are the
# measurements taken from the game's own UI, so the same table works on any window size.
$script:Ui = @{
  'login.id'      = @{ a = 'center';      x = 29;    y = 53.5 }
  'pin.open'      = @{ a = 'bottomcenter';x = 134;   y = -41 }
  'pin.key.1'     = @{ a = 'center';      x = 1;     y = -68.5 }
  'pin.key.2'     = @{ a = 'center';      x = 58;    y = -68.5 }
  'pin.key.3'     = @{ a = 'center';      x = 115;   y = -68.5 }
  'pin.key.4'     = @{ a = 'center';      x = 1;     y = -16.5 }
  'pin.key.5'     = @{ a = 'center';      x = 58;    y = -16.5 }
  'pin.key.6'     = @{ a = 'center';      x = 115;   y = -16.5 }
  'pin.key.7'     = @{ a = 'center';      x = 1;     y = 35.5 }
  'pin.key.8'     = @{ a = 'center';      x = 58;    y = 35.5 }
  'pin.key.9'     = @{ a = 'center';      x = 115;   y = 35.5 }
  'pin.key.0'     = @{ a = 'center';      x = 58;    y = 83.5 }
  'pin.confirm'   = @{ a = 'center';      x = -73;   y = 60.5 }
  'char.horse'    = @{ a = 'center';      x = -193;  y = -64.5 }
  'char.cancel'   = @{ a = 'bottomright'; x = -61;   y = -41 }
  'char.select'   = @{ a = 'center';      x = 0;     y = -14.5 }
  'char.start'    = @{ a = 'bottomcenter';x = 128;   y = -41 }
  'macro.open'    = @{ a = 'rightcenter'; x = -28;   y = -1.5 }
  'macro.hunt'    = @{ a = 'center';      x = 15;    y = 58.5 }
  'potion.open'   = @{ a = 'center';      x = 89;    y = -58.5 }
  'potion.cancel' = @{ a = 'bottomcenter';x = -21;   y = -8 }
  'box.confirm'   = @{ a = 'center';      x = 2;     y = 50.5 }
}

function Resolve-Ui($win, [string]$key) {
  if (-not $script:Ui.ContainsKey($key)) { throw ('no ui point named ' + $key) }
  $u = $script:Ui[$key]
  $cx = $win.W / 2.0
  $cy = $win.Hh / 2.0
  $px = $cx + $u.x
  $py = $cy + $u.y
  switch ($u.a) {
    'topleft'      { $px = $u.x;            $py = $u.y }
    'topright'     { $px = $win.W + $u.x;   $py = $u.y }
    'bottomleft'   { $px = $u.x;            $py = $win.Hh + $u.y }
    'bottomright'  { $px = $win.W + $u.x;   $py = $win.Hh + $u.y }
    'bottomcenter' { $px = $cx + $u.x;      $py = $win.Hh + $u.y }
    'rightcenter'  { $px = $win.W + $u.x;   $py = $cy + $u.y }
  }
  return @{ x = [int][Math]::Round($px); y = [int][Math]::Round($py) }
}

function Click-Ui([string]$key, [string]$why, [int]$settle = 500) {
  $pt = Resolve-Ui $script:Window $key
  Write-Detail ('ui ' + $key + ' -> client ' + $pt.x + ',' + $pt.y + ' on a ' + $script:Window.W + 'x' + $script:Window.Hh + ' window')
  Invoke-ClientClick $script:Rect $pt.x $pt.y $why $settle
  return $pt
}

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
          $script:Window = $w0
          Write-Action 'launch' ('every click is computed from this window: ' + $w0.W + 'x' + $w0.Hh)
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
    $script:LeaveClientAlone = $true
    $script:Result = 'stopped: the game client never started'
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
    $script:LeaveClientAlone = $true
    $script:Result = 'stopped: the client window never appeared'
    return $false
  }
  $script:MainWindow = $win.H
  $script:Rect = Get-Rect $win.H
  $geometry = Get-ClientGeometry $win
  Write-Action 'launch' ('client window is up: ' + $geometry)
  Write-SessionHeader $config $geometry
  $script:Window = $win
  Write-Action 'launch' ('every click is computed from this window: ' + $win.W + 'x' + $win.Hh)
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
  Click-Ui 'login.id' 'the account field on the login form' | Out-Null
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
    Write-Action 'login' 'the screen did not change after the login form; stopping here instead of clicking further'
  }
  Save-SessionShot $script:MainWindow 'after-login'
  return $changed
}

function Invoke-Pin {
  if (-not $config.account.pin) {
    Write-Action 'pin' 'no PIN in the config; skipping the character lock'
    return $true
  }
  $digits = [string]$config.account.pin
  [void](Set-Foreground $script:MainWindow)
  $before = Get-ShotSignature $script:MainWindow
  Write-Action 'pin' 'opening the character lock'
  Click-Ui 'pin.open' 'the button that opens the character lock' | Out-Null
  Start-Sleep -Milliseconds 1500
  Save-SessionShot $script:MainWindow 'pin-dialog'
  if (-not (Wait-ScreenChange $before 10 40000)) {
    Write-Action 'pin' 'the character lock did not open: the screen did not change after the click'
    return $false
  }
  $entered = 0
  foreach ($ch in $digits.ToCharArray()) {
    $k = [string]$ch
    if (-not $script:Ui.ContainsKey('pin.key.' + $k)) {
      Write-Problem ('the PIN has a character that is not on the keypad: ' + $k)
      break
    }
    Click-Ui ('pin.key.' + $k) ('PIN digit ' + ($entered + 1)) | Out-Null
    Start-Sleep -Milliseconds 1500
    $entered = $entered + 1
  }
  Write-Action 'pin' ('entered ' + $entered + ' of ' + $digits.Length + ' digits')
  Save-SessionShot $script:MainWindow 'pin-entered'
  for ($i = 1; $i -le 3; $i++) {
    $sigBefore = Get-ShotSignature $script:MainWindow
    Click-Ui 'pin.confirm' ('confirm the character lock, attempt ' + $i) | Out-Null
    Start-Sleep -Seconds 3
    Save-SessionShot $script:MainWindow ('pin-confirm-' + $i)
    if (Wait-ScreenChange $sigBefore 4 40000) {
      Write-Action 'pin' 'character lock accepted'
      return ($entered -eq $digits.Length)
    }
  }
  Write-Action 'pin' 'the character lock did not accept the PIN after three attempts'
  return $false
}

function Invoke-CharacterSelect {
  [void](Set-Foreground $script:MainWindow)
  Write-Action 'character' 'leaving the character creation screen'
  $sig = Get-ShotSignature $script:MainWindow
  Click-Ui 'char.horse' 'leave region select' | Out-Null
  if (-not (Wait-ScreenChange $sig 10 20000)) {
    Write-Action 'character' 'the screen did not change after leaving region select; stopping rather than clicking further'
    return $null
  }
  Start-Sleep -Seconds 3
  $sig2 = Get-ShotSignature $script:MainWindow
  Click-Ui 'char.cancel' 'cancel out of character creation to reach the character list' | Out-Null
  if (-not (Wait-ScreenChange $sig2 10 20000)) {
    Write-Action 'character' 'the screen did not change after leaving character creation; stopping rather than clicking further'
    return $null
  }
  Start-Sleep -Seconds 3
  Save-SessionShot $script:MainWindow 'character-list'
  Write-Action 'character' ('selecting the character and pressing Start (' + $config.character.name + ')')
  Click-Ui 'char.select' 'select the character in the list' | Out-Null
  Start-Sleep -Seconds 2
  $before = Get-ShotSignature $script:MainWindow
  Click-Ui 'char.start' 'the Start button' | Out-Null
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
  Click-Ui 'macro.open' 'open the macro panel' | Out-Null
  Start-Sleep -Milliseconds 1500
  Save-SessionShot $script:MainWindow 'macro-panel'

  if ($config.features.autoHunt) {
    Write-Action 'settings' 'turning Auto-Hunt on'
    Click-Ui 'macro.hunt' 'the Auto-Hunt switch' | Out-Null
    Start-Sleep -Milliseconds 1500
    Save-SessionShot $script:MainWindow 'auto-hunt'
  } else {
    Write-Action 'settings' 'Auto-Hunt left alone because the config says so'
  }

  if ($config.features.readPotionThresholds) {
    Write-Action 'settings' 'reading the Auto-Potion thresholds (nothing is changed)'
    Click-Ui 'potion.open' 'open the Auto-Potion dialog' | Out-Null
    Start-Sleep -Milliseconds 1500
    Save-SessionShot $script:MainWindow 'potion-dialog'
    $rowHp = [int][Math]::Round($script:Window.Hh * (244.0 / 629.0))
    $rowMp = [int][Math]::Round($script:Window.Hh * (319.0 / 629.0))
    $colFrom = [int][Math]::Round($script:Window.W * (240.0 / 806.0))
    $colTo = [int][Math]::Round($script:Window.W * (570.0 / 806.0))
    $hp = Measure-SliderRow $script:MainWindow $rowHp $colFrom $colTo
    $mp = Measure-SliderRow $script:MainWindow $rowMp $colFrom $colTo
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
    Click-Ui 'potion.cancel' 'cancel the Auto-Potion dialog so nothing is written' | Out-Null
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
  Click-Ui 'macro.open' 'close the macro panel' | Out-Null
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

# Second check, now that every function in this file has been defined: a missing helper
# must be found here, not in the middle of a login.
$botProblems = @()
foreach ($f in @('Get-Rect','Stop-GameProcesses','Start-Client','Wait-ScreenChange','Invoke-Login','Invoke-Pin','Invoke-CharacterSelect','Wait-World','Invoke-MacroSettings','Watch-Session','Close-Session','Save-SessionBundle','Resolve-Ui','Click-Ui')) {
  if (-not (Get-Command $f -ErrorAction SilentlyContinue)) { $botProblems += ('function ' + $f + ' is missing') }
}
if ($botProblems.Count -gt 0) {
  foreach ($p in $botProblems) { Write-Problem ('engine incomplete: ' + $p) }
  Write-Action 'start' 'the game was not touched'
  Write-SessionTail 'stopped: the engine is incomplete'
  Write-Host ('Log: ' + $script:LogPath)
  exit 1
}

$exitCode = 0
try {
  $reconnects = 0
  $attempt = 0
  while ($true) {
    $attempt = $attempt + 1
    Write-Action 'session' ('starting session attempt ' + $attempt)
    if (-not (Start-Client)) {
      if ($script:Result -eq 'unknown') { $script:Result = 'stopped: the client would not start' }
      $script:LeaveClientAlone = $true
      $exitCode = 1
      break
    }
    if (-not (Invoke-Login)) {
      $script:Result = 'stopped: the login did not go through'
      $script:LeaveClientAlone = $true
      $exitCode = 1
      break
    }
    if (-not (Invoke-Pin)) {
      $script:Result = 'stopped: the character lock did not accept the PIN'
      $script:LeaveClientAlone = $true
      $exitCode = 1
      break
    }
    Start-Sleep -Seconds 4
    Save-SessionShot $script:MainWindow 'after-pin'
    $charSig = Invoke-CharacterSelect
    if ($null -eq $charSig) {
      $script:Result = 'stopped: the character screen did not respond to the clicks'
      $script:LeaveClientAlone = $true
      $exitCode = 1
      break
    }
    if (-not (Wait-World $charSig)) {
      Write-Action 'session' 'could not reach the world on this attempt; the game is left as it is so the screen can be looked at'
      $script:Result = 'stopped: could not reach the world'
      $script:LeaveClientAlone = $true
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
  $script:LeaveClientAlone = $true
  $exitCode = 1
} finally {
  if ($script:LeaveClientAlone) {
    Write-Action 'close' 'the game is being left exactly as it was: the bot stopped on an internal problem, not a normal end'
  } else {
    Close-Session
  }
  if (-not $script:HeaderWritten -and $config) { Write-SessionHeader $config 'client window never appeared' }
  Write-SessionTail $script:Result
  $zip = Save-SessionBundle
  Write-Host ''
  Write-Host ('Session log : ' + $script:LogPath)
  Write-Host ('Send this   : ' + $zip)
}
exit $exitCode
