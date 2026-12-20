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
  [string]$LogsRoot = '',
  [string]$AppVersion = '',
  # login: open the client, log in, get through the lock and the character screen, and stop
  #        with the character standing in the world.
  # full:  do all of that if it is not already done, then turn Auto-Hunt on and keep the
  #        session alive.
  [string]$Mode = 'full'
)

$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'esro-lib.ps1')
. (Join-Path $here 'esro-net.ps1')
. (Join-Path $here 'esro-relay.ps1')
. (Join-Path $here 'esro-redirect.ps1')
. (Join-Path $here 'esro-gateway.ps1')
. (Join-Path $here 'esro-hosts.ps1')
. (Join-Path $here 'esro-frames.ps1')
. (Join-Path $here 'esro-report.ps1')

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
$script:InputRefused = $false
$script:IntegrityBlocked = $false
$script:NoFocus = $false
$script:LauncherPid = 0
$script:ClickMode = 'post'
$script:AppVersion = $AppVersion
$script:StopRequested = $false
$script:AutoHuntOn = $false
$script:HandoverSeen = $false
$script:ChildPid = 0
$script:LauncherExitLogged = $false
$script:LaunchPath = ''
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
  'char.start.a'     = @{ a = 'bottomrightfrac'; x = 0.169; y = 0.092 }
  'char.start.b'     = @{ a = 'bottomrightfrac'; x = 0.169; y = 0.075 }
  'char.start.c'     = @{ a = 'bottomrightfrac'; x = 0.169; y = 0.110 }
  'char.start.d'     = @{ a = 'bottomrightfrac'; x = 0.169; y = 0.130 }
  'char.start.e'     = @{ a = 'bottomrightfrac'; x = 0.169; y = 0.055 }
  'char.start.f'     = @{ a = 'bottomrightfrac'; x = 0.181; y = 0.092 }
  'char.start.g'     = @{ a = 'bottomrightfrac'; x = 0.157; y = 0.092 }
  'char.button.a'    = @{ a = 'bottomcenter'; x = 128; y = -41 }
  'char.button.b'    = @{ a = 'bottomcenter'; x = 200; y = -41 }
  'char.button.c'    = @{ a = 'bottomcenter'; x = 60;  y = -41 }
  'char.select.low'  = @{ a = 'center';   x = 0;     y = 30 }
  'char.select.high' = @{ a = 'center';   x = 0;     y = -60 }
  'char.start.wide'  = @{ a = 'bottomcenter'; x = 200; y = -41 }
}

# This client ignores clicks posted to the window on the lock and character-screen buttons
# and wants a real one. Trying a posted click first, three times over, is what made a run
# look stuck at the character screen. For these points the cursor moves on the first attempt,
# and the log says so once rather than on every click.
$script:PhysicalOnly = @('pin.confirm','char.start.a','char.start.b','char.start.c','char.start.d','char.start.e','char.start.f','char.start.g','char.start.wide','char.button.a','char.button.b','char.button.c','char.select','char.select.low','char.select.high')

$script:UiExtra = @{
  'char.start'    = @{ a = 'bottomcenter';x = 128;   y = -41 }
  'macro.open'    = @{ a = 'rightcenter'; x = -28;   y = -1.5 }
  'macro.hunt'    = @{ a = 'center';      x = 15;    y = 58.5 }
  'potion.open'   = @{ a = 'center';      x = 89;    y = -58.5 }
  'potion.cancel' = @{ a = 'bottomcenter';x = -21;   y = -8 }
  'box.confirm'   = @{ a = 'center';      x = 2;     y = 50.5 }
}

# Resolve-Ui reads one table; the extra points were being defined into a second one and were
# then unreachable. Merge them so every named point resolves.
foreach ($k in $script:UiExtra.Keys) { $script:Ui[$k] = $script:UiExtra[$k] }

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
    'bottomrightfrac' { $px = $win.W - [int]($u.x * $win.W); $py = $win.Hh - [int]($u.y * $win.Hh) }
  }
  return @{ x = [int][Math]::Round($px); y = [int][Math]::Round($py) }
}

# A click that never touches the real pointer: the click is posted to the game window as
# WM_MOUSEMOVE, WM_LBUTTONDOWN and WM_LBUTTONUP with client coordinates, so the user's
# cursor stays wherever he left it.
function Click-Ui([string]$key, [string]$why, [int]$settle = 500) {
  if ($script:ClickMode -eq 'physical') { return (Click-UiPhysical $key $why $settle) }
  if ($script:PhysicalOnly -and ($script:PhysicalOnly -contains $key)) {
    if (-not $script:PhysicalAnnounced) {
      $script:PhysicalAnnounced = $true
      Write-Action 'click' 'this client ignores clicks posted to the window on the lock and character-screen buttons, so from here those use the real cursor; each one is logged with its exact screen point'
    }
    return (Click-UiPhysical $key $why ([Math]::Max($settle, 900)))
  }
  $pt = Resolve-Ui $script:Window $key
  $c = Get-ClientPoint $script:MainWindow $pt.x $pt.y
  Write-Detail ('ui ' + $key + ' -> client ' + $c.x + ',' + $c.y + ' on a ' + $script:Window.W + 'x' + $script:Window.Hh + ' window')
  [W]::PostClick($script:MainWindow, $c.x, $c.y)
  Write-Action 'click' ('clicked ' + $key + ' at client ' + $c.x + ',' + $c.y + ' (' + $why + '); the cursor did not move')
  Start-Sleep -Milliseconds $settle
  return $pt
}

# The fallback, used only when the window has shown it ignores posted clicks. This one
# moves the real cursor, so every use says so in the log.
function Click-UiPhysical([string]$key, [string]$why, [int]$settle = 500) {
  $pt = Resolve-Ui $script:Window $key
  $sp = Get-ScreenPoint $script:MainWindow $pt.x $pt.y
  Write-Action 'click' ('the cursor had to move for ' + $why + ': window at ' + $script:Rect.L + ',' + $script:Rect.T + ', point in window ' + $pt.x + ',' + $pt.y + ' is client ' + $sp.cx + ',' + $sp.cy + ' and screen ' + $sp.x + ',' + $sp.y)
  Invoke-ScreenClick $sp.x $sp.y $why $settle
  return $pt
}

function Get-Rect($handle) {
  $r = New-Object W+RECT
  [void][W]::GetWindowRect($handle, [ref]$r)
  return $r
}

function Stop-GameProcesses {
  foreach ($pn in @('sro_client', 'SRO_Client_VTX', 'Silkroad', 'MacroAutoLogin', 'replacer')) {
    Get-Process -Name $pn -ErrorAction SilentlyContinue | ForEach-Object {
      Write-Action 'cleanup' ('closing leftover ' + $_.ProcessName + ' (pid ' + $_.Id + ')')
      try { $_.Kill() } catch { }
    }
  }
  Start-Sleep -Seconds 3
}

function Get-GameWindowAny([int]$preferPid = 0) {
  $w = Find-GameWindow $preferPid
  if (-not $w) { return $null }
  $p = Get-Process -Id $w.Pid -ErrorAction SilentlyContinue
  return @{ Win = $w; Proc = $p }
}

function Use-GameWindow($win, $proc) {
  $script:MainProcess = $proc
  $script:MainWindow = $win.H
  $script:Window = $win
  $script:Rect = Get-Rect $win.H
  $geometry = Get-ClientGeometry $win
  Write-Action 'launch' ('this is the game window: ' + (Describe-Window $win))
  $il = Get-IntegrityLine $win.Pid
  Write-Action 'launch' $il.Line
  if ($il.Higher) {
    Write-Problem ('the game runs at a higher integrity level than this bot, so Windows will drop every click and keystroke it sends. run the game and the bot at the same level: either start the game from the bot, or run the bot as administrator too')
  } elseif ($il.Unreadable) {
    Write-Action 'launch' 'the integrity level could not be read for one of the two processes; that is a note, not a fault, and it is not treated as a mismatch'
  }
  Write-Action 'launch' ('using the game window: ' + $geometry)
  Write-SessionHeader $config $geometry
  Write-Action 'launch' ('every click is computed from this window: ' + $win.W + 'x' + $win.Hh)
}

# What the launcher actually does when it hands over to the client. He is right that bots
# open the client directly; the reason ours got C8 may be that a client started without the
# launcher's own command line never gets a gateway. So the launcher is watched once, the
# child's command line is written down, and the next run tries the client directly with
# exactly that. If that still gives C8, it is recorded and not tried again.
$launchObsPath = Join-Path $here 'launch-observed.json'

function Get-ObservedLaunch {
  if (-not (Test-Path $launchObsPath)) { return $null }
  try { return (Get-Content $launchObsPath -Raw | ConvertFrom-Json) } catch { return $null }
}

function Save-ObservedLaunch($obs) {
  try { ($obs | ConvertTo-Json -Depth 4) | Set-Content -Path $launchObsPath -Encoding UTF8 } catch { }
}

function Get-LauncherChildren([int]$parentPid) {
  try { return @(Get-CimInstance Win32_Process -Filter ('ParentProcessId=' + $parentPid) -ErrorAction Stop) } catch { return @() }
}

# The arguments part of a command line, with the quoted executable path taken off the front.
function Split-CommandLine([string]$commandLine) {
  if (-not $commandLine) { return '' }
  $cl = $commandLine.Trim()
  if ($cl.StartsWith('"')) {
    $q = $cl.IndexOf('"', 1)
    if ($q -gt 0) { return $cl.Substring($q + 1).Trim() }
    return ''
  }
  $i = $cl.IndexOf(' ')
  if ($i -gt 0) { return $cl.Substring($i + 1).Trim() }
  return ''
}

function Start-Client {
  # 1. anything already up is adopted, never killed: the launcher may be mid-patch.
  $up = Get-GameWindowAny
  if ($up) {
    Write-Action 'launch' ('the game is already open, using it instead of starting another: ' + (Describe-Window $up.Win))
    Use-GameWindow $up.Win $up.Proc
    return $true
  }
  Write-Action 'launch' 'no game window is on screen yet'
  # a launcher or a client already on its way up is left alone: it may be patching or loading
  $starting = @(Get-Process -Name 'Silkroad', 'sro_client', 'SRO_Client_VTX' -ErrorAction SilentlyContinue)
  if ($starting.Count -gt 0) {
    $names = (($starting | ForEach-Object { $_.ProcessName + ' (pid ' + $_.Id + ')' }) -join ', ')
    Write-Action 'launch' ('these are already running: ' + $names + '; waiting for the game window instead of starting anything again')
    $silk = @($starting | Where-Object { $_.ProcessName -eq 'Silkroad' } | Select-Object -First 1)
    if ($silk) { $script:LauncherPid = [int]$silk.Id }
    for ($w = 0; $w -lt 90; $w++) {
      Start-Sleep -Seconds 2
      Write-WindowPoll ($w + 1) ('a window from ' + $names)
      $up = Get-GameWindowAny
      if ($up) {
        Write-Action 'launch' ('the game window came up: ' + (Describe-Window $up.Win))
        Use-GameWindow $up.Win $up.Proc
        return $true
      }
      if ($w -eq 4 -or $w -eq 29) { Dump-Windows ('while waiting for a window from ' + $names) }
      $still = @(Get-Process -Name 'Silkroad', 'sro_client', 'SRO_Client_VTX' -ErrorAction SilentlyContinue)
      if ($still.Count -eq 0) { Write-Action 'launch' 'they all exited without showing a game window'; break }
    }
    Write-Action 'launch' 'no game window after three minutes of waiting'
  }

  Stop-GameProcesses

  # 2. There is no direct start here, and that is deliberate. The launcher hands the client
  # a command line like "6685436 /22 0 0", and that first number changes with every launch,
  # so starting the client with the arguments recorded from an earlier run cannot work. The
  # observation below is still logged every run, because it is what a direct start would
  # need once we can produce that number ourselves.
  $obs = Get-ObservedLaunch
  if ($obs -and $obs.args) {
    Write-Action 'launch' ('the last handover gave the client these arguments: ' + $obs.args + ' - the first number changes per launch, so it is not reused for a direct start')
  }

  # 3. The launcher, which is the path proven to reach the server. A direct start of SRO_Client_VTX.exe has now
  # produced "Failed to connect to server (C8)" twice on this machine, once typed by hand and
  # once by the bot, while every run that reached the world went through Silkroad.exe. So
  # the direct path is gone rather than kept as a hopeful first try.
  $order = @($config.client.launcher)
  Write-Action 'launch' 'starting through Silkroad.exe; a direct client start gives C8 on this server, so it is not tried'
  $order = @($order | Where-Object { $_ -and (Test-Path (Join-Path $clientRoot $_)) })
  if ($order.Count -eq 0) {
    Write-Problem ('the launcher ' + $config.client.launcher + ' is not in ' + $clientRoot + '; there is no other way in')
    $script:Result = 'stopped: the launcher is missing from the game folder'
    return $false
  }

  foreach ($exe in $order) {
    $path = Join-Path $clientRoot $exe
    if (-not (Test-Path $path)) {
      Write-Action 'launch' ($exe + ' is not in the game folder; skipping it')
      continue
    }
    Write-Action 'launch' ('starting ' + $exe + ' from ' + $clientRoot)
    $p = $null
    try { $p = Start-Process -FilePath $path -WorkingDirectory $clientRoot -PassThru }
    catch { Write-Action 'launch' ($exe + ' would not start: ' + $_.Exception.Message); continue }

    $got = $false
    if ($p) {
      Write-Action 'launch' ($exe + ' started, pid ' + $p.Id)
      if ($exe -eq $config.client.launcher) { $script:LauncherPid = [int]$p.Id }
    } else {
      Write-Action 'launch' ($exe + ' started but Windows did not give back a process for it')
    }
    # The launcher patches before it hands over, which can take minutes; a direct client
    # start is either quick or broken.
    $waitTicks = 30
    if ($exe -eq $config.client.launcher) { $waitTicks = 150 }
    for ($t = 0; $t -lt $waitTicks; $t++) {
      Start-Sleep -Seconds 2
      Write-WindowPoll ($t + 1) ('a window from ' + $exe)
      $up = Get-GameWindowAny $(if ($script:ChildPid -gt 0) { $script:ChildPid } else { $p.Id })
      if ($up) { $got = $true; break }

      # what did the launcher start, and with what?
      if ($p -and -not $script:HandoverSeen) {
        foreach ($k in @(Get-LauncherChildren $p.Id)) {
          if (-not ($k.Name -match '(?i)sro|client|vtx')) { continue }
          $script:HandoverSeen = $true
          $script:ChildPid = [int]$k.ProcessId
          $alive = 'no'
          try { if (-not $p.HasExited) { $alive = 'yes' } } catch { }
          $exePath = [string]$k.ExecutablePath
          $args2 = Split-CommandLine ([string]$k.CommandLine)
          Write-Action 'launch' ('the launcher started ' + $k.Name + ' (pid ' + $k.ProcessId + ')')
          Write-Action 'launch' ('its command line was: ' + $(if ($k.CommandLine) { $k.CommandLine } else { '(empty)' }))
          Write-Action 'launch' ('its executable is ' + $exePath + ', so the folder it expects is ' + (Split-Path -Parent $exePath))
          Write-Action 'launch' ('the launcher was still running when it appeared: ' + $alive)
          $obs2 = @{
            exe = $exePath
            args = $args2
            workDir = (Split-Path -Parent $exePath)
            launcher = $config.client.launcher
            launcherPid = [int]$p.Id
            launcherAlive = $alive
            observedAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
            directOk = $null
          }
          Save-ObservedLaunch $obs2
          Write-Detail ('observed handover ' + ($obs2 | ConvertTo-Json -Compress))
          break
        }
      }

      if ($t -eq 4 -or $t -eq 14 -or $t -eq 29) { Dump-Windows ('while waiting for ' + $exe + ' at ' + ($t * 2) + 's') }
      if ($exe -eq $config.client.launcher -and ($t % 15) -eq 0) {
        $lw = @(Get-ClientWindows $p.Id | Where-Object { $_.Vis -and $_.W -gt 150 } | Select-Object -First 1)
        if ($lw.Count -gt 0) { Write-Action 'launch' ('the launcher window is up: ' + $lw[0].Title + '; waiting for it to hand over to the game') }
      }
      if ($p) {
        $errWin = @(Get-ClientWindows $p.Id | Where-Object { $_.Vis -and $_.Title -match 'BSObj|pack file|transfer manager' } | Select-Object -First 1)
        if ($errWin.Count -gt 0) {
          Write-Action 'launch' ($exe + ' showed an error window: "' + $errWin[0].Title + '"')
          Write-Detail ('error window class=' + $errWin[0].Class + ' size=' + $errWin[0].W + 'x' + $errWin[0].Hh)
          try { [void][W]::PostMessage($errWin[0].H, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) } catch { }
          break
        }
        # A launcher exiting after it hands over to the client is normal. Only the client's
        # window decides whether the game started, never the launcher's exit code.
        try {
          if ($p.HasExited -and -not $script:LauncherExitLogged) {
            $script:LauncherExitLogged = $true
            Write-Action 'launch' ($exe + ' has exited (code ' + $p.ExitCode + '). that is normal for a launcher after it hands over; waiting for the client window instead of treating it as a failure')
          }
        } catch { }
      }
    }
    if ($got) {
      $up = Get-GameWindowAny
      if ($up) {
        if ($exe -eq $config.client.launcher) { $script:LaunchPath = 'the launcher (Silkroad.exe)' }
        else { $script:LaunchPath = 'the client started directly (' + $exe + ')' }
        Write-Action 'launch' ('the window came up after ' + $script:LaunchPath)
        Use-GameWindow $up.Win $up.Proc
        return $true
      }
    }
    Write-Action 'launch' ($exe + ' did not bring the game window up')
    Dump-Windows ('after giving up on ' + $exe)
    try { if ($p -and -not $p.HasExited) { $p.Kill() } } catch { }
    Start-Sleep -Seconds 3
  }

  Write-Problem 'the launcher ran but no client window appeared'
  $script:LeaveClientAlone = $true
  $script:Result = 'stopped: no client window appeared'
  return $false
}

# Waits for the screen to change, and returns the moment it does. The seconds argument is a
# ceiling, not a sleep: a stage that has already happened costs one poll, not the whole wait.
function Wait-ScreenChange([long]$before, [int]$seconds, [long]$threshold) {
  $ticks = [int]($seconds * 1000 / 300)
  for ($i = 0; $i -lt $ticks; $i++) {
    Start-Sleep -Milliseconds 300
    $now = Get-ShotSignature $script:MainWindow
    if ([Math]::Abs($now - $before) -gt $threshold) { return $true }
  }
  return $false
}

# Text and keys posted to the window itself. This is the first choice everywhere, because
# it needs no foreground focus and cannot type into whatever the user has in front.
function Send-PostedText([string]$text) {
  [W]::PostText($script:MainWindow, $text)
  Write-Action 'input' ('posted ' + $text.Length + ' characters to the game window; the keyboard and the foreground window were not touched')
}

function Send-PostedKey([int]$vk, [string]$why) {
  [W]::PostKey($script:MainWindow, [uint16]$vk)
  Write-Action 'input' ('posted key ' + $vk + ' to the game window (' + $why + ')')
}

# Empties a field by posting End and then enough backspaces to clear anything a person
# could have typed there.
function Clear-Field([int]$count = 25) {
  Send-PostedKey 0x23 'End, to put the caret after whatever is in the field'
  for ($i = 0; $i -lt $count; $i++) { [W]::PostKey($script:MainWindow, [uint16]0x08) }
  Start-Sleep -Milliseconds 250
}

# Types into one field and proves the field changed. The first attempt uses the ordinary
# unicode path; if nothing lands, the second uses real scan codes, which is what a client
# that reads the keyboard directly needs. If neither lands, it says which of the two causes
# it is instead of pressing on.
function Set-FieldText([string]$text, [int]$x, [int]$y, [int]$w, [int]$h, [string]$what, [switch]$RealOnly) {
  # 1. posted characters: no focus needed, nothing can leak into another window.
  # His account field never takes them, so for that field this step is skipped rather than
  # paid for and then retried.
  $sig0 = Get-RegionSig $script:MainWindow $x $y $w $h
  if ($RealOnly) {
    Write-Action 'login' ('typing the ' + $what + ' straight in with real keystrokes, because posted characters have never reached this field on his client')
  } else {
  Send-PostedText $text
  Start-Sleep -Milliseconds 600
  $sig1 = Get-RegionSig $script:MainWindow $x $y $w $h
  if ($sig1 -ne $sig0) {
    Write-Action 'login' ('the ' + $what + ' went into the field, posted as characters; no focus was needed')
    return $true
  }
  Write-Action 'login' ('the posted characters did not reach the ' + $what + ' field; falling back to real keystrokes, which do need the focus')
  }

  # 2. real keystrokes, which need the game in front
  if (-not (Set-Foreground $script:MainWindow)) {
    Write-Action 'login' ('the game window will not take the focus (it is ' + (Describe-Foreground) + '), so real keystrokes cannot be sent either')
    Write-InputRefused $what
    return $false
  }
  Clear-Field
  [W]::TypeText($text)
  Start-Sleep -Milliseconds 700
  $sig2 = Get-RegionSig $script:MainWindow $x $y $w $h
  if ($sig2 -ne $sig0) {
    Write-Action 'login' ('the ' + $what + ' went into the field with real keystrokes, after taking the focus')
    return $true
  }

  Write-Action 'login' ('the ' + $what + ' did not land even with the focus; trying once as raw scan codes')
  Clear-Field
  [W]::TypeTextScan($text)
  Start-Sleep -Milliseconds 700
  $sig3 = Get-RegionSig $script:MainWindow $x $y $w $h
  if ($sig3 -ne $sig0) {
    Write-Action 'login' ('the ' + $what + ' went into the field as scan codes')
    return $true
  }

  Write-InputRefused $what
  return $false
}

function Write-InputRefused([string]$what) {
  $fg = 'no'
  try { if ([W]::GetForegroundWindow() -eq $script:MainWindow) { $fg = 'yes' } } catch { }
  $il = Get-IntegrityLine $script:Window.Pid
  Write-Action 'login' ('the window took the click but not the ' + $what + '. in the foreground: ' + $fg + '. ' + $il.Line)
  if ($il.Higher) {
    Write-Problem ('the ' + $what + ' did not land because the game runs at a higher integrity level than this bot and Windows drops input that crosses upward. start the game from the bot, or run the bot as administrator')
  } elseif ($il.Unreadable) {
    Write-Problem ('the ' + $what + ' did not land and the integrity levels could not be compared, so this is either a level difference or a client that does not read ordinary Windows input. the click landed, the text did not')
  } else {
    Write-Problem ('the ' + $what + ' did not land even though the window is in the foreground and both processes run at the same integrity level. this client does not read ordinary Windows input (raw input or DirectInput), and retrying will not change that')
  }
  $script:InputRefused = $true
  Save-SessionShot $script:MainWindow 'input-refused'
}

# The login form can be on screen with no server connection behind it - that is the C8
# state, and the client says so in red at the bottom of the form and in its own log. Typing
# into that form wastes the run and makes the log read as if the credentials failed.
function Test-LoginFormDead {
  for ($i = 0; $i -lt 3; $i++) {
    $text = Find-ClientLogText $clientRoot 'Failed to connect'
    if ($text -ne '') { return ('the client log says: ' + $text) }
    if (-not (Test-RedStatusLine $script:MainWindow)) { return '' }
    if ($i -lt 2) { Start-Sleep -Seconds 4 }
  }
  return 'a red status line is showing along the bottom of the login screen'
}

function Invoke-Login {
  $dead = Test-LoginFormDead
  if ($dead -ne '') {
    $script:ConnectionFailed = $true
    Write-Action 'login' ('the login screen is not connected to the server: ' + $dead)
    Write-Action 'login' 'nothing was typed, because the form could not accept a login anyway'
    Save-SessionShot $script:MainWindow 'connect-failed-before-typing'
    return $false
  }
  $il = Get-IntegrityLine $script:Window.Pid
  if ($il.Higher) {
    Write-Action 'login' $il.Line
    Write-Problem 'the game runs higher than this bot, so every click and keystroke would be dropped; not typing into a window that cannot hear it'
    Save-SessionShot $script:MainWindow 'integrity-mismatch'
    $script:IntegrityBlocked = $true
    return $false
  }
  $before = Get-ShotSignature $script:MainWindow
  # Posted characters only reach a field once the window itself is active: his log shows the
  # account field refusing them and the password field taking them straight after the real
  # keystrokes had given the window the foreground. Take it first instead of falling back.
  [void](Set-Foreground $script:MainWindow)
  Start-Sleep -Milliseconds 250
  $fg = 'no'
  try { if ([W]::GetForegroundWindow() -eq $script:MainWindow) { $fg = 'yes' } } catch { }
  Write-Action 'login' ('typing the account name and password into the game window; it has the foreground: ' + $fg + '. nothing is typed into any other window either way.')

  $pt = Resolve-Ui $script:Window 'login.id'
  Click-Ui 'login.id' 'the account field on the login form' | Out-Null
  Start-Sleep -Milliseconds 600

  if (-not (Set-FieldText $config.account.username ($pt.x - 100) ($pt.y - 12) 200 24 'account name' -RealOnly)) {
    return $false
  }

  Send-PostedKey 0x09 'Tab, to move to the password field'
  Start-Sleep -Milliseconds 400
  if (-not (Set-FieldText $config.account.password ($pt.x - 100) $pt.y 200 90 'password')) {
    return $false
  }

  Send-PostedKey 0x0D 'Enter, to submit the login form'
  $changed = Wait-ScreenChange $before 20 100000
  if ($changed) {
    Write-Action 'login' 'the login form was accepted'
    if ($script:LaunchPath) { Write-Action 'login' ('this session was started by ' + $script:LaunchPath) }
  } else {
    $script:ConnectionFailed = $false
    $text = Find-ClientLogText $clientRoot 'Failed to connect'
    $red = Test-RedStatusLine $script:MainWindow
    if ($red -or $text -ne '') {
      $script:ConnectionFailed = $true
      if ($text -ne '') {
        Write-Action 'login' ('the client could not reach the server. Its own message: ' + $text)
      } else {
        Write-Action 'login' 'the client could not reach the server: a red status line is showing at the bottom of the login screen'
      }
      Save-SessionShot $script:MainWindow 'connect-failed'
    } else {
      Write-Action 'login' 'the screen did not change after the login form; stopping here instead of clicking further'
    }
  }
  Save-SessionShot $script:MainWindow 'after-login'
  return $changed
}

# Which screen are we actually on? His PC is a trusted device, so the server skips the
# character lock entirely and the login goes straight to character select. The old code
# assumed a keypad and clicked into the character screen for a minute. This looks before it
# clicks: the character screen carries a row of buttons in the bottom-right corner, the
# keypad does not.
function Test-CharacterSelect {
  $shot = Join-Path $env:TEMP 'esro-which-screen.png'
  try { Save-Shot $script:MainWindow $shot } catch { return $false }
  $buttons = @()
  try { $buttons = @(Find-BottomButtons $shot) } catch { $buttons = @() }
  Write-Detail ('screen check: ' + $buttons.Count + ' button shapes in the bottom-right corner')
  if ($buttons.Count -ge 2) { return $true }
  return $false
}

# "It changed" is not "it worked". A stage only counts when the state it expects is there.
# For the character screen that state is the world, and the world is visible in the traffic.
function Confirm-World([string]$how) {
  $w = Test-WorldByTraffic 12
  if ($w -eq 'yes') {
    Write-Action 'character' ('the character is in the world after ' + $how)
    return $true
  }
  if ($w -eq 'unknown') { Write-Action 'character' ('the reader could not tell whether the world loaded after ' + $how + ', so this is not counted as success') ; return $false }
  Write-Action 'character' ('the screen changed after ' + $how + ', but no world traffic arrived within 12 seconds, so the world is not there yet')
  return $false
}

function Invoke-Pin {
  if (-not $config.account.pin) {
    Write-Action 'pin' 'no PIN in the config; skipping the character lock'
    return $true
  }
  # Before any click: is there a lock here at all?
  if (Test-CharacterSelect) {
    Write-Action 'pin' 'there is no character lock on this screen: it is the character select screen, with the server saying the PC is a trusted device and the account was unlocked automatically. The lock stage is skipped instead of clicking into the wrong screen.'
    return $true
  }
  $digits = [string]$config.account.pin
  [void](Set-Foreground $script:MainWindow)
  $before = Get-ShotSignature $script:MainWindow
  Write-Action 'pin' 'opening the character lock'
  Click-Ui 'pin.open' 'the button that opens the character lock' 400 | Out-Null
  Start-Sleep -Milliseconds 600
  Save-SessionShot $script:MainWindow 'pin-dialog'
  if (-not (Wait-ScreenChange $before 10 40000)) {
    Write-Action 'pin' 'the posted click did not open the character lock; trying once with the real cursor'
    Click-UiPhysical 'pin.open' 'the button that opens the character lock' | Out-Null
    $script:ClickMode = 'physical'
    Write-Action 'click' 'this client does not act on clicks posted to its window, so from here every click has to move the cursor. each one says so.'

    Start-Sleep -Milliseconds 1500
    Save-SessionShot $script:MainWindow 'pin-dialog-physical'
    if (-not (Wait-ScreenChange $before 10 40000)) {
      Write-Action 'pin' 'the character lock did not open either way'
      Write-Action 'pin' 'his client says "since your PC is a trusted device, your account was unlocked automatically", so no lock is normal here; carrying on to the character screen instead of waiting for one that will never appear'
      Save-SessionShot $script:MainWindow 'no-character-lock'
      return $true
    }
  }
  $entered = 0
  foreach ($ch in $digits.ToCharArray()) {
    $k = [string]$ch
    if (-not $script:Ui.ContainsKey('pin.key.' + $k)) {
      Write-Problem ('the PIN has a character that is not on the keypad: ' + $k)
      break
    }
    Click-Ui ('pin.key.' + $k) ('PIN digit ' + ($entered + 1)) 250 | Out-Null
    Start-Sleep -Milliseconds 250
    $entered = $entered + 1
  }
  Write-Action 'pin' ('entered ' + $entered + ' of ' + $digits.Length + ' digits')
  Save-SessionShot $script:MainWindow 'pin-entered'
  # A confirm button that is disabled until the four digits have registered looks exactly
  # like a click that does nothing, three times over. So say whether the digits landed.
  $afterDigits = Get-ShotSignature $script:MainWindow
  if ($afterDigits -eq $before) {
    Write-Problem 'the character lock looks unchanged after all four digits, so the digits probably did not register and a disabled confirm button would ignore every click'
    Save-SessionShot $script:MainWindow 'pin-digits-did-not-register'
  } else {
    Write-Action 'pin' 'the keypad screen changed after the digits, so the digits registered'
  }
  # One click, one quick look, one decision. The lock is gone or it is not, and a second
  # click at a dialog that has already closed is half a minute of his time.
  $sigBefore = Get-ShotSignature $script:MainWindow
  Click-UiPhysical 'pin.confirm' 'confirm the character lock' 300 | Out-Null
  if (Wait-ScreenChange $sigBefore 2 40000) {
    Save-SessionShot $script:MainWindow 'pin-confirm'
    Write-Action 'pin' 'character lock accepted'
    return ($entered -eq $digits.Length)
  }
  Write-Action 'pin' 'the lock did not close after the click; pressing Enter, which the lock also accepts'
  Send-PostedKey 0x0D 'Enter, to submit the character lock'
  if (Wait-ScreenChange $sigBefore 2 40000) {
    Save-SessionShot $script:MainWindow 'pin-confirm-enter'
    Write-Action 'pin' 'character lock accepted after Enter'
    return ($entered -eq $digits.Length)
  }
  for ($i = 2; $i -le 3; $i++) {
    Click-UiPhysical 'pin.confirm' ('confirm the character lock, attempt ' + $i) 300 | Out-Null
    if (Wait-ScreenChange $sigBefore 2 40000) {
      Save-SessionShot $script:MainWindow ('pin-confirm-' + $i)
      Write-Action 'pin' 'character lock accepted'
      return ($entered -eq $digits.Length)
    }
  }
  Write-Action 'pin' 'the character lock did not accept the PIN after three attempts'
  return $false
}

# Coarse measurement of what is on screen: the average brightness of three horizontal
# bands. It is evidence in the log, not a decision - but a bright band along the bottom is
# what a row of buttons looks like, and an even, dark screen is what scenery looks like.
function Measure-Screen([string]$label) {
  $path = Join-Path $env:TEMP ('esro-measure-' + $label + '.png')
  try {
    Save-Shot $script:MainWindow $path
    $bmp = [System.Drawing.Bitmap]::FromFile($path)
    try {
      $w = $bmp.Width; $h = $bmp.Height
      $parts = @()
      foreach ($band in @(@('top', 0.0, 0.33), @('middle', 0.33, 0.66), @('bottom', 0.66, 1.0))) {
        $sum = 0; $n = 0
        for ($x = 0; $x -lt $w; $x += 20) {
          for ($y = [int]($h * $band[1]); $y -lt [int]($h * $band[2]); $y += 20) {
            $c = $bmp.GetPixel($x, $y)
            $sum += [int](($c.R + $c.G + $c.B) / 3)
            $n++
          }
        }
        if ($n -gt 0) { $parts += ($band[0] + ' ' + [int]($sum / $n)) }
      }
      $overall = 0
      $n2 = 0
      foreach ($pv in $parts) { $overall += [int](($pv -split ' ')[1]); $n2++ }
      if ($n2 -gt 0 -and [int]($overall / $n2) -lt 3) {
        return 'unavailable: the capture came back black, so PrintWindow could not read this window'
      }
      return ($parts -join ', ')
    } finally { $bmp.Dispose() }
  } catch { return ('could not measure the screen: ' + $_) }
}

# Finds the row of buttons in the bottom right corner of the bot's own screenshot: they are
# dark rectangles on a lighter bar, the only ones down there. Returns them left to right,
# so the first is Start. The image is the whole window, so its coordinates are window
# coordinates and are converted to the client area before clicking.
function Find-BottomButtons([string]$path) {
  $bmp = [System.Drawing.Bitmap]::FromFile($path)
  try {
    $w = $bmp.Width; $h = $bmp.Height
    $x0 = [int]($w * 0.70); $y0 = [int]($h * 0.85)
    $dark = New-Object 'bool[]' ($w * $h)
    for ($x = $x0; $x -lt $w; $x++) {
      for ($y = $y0; $y -lt $h; $y++) {
        $c = $bmp.GetPixel($x, $y)
        if ((($c.R + $c.G + $c.B) / 3) -lt 100) { $dark[$y * $w + $x] = $true }
      }
    }
    $segs = @()
    $start = -1
    for ($x = $x0; $x -lt $w; $x++) {
      $n = 0
      for ($y = $y0; $y -lt $h; $y++) { if ($dark[$y * $w + $x]) { $n++ } }
      $ok = ($n -ge 10)
      if ($ok -and $start -lt 0) { $start = $x }
      if ((-not $ok) -and $start -ge 0) { $segs += , @($start, ($x - 1)); $start = -1 }
    }
    if ($start -ge 0) { $segs += , @($start, ($w - 1)) }
    $rects = @()
    foreach ($seg in $segs) {
      $sx = [int]$seg[0]; $ex = [int]$seg[1]
      if (($ex - $sx) -lt 20) { continue }
      $minY = $h; $maxY = 0
      for ($x = $sx; $x -le $ex; $x++) {
        for ($y = $y0; $y -lt $h; $y++) {
          if ($dark[$y * $w + $x]) {
            if ($y -lt $minY) { $minY = $y }
            if ($y -gt $maxY) { $maxY = $y }
          }
        }
      }
      if ($maxY -le $minY) { continue }
      if (($maxY - $minY) -lt 10) { continue }
      $rects += , @{
        left = $sx
        x = [int](($sx + $ex) / 2)
        y = [int](($minY + $maxY) / 2)
        w = ($ex - $sx + 1)
        h = ($maxY - $minY + 1)
      }
    }
    return @($rects | Sort-Object -Property { $_.left })
  } finally { $bmp.Dispose() }
}

function Invoke-CharacterSelect {
  if (-not (Assert-Foreground 'selecting the character')) {
    Write-Action 'character' ('the game window would not take the focus; the window that has it is ' + (Describe-Foreground) + '. posted clicks may still land, so carrying on.')
  }
  Start-Sleep -Milliseconds 700
  Save-SessionShot $script:MainWindow 'character-screen'
  $measure = Measure-Screen 'character'
  Write-Action 'character' ('the character screen measures: ' + $measure)
  Write-Action 'character' 'this screen cannot be classified from pixels with any confidence, so the bot tries the most likely click first and checks the screen after every single one, stopping at the first change'

  # He named the control: on his client the button on this screen is Select, and the
  # character is already highlighted when the screen opens. So Select goes first, at three
  # positions across the bottom bar, then the row, then Select again, then Enter. Each step
  # is checked, and the first one that moves the screen wins.
  # His screenshot settles it: the screen is CHARACTER SELECT, the character is already the
  # selected one, and the only button that matters is Start, in the bottom right corner
  # next to Delete and Cancel. Start sits about a sixth of the window's width in from the
  # right edge, on a bar about six percent of the height above the bottom. The cluster
  # around it is about twenty pixels wide, so a small error still lands on Start and never
  # reaches Delete.
  Write-Action 'character' 'the screen is CHARACTER SELECT with the character already chosen; aiming at the Start button in the bottom right corner'

  # First choice: find the button in the bot's own capture of his window, which is the only
  # ruler that matches his real screen. The cluster below is the fallback if that fails.
  $shot = Join-Path $env:TEMP 'esro-find-start.png'
  $found = @()
  try {
    Save-Shot $script:MainWindow $shot
    $found = @(Find-BottomButtons $shot)
  } catch { Write-Action 'character' ('the screenshot could not be searched: ' + $_) }
  Write-Action 'character' ('button-shaped rectangles in the bottom right corner: ' + $found.Count)
  foreach ($r in $found) {
    Write-Action 'character' ('   rectangle centred ' + $r.x + ',' + $r.y + ', size ' + $r.w + 'x' + $r.h + ', ' + $r.left + ' px from the left of the window')
  }
  if ($found.Count -ge 1) {
    $startBtn = $found[0]
    $beforeBtn = Get-ShotSignature $script:MainWindow
    $cp = Get-ClientPoint $script:MainWindow $startBtn.x $startBtn.y
    [W]::PostClick($script:MainWindow, $cp.x, $cp.y)
    Write-Action 'character' ('clicked the centre of the first rectangle, the Start button, at client ' + $cp.x + ',' + $cp.y + '; the cursor did not move')
    if (Wait-ScreenChange $beforeBtn 3 40000) {
      Write-Action 'character' 'the screen moved after clicking the button found in the screenshot'
      return $beforeBtn
    }
    Write-Action 'character' 'the posted click on the found button did nothing; trying it with the real cursor'
    if (-not (Set-Foreground $script:MainWindow)) {
      Write-Action 'character' ('the game window will not take the focus, so a real click would land in ' + (Describe-Foreground) + '; not clicking blind')
    } else {
      Invoke-ClientClick $script:Rect $startBtn.x $startBtn.y 'the Start button found in the screenshot' 400
      Write-Action 'character' ('the cursor had to move for this one: ' + $startBtn.x + ',' + $startBtn.y)
    }
    if (Wait-ScreenChange $beforeBtn 10 40000) {
      Write-Action 'character' 'the screen moved after the real click on the found button'
      if (Confirm-World 'the real click on the found button') { return $beforeBtn }
      Write-Action 'character' 'carrying on with the candidate list, because a changed screen is not the world'
    }
    Write-Action 'character' 'the found button did not respond either; falling back to the measured cluster'
  } else {
    Write-Action 'character' 'no button-shaped rectangle was found; falling back to the measured cluster'
  }

  $steps = @(
    @{ key = 'char.start.a';     why = 'Start at 0.092 of the height up from the bottom' },
    @{ key = 'char.start.b';     why = 'Start at 0.075 up' },
    @{ key = 'char.start.c';     why = 'Start at 0.110 up' },
    @{ key = 'char.start.d';     why = 'Start at 0.130 up' },
    @{ key = 'char.start.e';     why = 'Start at 0.055 up' },
    @{ key = 'char.start.f';     why = 'Start slightly further left' },
    @{ key = 'char.start.g';     why = 'Start slightly further right' },
    @{ key = 'ENTER';            why = 'Enter, in case the character is already selected' },
    @{ key = 'char.select';      why = 'the character in the middle of the screen' },
    @{ key = 'char.start.a';     why = 'Start again, now that the character has been clicked' },
    @{ key = 'char.button.a';    why = 'the old bottom centre position, as a last resort' },
    @{ key = 'char.select.high'; why = 'the row above the middle, then Enter' },
    @{ key = 'ENTER';            why = 'Enter after the upper row' }
  )

  for ($round = 1; $round -le 2; $round++) {
    if ($round -eq 2) {
      Write-Action 'character' 'nothing on the list responded; treating the screen as character creation, leaving region select and cancelling out'
      $s1 = Get-ShotSignature $script:MainWindow
      Click-Ui 'char.horse' 'leave region select' | Out-Null
      if (-not (Wait-ScreenChange $s1 10 20000)) {
        Write-Action 'character' 'the posted click did not leave region select; trying the real cursor'
        Click-UiPhysical 'char.horse' 'leave region select' | Out-Null
        if (-not (Wait-ScreenChange $s1 10 20000)) {
          Write-Action 'character' 'the screen did not change after leaving region select; stopping rather than clicking blind'
          Save-SessionShot $script:MainWindow 'character-stuck'
          return $null
        }
      }
      Start-Sleep -Seconds 2
      $s2 = Get-ShotSignature $script:MainWindow
      Click-Ui 'char.cancel' 'cancel out of character creation to reach the character list' | Out-Null
      if (-not (Wait-ScreenChange $s2 10 20000)) {
        Write-Action 'character' 'the posted click did not leave character creation; trying the real cursor'
        Click-UiPhysical 'char.cancel' 'cancel out of character creation' | Out-Null
        if (-not (Wait-ScreenChange $s2 10 20000)) {
          Write-Action 'character' 'the screen did not change after leaving character creation; stopping rather than clicking blind'
          Save-SessionShot $script:MainWindow 'character-stuck'
          return $null
        }
      }
      Start-Sleep -Seconds 2
      $measure = Measure-Screen 'character-after-cancel'
      Write-Action 'character' ('after leaving creation the screen measures: ' + $measure)
    }

    foreach ($st in $steps) {
      $before = Get-ShotSignature $script:MainWindow
      if ($st.key -eq 'ENTER') {
        Invoke-ClientKey 0x0D $st.why
      } else {
        Click-Ui $st.key $st.why | Out-Null
      }
      # three seconds is plenty for a posted click to take effect; waiting the full limit
      # here is what made this stage feel slow when the click was never going to work
      $changed = Wait-ScreenChange $before 3 40000
      Write-Action 'character' ('candidate ' + $st.key + ' (' + $st.why + '), posted click: the screen changed: ' + $changed)
      if ($changed) {
        Write-Action 'character' ('this is the one that moved the screen: ' + $st.key)
        return $before
      }
      if ($st.key -eq 'ENTER') { continue }

      # The character screen's buttons may ignore posted clicks the way the PIN confirm
      # button does, so the same point gets one real click - but only with the game in front,
      # or the click lands in whatever window does have the focus.
      if (-not (Set-Foreground $script:MainWindow)) {
        Write-Action 'character' ('the game window will not take the focus, so a real click would land in ' + (Describe-Foreground) + '; skipping the real click for this candidate')
        continue
      }
      $pt2 = Resolve-Ui $script:Window $st.key
      Invoke-ClientClick $script:Rect $pt2.x $pt2.y ($st.why + ', with the real cursor') 400
      Write-Action 'character' ('the posted click did not move the screen, so the cursor had to move for this one: ' + $st.key + ' at ' + $pt2.x + ',' + $pt2.y)
      $changed2 = Wait-ScreenChange $before 6 40000
      Write-Action 'character' ('candidate ' + $st.key + ' (' + $st.why + '), real click: the screen changed: ' + $changed2)
      if ($changed2) {
        $script:ClickMode = 'physical'
        Write-Action 'character' 'this screen ignores posted clicks, so every later click in this run will move the cursor and say so'
        return $before
      }
    }
  }

  Write-Problem 'the character screen did not respond to any of the candidates; the game is left as it is'
  Save-SessionShot $script:MainWindow 'character-stuck'
  return $null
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

# The Auto-Hunt switch, on or off. Start Bot turns it on; Stop turns it off before the bot
# goes away, and nothing else is touched.
function Set-AutoHunt([bool]$on) {
  $word = 'off'
  if ($on) { $word = 'on' }
  [void](Set-Foreground $script:MainWindow)
  Write-Action 'settings' ('opening the macro panel to turn Auto-Hunt ' + $word)
  Click-Ui 'macro.open' 'open the macro panel' | Out-Null
  Start-Sleep -Milliseconds 1500
  $before = Get-ShotSignature $script:MainWindow
  Click-Ui 'macro.hunt' ('the Auto-Hunt switch, to turn it ' + $word) | Out-Null
  Start-Sleep -Milliseconds 1500
  $changed = Wait-ScreenChange $before 4 3000
  Write-Action 'settings' ('clicked the Auto-Hunt switch to turn it ' + $word + '; the panel changed: ' + $changed)
  Save-SessionShot $script:MainWindow ('auto-hunt-' + $word)
  Click-Ui 'macro.open' 'close the macro panel' | Out-Null
  Start-Sleep -Milliseconds 800
  return $changed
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
    $script:AutoHuntOn = $true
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
    Update-EsroNet
    if (Test-Path $stopFile) {
      Write-Action 'watch' 'stop file found, stopping'
      $script:StopRequested = $true
      return 'stopped'
    }
    if ($minutes -gt 0 -and ((Get-Date) - $started).TotalMinutes -ge $minutes) {
      Write-Action 'watch' 'time limit reached, stopping'
      return 'stopped'
    }
    if (Test-DisconnectBox $script:MainWindow) {
      # A dialog on screen is a hint, not a verdict. The socket is the fact: if the connection
      # is still established the session is up, and closing his game on a guess is worse than
      # doing nothing. Only a connection that is really gone counts as a drop.
      $sock = Get-GameSocket $script:MainProcess.Id
      Save-SessionShot $script:MainWindow ('disconnect-dialog-' + (Get-Date).ToString('HHmmss'))
      if ($sock -match '=Established') {
        Write-Action 'watch' ('a disconnect dialog is on screen, but the connection to the server is still up (' + $sock + '), so this is not treated as a drop and the game is left alone')
        Write-Detail ('disconnect dialog seen at ' + (Get-Date).ToString('HH:mm:ss.fff') + ' socket=' + $sock + ' - ignored because the socket is established')
        Start-Sleep -Seconds 3
      } elseif ($sock -eq 'unknown' -or $sock -eq 'none') {
        Write-Action 'watch' ('a disconnect dialog is on screen and the connection could not be read (' + $sock + '), which is not proof of a drop; the game is left alone and the bot keeps watching')
        Start-Sleep -Seconds 3
      } else {
        Write-Action 'watch' ('the server disconnected the session: the connection is ' + $sock)
        Write-Detail ('disconnect at ' + (Get-Date).ToString('HH:mm:ss.fff') + ' socket=' + $sock + ' clientAlive=' + (-not $script:MainProcess.HasExited))
        return 'dropped'
      }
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
  # Only ever called for a drop that has been confirmed by the connection itself.
  if ($script:MainWindow) {
    try {
      Write-Action 'close' 'closing the client so the session ends cleanly (the connection to the server was already gone)'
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

# ---------------------------------------------------------------- the handoff between buttons

# Start Client leaves the character standing in the world; Start Bot has to know that, so it
# does not try to log in on top of an already running session. A small file next to the
# engine records it, and it is only believed while that client process and window still exist.
$statePath = Join-Path $here 'state.json'

function Save-BotState([string]$stage) {
  try {
    $o = @{
      stage = $stage
      pid = 0
      character = [string]$config.character.name
      at = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    }
    if ($script:MainProcess) { $o.pid = [int]$script:MainProcess.Id }
    ($o | ConvertTo-Json) | Set-Content -Path $statePath -Encoding UTF8
    Write-Detail ('state ' + $stage + ' written for pid ' + $o.pid)
  } catch { Write-Detail ('could not write the state file: ' + $_) }
}

function Clear-BotState {
  try { if (Test-Path $statePath) { Remove-Item $statePath -Force } } catch { }
}

function Test-InWorld {
  if (-not (Test-Path $statePath)) { return $false }
  try {
    $o = Get-Content $statePath -Raw | ConvertFrom-Json
    if ($o.stage -ne 'in-world') { return $false }
    $procId = [int]$o.pid
    if ($procId -le 0) { return $false }
    $p = Get-Process -Id $procId -ErrorAction SilentlyContinue
    if (-not $p) {
      Write-Action 'session' 'the state file says a character is in the world, but that client process has gone'
      Clear-BotState
      return $false
    }
    if (-not (Find-GameWindow)) {
      Write-Action 'session' 'the state file says a character is in the world, but no game window is on screen'
      Clear-BotState
      return $false
    }
    return $true
  } catch { return $false }
}

# A client that is already standing in the world can be adopted instead of logged into
# again: no PIN, no character select, nothing retyped. The state file only exists when this
# bot did the login, so when it is missing the traffic decides - a move request or an entity
# broadcast only exists once a character is in the world, and the login screen never sends
# either. Returns $true and leaves the reader running when it is in the world.
function Test-WorldByTraffic([int]$seconds = 8) {
  if (-not $script:MainProcess) { return $false }
  if (-not $script:Net) {
    $line = Start-EsroNet $script:MainProcess.Id
    Write-Net $line
    if (-not $script:Net) { return $false }
  }
  $until = (Get-Date).AddSeconds($seconds)
  while ((Get-Date) -lt $until) {
    Start-Sleep -Milliseconds 250
    Update-EsroNet
    if ($script:Net -and $script:Net.WorldFrames -gt 0) {
      Write-Action 'session' ('the traffic says a character is already in the world (' + $script:Net.WorldFrames + ' world frames so far), so the bot adopts this session instead of logging in again')
      return $true
    }
  }
  # A reader that is broken must never be read as "the character is not in the world".
  # Zero packets with a reader error is unknown; zero packets from a working reader is a no.
  $broken = $false
  if (-not $script:Net) { $broken = $true }
  else {
    if ($script:Net.Error) { $broken = $true }
    if ($script:Net.Packets -le 0) { $broken = $true }
  }
  if ($script:NetProblems -and $script:NetProblems.Count -gt 0) { $broken = $true }
  $seen = 0
  if ($script:Net) { $seen = $script:Net.Packets }
  Stop-EsroNet
  if ($broken) {
    Write-Action 'session' 'the reader could not tell whether a character is in the world: it saw no packets at all, which is a reader problem, not an answer about the game'
    return 'unknown'
  }
  Write-Action 'session' ('the reader works and saw ' + $seen + ' packets, but not one world frame, so there is no character in the world on that connection')
  return 'no'
}

# Gets from nothing to a character standing in the world. Returns $true when it did, and on
# failure leaves the reason in $script:Result with the client untouched.
function Enter-World {
  $connRetries = 0
  while ($true) {
    if (-not (Start-Client)) {
      if ($script:Result -eq 'unknown') { $script:Result = 'stopped: the client would not start' }
      $script:LeaveClientAlone = $true
      return $false
    }
    if (-not (Invoke-Login)) {
      if ($script:ConnectionFailed -and $connRetries -lt 1) {
        $connRetries = $connRetries + 1
        if ($script:LaunchPath -and $script:LaunchPath -like 'the client started directly*') {
          $o3 = Get-ObservedLaunch
          if ($o3) {
            $o3.directOk = $false
            Save-ObservedLaunch $o3
          }
          Write-Action 'login' 'the direct start with the launcher''s own command line still could not reach the server; recording that and using the launcher from now on'
        } else {
          Write-Action 'login' 'the launcher brought the client up but it could not reach the server (C8); closing it and starting it once more through Silkroad.exe'
        }
        Close-Session
        Start-Sleep -Seconds 10
        continue
      }
      if ($script:NoFocus) {
        $script:Result = 'stopped: the game window would not come to the foreground'
      } elseif ($script:IntegrityBlocked) {
        $script:Result = 'stopped: the game and the bot run at different integrity levels'
      } elseif ($script:InputRefused) {
        $script:Result = 'stopped: the client did not accept the typed input'
      } elseif ($script:ConnectionFailed) {
        Write-Action 'login' 'the client could not reach the server twice; stopping instead of retrying again'
        $script:Result = 'stopped: the client could not reach the server'
      } else {
        $script:Result = 'stopped: the login did not go through'
      }
      $script:LeaveClientAlone = $true
      return $false
    }
    if (-not (Invoke-Pin)) {
      $script:Result = 'stopped: the character lock did not accept the PIN'
      $script:LeaveClientAlone = $true
      return $false
    }
    Start-Sleep -Seconds 4
    Save-SessionShot $script:MainWindow 'after-pin'
    $charSig = Invoke-CharacterSelect
    if ($null -eq $charSig) {
      $script:Result = 'stopped: the character screen did not respond to the clicks'
      $script:LeaveClientAlone = $true
      return $false
    }
    if (-not (Wait-World $charSig)) {
      Write-Action 'session' 'could not reach the world on this attempt; the game is left as it is so the screen can be looked at'
      $script:Result = 'stopped: could not reach the world'
      $script:LeaveClientAlone = $true
      return $false
    }
    return $true
  }
}

# ---------------------------------------------------------------- main

# Second check, now that every function in this file has been defined: a missing helper
# must be found here, not in the middle of a login.
$botProblems = @()
foreach ($f in @('Get-Rect','Stop-GameProcesses','Start-Client','Wait-ScreenChange','Invoke-Login','Invoke-Pin','Invoke-CharacterSelect','Wait-World','Invoke-MacroSettings','Watch-Session','Close-Session','Save-SessionBundle','Resolve-Ui','Click-Ui','Click-UiPhysical','Measure-Screen','Find-BottomButtons','Set-AutoHunt','Send-PostedText','Send-PostedKey','Clear-Field','Test-LoginFormDead','Enter-World','Get-ObservedLaunch','Save-ObservedLaunch','Get-LauncherChildren','Split-CommandLine','Save-BotState','Clear-BotState','Test-InWorld','Get-GameWindowAny','Use-GameWindow','Dump-Windows','Find-GameWindow','Describe-Window','Test-GameWindow','Get-SelfPids','Get-DescendantPids','Write-WindowPoll','Get-IntegrityLine','Describe-Foreground','Assert-Foreground','Set-FieldText','Write-InputRefused','Start-EsroNet','Update-EsroNet','Test-WorldByTraffic','Test-CharacterSelect','Confirm-World','Stop-EsroNet','Write-Net','Initialize-Pktmon','Invoke-NetCycle','Stop-PktmonCapture','Start-EsroWatch','Stop-EsroWatch','Start-EsroRedirect','Stop-EsroRedirect','Get-EsroRedirectEvents','Start-EsroGateway','Stop-EsroGateway','Get-EsroGatewayEvents','Add-EsroHostsEntry','Remove-EsroHostsEntry','Get-EsroHostsState','Write-EsroGatewayFrames','Send-EsroReport','New-EsroReportText')) {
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
  Write-Action 'start' ('mode: ' + $Mode)
  while ($true) {
    $attempt = $attempt + 1
    Write-Action 'session' ('starting session attempt ' + $attempt)
    $resumed = $false
    if ($Mode -eq 'full' -and (Test-InWorld)) {
      $up = Get-GameWindowAny
      if ($up) {
        Use-GameWindow $up.Win $up.Proc
        Write-Action 'session' 'a character is already standing in the world from Start Client; taking over from here without logging in again'
        $resumed = $true
      }
    }
    if (-not $resumed) {
      $anyWindow = Get-GameWindowAny
      if ($anyWindow -and -not (Test-InWorld)) {
        Use-GameWindow $anyWindow.Win $anyWindow.Proc
        Write-Action 'session' 'a game window is already running that this bot did not start; asking the traffic whether a character is in the world before touching anything'
        $world = Test-WorldByTraffic 8
        if ($world -eq 'yes') { $resumed = $true }
        elseif ($world -eq 'unknown') {
          Write-Action 'session' 'a client is already running and the reader could not tell whether a character is in the world, so the bot stops here. It will not log in over a client that may already be in the game, and it will not close it.'
          $script:Result = 'stopped: a client is already running and the bot could not read its traffic to tell whether it is in the world; the game was left exactly as it was'
          $script:LeaveClientAlone = $true
          break
        }
      }
    }
    if (-not $resumed -and $Mode -eq 'login' -and (Test-InWorld)) {
      $up = Get-GameWindowAny
      if ($up) {
        Use-GameWindow $up.Win $up.Proc
        Write-Action 'session' 'a character is already standing in the world, so Start Client picks up that session instead of logging in again: no PIN, no character select, nothing retyped'
        $resumed = $true
      }
    }
    # Before anything is launched: watch where this machine connects. The client keeps its
    # gateway address inside its own data files, so watching the connection it opens is the
    # only way to learn the address without opening those files.
    try { Write-Action 'watch' (Start-EsroWatch) } catch { Write-Action 'watch' ('the connection watch did not start (' + $_.Exception.Message + ')') }
    if (-not $resumed) {
      if (-not (Enter-World)) { $exitCode = 1; break }
      Save-BotState 'in-world'
    }
    # The reader closes the watch itself, the moment it takes the capture over, so the
    # gateway connection cannot be lost in between.
    if ($script:Watch) {
      try { Write-Action 'watch' (Stop-EsroWatch) } catch { Write-Action 'watch' ('the connection watch could not be closed (' + $_.Exception.Message + ')') }
    }
    # Start reading the client's own connection. This line was missing, which is why the
    # reading window in his log ran with no reader behind it and printed nothing at all.
    # The relay is started before anything else touches the client, because the client has to
    # find it already listening. It is off unless the config turns it on.
    # The gateway hop, which is the smallest change of all: the client asks for its gateway by
    # name, so one hosts line sends that name here, the client connects to this machine, and
    # the answer it gets is rewritten to point the game connection at the relay as well. The
    # hosts line is removed again when the run ends.
    $gatewayCfg = $config.gateway
    $gatewayRunning = $false
    # A run that was killed hard - task manager, power cut - can leave the hosts block behind,
    # and while it is there the client cannot reach its real gateway at all. Clear it before
    # anything else happens, whatever this run is going to do, and put it back below only if
    # this run wants it.
    try {
      $staleHosts = Get-EsroHostsState
      if ($staleHosts -ne 'absent') {
        Write-Action 'hosts' ('a block from an earlier run was still in the hosts file (' + $staleHosts + '), so it is being removed before this run starts: otherwise the client would not reach its gateway')
        Write-Action 'hosts' (Remove-EsroHostsEntry)
      }
    } catch {
      Write-Action 'hosts' ('the hosts file could not be checked (' + $_.Exception.Message + '); if an earlier run left a block in it, it is still there')
    }
    if ($gatewayCfg -and $gatewayCfg.enabled -and $gatewayCfg.host -and $gatewayCfg.serverHost) {
      try {
        Initialize-EsroNet
        if ($gatewayCfg.editHosts) { Write-Action 'hosts' (Add-EsroHostsEntry -HostName ([string]$gatewayCfg.host) -Address '127.0.0.1') }
        # the agent relay first: the rewritten answer points the client at it
        $script:Relay = New-Object EsroRelay
        $script:Relay.Start([int]$gatewayCfg.agentPort, [string]$gatewayCfg.serverHost, [int]$gatewayCfg.agentPort, [int]$gatewayCfg.relayPort)
        $script:RelayActive = $true
        Write-Action 'relay' ('the game connection now comes here: ' + $script:Relay.ListenOn + ' -> ' + $script:Relay.Target)
        if ($gatewayCfg.rewrite) {
          $script:Gateway = New-Object EsroGateway
          $script:Gateway.Start([int]$gatewayCfg.listenPort, [string]$gatewayCfg.serverHost, [int]$gatewayCfg.port, [int]$gatewayCfg.agentPort)
          Write-Action 'gateway' $script:Gateway.Status()
        } else {
          # Pass-through only. The client is sent here by the hosts line and everything it
          # says is forwarded to the real gateway unchanged; nothing is rewritten, so nothing
          # can be rewritten wrongly. What this run answers is whether the game hop arrives
          # here too, which it does if the client reuses the address it just resolved.
          $script:GatewayRelay = New-Object EsroRelay
          $script:GatewayRelay.Start([int]$gatewayCfg.listenPort, [string]$gatewayCfg.serverHost, [int]$gatewayCfg.port, 0)
          Write-Action 'gateway' ('the gateway hop is passed through untouched: ' + $script:GatewayRelay.ListenOn + ' -> ' + $script:GatewayRelay.Target)
        }
        $gatewayRunning = $true
      } catch {
        Write-Action 'gateway' ('the gateway relay did not start (' + $_.Exception.Message + '); the run carries on without it')
        $script:Gateway = $null
      }
    }
    # The redirect is the other way in: it takes the client's packets on their way to the
    # server and hands them to the relay, so the client never has to be told anything. It
    # needs the relay listening first, and the relay's own connection has to come from a
    # port the redirect filter ignores, or the relay would redirect itself.
    $redirectMode = 'off'
    $redirectCfg = $config.redirect
    if ($redirectCfg -and $redirectCfg.mode) { $redirectMode = [string]$redirectCfg.mode }
    if (-not $script:RelayActive -and $redirectMode -eq 'redirect' -and $redirectCfg.serverHost) {
      try {
        Initialize-EsroNet
        $script:Relay = New-Object EsroRelay
        $script:Relay.Start([int]$redirectCfg.listenPort, $redirectCfg.serverHost, [int]$redirectCfg.serverPort, [int]$redirectCfg.relayPort)
        $script:RelayActive = $true
        Write-Action 'relay' ('listening on ' + $script:Relay.ListenOn + ' and forwarding to ' + $script:Relay.Target + '; the redirect below is what sends the client here')
      } catch {
        Write-Action 'relay' ('the relay did not start (' + $_.Exception.Message + '); the run carries on without it')
        $script:RelayActive = $false
        $redirectMode = 'off'
      }
    }
    if ($gatewayRunning) { $redirectMode = 'off' }
    if ($redirectMode -ne 'off' -and $redirectCfg -and $redirectCfg.serverHost) {
      try {
        $redirectStatus = Start-EsroRedirect -Mode $redirectMode -ServerHost ([string]$redirectCfg.serverHost) -ServerPort ([int]$redirectCfg.serverPort) -ListenPort ([int]$redirectCfg.listenPort) -RelayPort ([int]$redirectCfg.relayPort) -WatchFlows
        Write-Action 'redirect' $redirectStatus
        if ($redirectMode -eq 'redirect' -and -not $script:Redirect.Running) {
          Write-Problem ('the packet filter did not start: ' + $redirectStatus + '. The client will connect straight to the server, so nothing will be read or sent.')
        }
      } catch {
        Write-Action 'redirect' ('the packet filter did not start (' + $_.Exception.Message + '); the run carries on without it')
      }
    }
    if (-not $script:RelayActive -and $config.relay -and $config.relay.enabled -and $config.relay.serverHost) {
      try {
        Initialize-EsroNet
        $script:Relay = New-Object EsroRelay
        $script:Relay.Start([int]$config.relay.listenPort, $config.relay.serverHost, [int]$config.relay.serverPort)
        $script:RelayActive = $true
        Write-Action 'relay' ('listening on ' + $script:Relay.ListenOn + ' and forwarding to ' + $script:Relay.Target + '; the client must be pointed at this address for it to be used')
      } catch {
        Write-Action 'relay' ('the relay did not start (' + $_.Exception.Message + '); the run carries on without it')
        $script:RelayActive = $false
      }
    }
    # If the client has been pointed at the relay, the relay is the reader: it owns the byte
    # stream, so there are no capture cycles and nothing to inject into.
    if ($script:RelayActive -and -not $script:Net) {
      try {
        Initialize-EsroNet
        $script:Net = New-Object EsroNet
        $script:Net.StartPassive('127.0.0.1', [int]$config.relay.listenPort, $config.relay.serverHost, [int]$config.relay.serverPort)
        Write-Net $script:Relay.Status()
      } catch { Write-Action 'net' ('the relay reader could not start (' + $_.Exception.Message + ')') }
    }
    if (-not $script:Net -and $script:MainProcess) {
      try { Write-Net (Start-EsroNet $script:MainProcess.Id) }
      catch { Write-Action 'net' ('the reader could not start (' + $_.Exception.Message + '); the run carries on without it') }
    }
    if ($true) {
      if ($Mode -eq 'login') {
        Write-Action 'session' ('the login completed and ' + $config.character.name + ' is standing in the world')
        Write-Net 'watching the traffic for 60 seconds. MOVE THE CHARACTER NOW: walk him for a few seconds, stop, walk again. If the counter below moves while he walks, the reader is working; if it never moves, the reader is not seeing this connection.'
        $netUntil = (Get-Date).AddSeconds(60)
        while ((Get-Date) -lt $netUntil) {
          Start-Sleep -Milliseconds 250
          try { Update-EsroNet } catch { Write-Detail ('net update error: ' + $_.Exception.Message) }
        }
        if ($script:Net -and $script:Net.WorldFrames -le 0) {
          Write-Problem 'the bot believes the character is in the world, but in 60 seconds of reading there was not one world frame: no move request and no entity broadcast. Either the character is not in the world, or the reader is not seeing this connection.'
        }
        Stop-EsroNet
        Write-Action 'session' 'Start Client is done and the game is left running'
        $script:LeaveClientAlone = $true
        $script:Result = 'ready: the character is standing in the world'
        break
      }
    }
    Invoke-MacroSettings
    $outcome = Watch-Session ([int]$config.session.maxMinutes)
    if ($outcome -eq 'stopped') {
      if ($script:StopRequested -and $script:AutoHuntOn) {
        Write-Action 'stop' 'turning Auto-Hunt off before the bot goes away'
        Set-AutoHunt $false | Out-Null
        $script:AutoHuntOn = $false
        Write-Action 'stop' 'Auto-Hunt off, the game is still running'
      } else {
        Write-Action 'stop' 'Auto-Hunt was not switched on by this bot, so nothing was switched off; the game is still running'
      }
      $script:Result = 'stopped: the bot was stopped, the game is still running'
      $script:LeaveClientAlone = $true
      break
    }
    Close-Session
    $reconnects = $reconnects + 1
    if (-not $config.session.reconnectOnDrop) {
      $script:Result = 'stopped: the session was dropped and reconnecting is turned off in the config'
      $script:LeaveClientAlone = $true
      break
    }
    if ($reconnects -gt [int]$config.session.maxReconnects) {
      $script:Result = ('stopped: dropped ' + $reconnects + ' times, which is the limit in the config')
      $script:LeaveClientAlone = $true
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
  # The client is never closed from here. Stop leaves it running, an internal problem leaves
  # it running, and the only thing that closes it is a reconnect that needs a fresh login.
  try { Stop-EsroNet } catch { }
  # If the watch is still open, close it here too: a run that never reached the world still
  # holds the gateway connection, and that is exactly the run we most need to read.
  try { if ($script:Watch) { Write-Action 'watch' (Stop-EsroWatch) } } catch { }
  # Anything this run changed on the machine is put back here, whatever happened above.
  try {
    if ($script:Gateway) { Write-Action 'gateway' ('gateway relay stopped: ' + (Stop-EsroGateway)) }
    foreach ($line in (Get-EsroGatewayEvents)) { Write-Action 'gateway' $line }
    if ($script:GatewayRelay) {
      Write-Action 'gateway' ('the gateway hop carried ' + $script:GatewayRelay.Status())
      $script:GatewayRelay.Stop()
    }
    if ($script:Relay) { Write-Action 'relay' ('the game hop carried ' + $script:Relay.Status()) }
  } catch { }
  try {
    if ($script:HostsEdited) { Write-Action 'hosts' (Remove-EsroHostsEntry) }
  } catch { Write-Action 'hosts' ('the hosts file could not be cleaned (' + $_.Exception.Message + '); the block is still in it') }
  Write-Action 'close' 'the game is left running exactly as it is'
  if (-not $script:HeaderWritten -and $config) { Write-SessionHeader $config 'client window never appeared' }
  # The one line that answers the gateway test: did the game hop come to us or go straight to
  # the server. It is written before the log is closed so it is in the report as well.
  $hopLine = ''
  if ($gatewayRunning) {
    if ($script:Relay -and $script:Relay.Connections -gt 0) {
      $hopLine = 'THE GAME HOP WENT THROUGH THE RELAY: ' + $script:Relay.Connections + ' connection(s), ' + $script:Relay.BytesUp + ' bytes up and ' + $script:Relay.BytesDown + ' bytes down. The client used the address it had resolved, so the hosts line alone is enough and no frame needs rewriting.'
    } else {
      $hopLine = 'THE GAME HOP DID NOT COME TO THE RELAY: the client connected straight to the server, so the hosts line covers only the gateway hop and the network-layer redirect is the way in.'
    }
    Write-Action 'result' $hopLine
  }
  Write-SessionTail $script:Result
  $zip = Save-SessionBundle
  Write-Host ''
  Write-Host ('Session log : ' + $script:LogPath)
  Write-Host ('Send this   : ' + $zip)
  # One link at the end, so nobody has to copy anything out of the window.
  try {
    $reportText = New-EsroReportText -HopLine $hopLine -Zip $zip
    $sent = Send-EsroReport -Text $reportText -Title ('EsroBot ' + (Get-Date).ToString('yyyy-MM-dd HH:mm'))
    if ($sent) {
      $script:ReportUrl = $sent.Url
      Write-Action 'upload' ('the report was uploaded to ' + $sent.Service + ': the session log and the gateway frames, text only, no capture and no bundle. It contains the account name, the character name and everything the run did, and anyone with the link can read it.')
    } else {
      Write-Action 'upload' 'the report could not be uploaded to either service. Nothing else changed: the session log and the bundle are on this machine and their paths are printed above.'
    }
  } catch {
    Write-Action 'upload' ('the upload step failed (' + $_.Exception.Message + '); the run result is unchanged')
  }
  Write-Host ''
  if ($script:ReportUrl) { Write-Host ('REPORT: ' + $script:ReportUrl) }
}
exit $exitCode
