# Smoke test for EsroHunt on a clean Windows runner. Nothing here touches the game:
# there is no client on this machine, and that is the point - the failure path is the test.
$ErrorActionPreference = 'Continue'
$evidence = 'C:\evidence'
New-Item -ItemType Directory -Force -Path $evidence | Out-Null
$out = New-Object System.Collections.Generic.List[string]
function Say($t) { $out.Add($t); Write-Output $t }

Say "=== EsroHunt smoke test ==="
Say ("runner: " + $env:RUNNER_OS + " " + [System.Environment]::OSVersion.VersionString)

# 0. build the hook first, because the exe embeds it
$vswhere0 = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs0 = $null
if (Test-Path $vswhere0) { $vs0 = & $vswhere0 -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath }
if ($vs0) {
  $vc0 = Join-Path $vs0 "VC\Auxiliary\Build\vcvarsall.bat"
  $out0 = cmd /c "`"$vc0`" x86 >nul 2>&1 && cl /nologo /LD /EHsc /O2 hook\Hook.cpp /link ws2_32.lib /OUT:hook\Hook.dll 2>&1"
  if (Test-Path hook\Hook.dll) { Say ("hook dll built before the exe: " + (Get-Item hook\Hook.dll).Length + " bytes") } else { Say "FAIL: Hook.dll was not built"; Say ($out0 | Out-String) }
} else { Say "no C++ tools, the exe will embed whatever Hook.dll is committed" }

# 1. build
Push-Location hunt
$build = dotnet build EsroHunt.csproj -c Release -f net48 -v q --nologo 2>&1 | Out-String
Pop-Location
Say ("build exit: " + $LASTEXITCODE)
if ($LASTEXITCODE -ne 0) { Say $build }
$exe = (Resolve-Path 'hunt\bin\Release\net48\EsroHunt.exe' -ErrorAction SilentlyContinue)
if (-not $exe) { Say "FAIL: no exe was produced"; $out | Set-Content "$evidence\smoke.txt"; exit 1 }
Say ("exe: " + $exe + "  " + (Get-Item $exe).Length + " bytes  md5 " + (Get-FileHash $exe -Algorithm MD5).Hash)

# 2. seed settings so we can prove load and save
$appDir = Join-Path $env:APPDATA 'EsroHunt'
New-Item -ItemType Directory -Force -Path $appDir | Out-Null
$ini = Join-Path $appDir 'settings.ini'
@(
  'ClientRoot=D:\fakeclient',
  'Character=SmokeMarker',
  'Username=smoke-user',
  'LoginPort=12191',
  'GamePort=18004',
  'Slots=Select,Attack',
  'AutoLogin=0',
  'ServerIp=51.77.190.98'
) | Set-Content $ini -Encoding UTF8
Say "seeded settings at $ini"
# a stand-in client in the folder, so the launch path runs without the game
New-Item -ItemType Directory -Force -Path 'D:\fakeclient' | Out-Null
Copy-Item 'hook\bin\Release\net48\FakeClient.exe' 'D:\fakeclient\SRO_Client_VTX.exe' -Force -ErrorAction SilentlyContinue

# 3. start it
$p = Start-Process -FilePath $exe -PassThru
Start-Sleep -Seconds 8
if ($p.HasExited) {
  Say ("FAIL: the exe exited on its own, code " + $p.ExitCode)
  $crash = Join-Path $env:APPDATA 'EsroHunt\crash.txt'
  if (Test-Path $crash) { Say "--- crash ---"; Say (Get-Content $crash -Raw); Say "--- end crash ---"; Copy-Item $crash docs\ -Force }
  $out | Set-Content "$evidence\smoke.txt"; exit 1
}
$p.Refresh()
Say ("started, pid " + $p.Id + ", window title: '" + $p.MainWindowTitle + "'")

# 4. look inside the window
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$root = [System.Windows.Automation.AutomationElement]::RootElement
$cond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $p.Id)
$win = $root.FindFirst([System.Windows.Automation.TreeScope]::Children, $cond)
if (-not $win) { Say "FAIL: no window was found for the process" }
else {
  Say ("window: '" + $win.Current.Name + "' class " + $win.Current.ClassName)
  $all = $win.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
  $tabs = @(); $buttons = @(); $edits = @()
  foreach ($e in $all) {
    $t = $e.Current.ControlType.ProgrammaticName
    if ($t -eq 'ControlType.TabItem') { $tabs += $e.Current.Name }
    elseif ($t -eq 'ControlType.Button') { $buttons += $e.Current.Name }
    elseif ($t -eq 'ControlType.Edit') { $edits += $e }
  }
  Say ("tabs: " + ($tabs -join ' | '))
  Say ("buttons: " + ($buttons -join ' | '))
  Say ("edit fields: " + $edits.Count)
  if ($tabs.Count -ne 4) { Say ("FAIL: expected four tabs, found " + $tabs.Count) }
  if ($buttons.Count -lt 4) { Say ("FAIL: expected at least four buttons, found " + $buttons.Count) }

  # 5. screenshot before pressing anything
  $r = $win.Current.BoundingRectangle
  $bmp = New-Object System.Drawing.Bitmap ([int]$r.Width), ([int]$r.Height)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen([int]$r.X, [int]$r.Y, 0, 0, $bmp.Size)
  $bmp.Save("$evidence\hunt-window.png", [System.Drawing.Imaging.ImageFormat]::Png)
  Say "screenshot: hunt-window.png"

  # 6. press Start Client for real, by clicking where the button is, and read the log file
  $logFile = Join-Path $env:APPDATA 'EsroHunt\last-run.log'
  Remove-Item $logFile -ErrorAction SilentlyContinue
  $r2 = $win.Current.BoundingRectangle
  $bx = [int]($r2.X + 62); $by = [int]($r2.Y + 55)
  Say ("clicking Start Client at " + $bx + "," + $by)
  [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point($bx, $by)
  Start-Sleep -Milliseconds 300
  Add-Type -MemberDefinition '[DllImport("user32.dll")] public static extern void mouse_event(uint f, int dx, int dy, uint d, System.IntPtr e);' -Name M -Namespace W -PassThru | Out-Null
  [W.M]::mouse_event(0x0002, 0, 0, 0, [System.IntPtr]::Zero)
  Start-Sleep -Milliseconds 80
  [W.M]::mouse_event(0x0004, 0, 0, 0, [System.IntPtr]::Zero)
  Start-Sleep -Seconds 7
  if ($p.HasExited) { Say ("FAIL: it exited after Start Client, code " + $p.ExitCode) }
  else {
    Say "still running after Start Client"
    try {
      $bmp2 = New-Object System.Drawing.Bitmap ([int]$r2.Width), ([int]$r2.Height)
      $g2 = [System.Drawing.Graphics]::FromImage($bmp2)
      $g2.CopyFromScreen([int]$r2.X, [int]$r2.Y, 0, 0, $bmp2.Size)
      $bmp2.Save("$evidence\hunt-after.png", [System.Drawing.Imaging.ImageFormat]::Png)
      Say "screenshot after the click: hunt-after.png"
    } catch { Say ("screenshot after the click failed: " + $_.Exception.Message) }
    if (Test-Path $logFile) {
      $logText = Get-Content $logFile -Raw
      Say "--- log file ---"
      Say $logText
      Say "--- end log ---"
      if ($logText -match 'the real server is 51\.77\.190\.98') { Say "PASS: the relay says the real server address out loud" } else { Say "FAIL: the relay does not name the real server address" }
      if ($logText -match 'forwarding to 127\.0\.0\.1:12191 and') { Say "FAIL: the relay is forwarding to itself again" } else { Say "PASS: the relay is not forwarding to itself" }
      if ($logText -match 'client: started from') { Say "PASS: the client was launched" } else { Say "NOTE: the client launch line is not in the log" }
      Copy-Item $logFile docs\ -Force
    } else { Say "FAIL: no log file was written" }

    # the settings have to be reachable: click the General section and photograph it
    Say ("clicking General at " + ($r2.X + 431) + "," + ($r2.Y + 97))
    [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$r2.X + 431), ([int]$r2.Y + 97))
    Start-Sleep -Milliseconds 300
    [W.M]::mouse_event(0x0002, 0, 0, 0, [System.IntPtr]::Zero)
    Start-Sleep -Milliseconds 80
    [W.M]::mouse_event(0x0004, 0, 0, 0, [System.IntPtr]::Zero)
    Start-Sleep -Seconds 2
    try {
      $bmp3 = New-Object System.Drawing.Bitmap ([int]$r2.Width), ([int]$r2.Height)
      $g3 = [System.Drawing.Graphics]::FromImage($bmp3)
      $g3.CopyFromScreen([int]$r2.X, [int]$r2.Y, 0, 0, $bmp3.Size)
      $bmp3.Save("$evidence\hunt-general.png", [System.Drawing.Imaging.ImageFormat]::Png)
      Say "screenshot of the General section: hunt-general.png"
    } catch { Say ("screenshot of General failed: " + $_.Exception.Message) }
  }
}

# 7. close it and check the settings came back
try { $p.CloseMainWindow() | Out-Null } catch { }
Start-Sleep -Seconds 3
if (-not $p.HasExited) { try { $p.Kill() } catch { } }
Say "closed"
$after = Get-Content $ini -Raw
Say "--- settings after the run ---"
Say $after
if ($after -match 'Character=SmokeMarker') { Say "PASS: settings survived" } else { Say "FAIL: the seeded setting was lost" }


Say ""
Say "=== hook test: does connect() get rewritten ==="
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vsPath = $null
if (Test-Path $vswhere) { $vsPath = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath }
if (-not $vsPath) { Say "FAIL: no Visual Studio C++ tools on this runner" }
else {
  $vcvars = Join-Path $vsPath "VC\Auxiliary\Build\vcvarsall.bat"
  Say ("vcvars: " + $vcvars)
  $cl = cmd /c "`"$vcvars`" x86 >nul 2>&1 && cl /nologo /LD /EHsc /O2 hook\Hook.cpp /link ws2_32.lib /OUT:hook\Hook.dll 2>&1"
  Say ($cl | Out-String)
  if (Test-Path hook\Hook.dll) { Say ("hook dll: " + (Get-Item hook\Hook.dll).Length + " bytes"); Copy-Item hook\Hook.dll docs\ -Force } else { Say "FAIL: Hook.dll was not built" }

  $b1 = dotnet build hook\Injector.csproj -c Release -f net48 -v q --nologo 2>&1 | Out-String
  $b2 = dotnet build hook\FakeClient.csproj -c Release -f net48 -v q --nologo 2>&1 | Out-String
  Say ("injector build exit " + $LASTEXITCODE)
  $inj = (Resolve-Path 'hook\bin\Release\net48\EsroHuntInjector.exe' -ErrorAction SilentlyContinue)
  $fc = (Resolve-Path 'hook\bin\Release\net48\FakeClient.exe' -ErrorAction SilentlyContinue)
  if (-not $inj -or -not $fc) { Say "FAIL: the injector or the stand-in client was not built"; Say $b1; Say $b2 }
  else {
    Say ("injector: " + $inj)
    Copy-Item $inj docs\ -Force
    Remove-Item "$env:TEMP\EsroHunt-hook.log" -ErrorAction SilentlyContinue
    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 12191)
    $listener.Start()
    $dll = (Resolve-Path hook\Hook.dll).Path
    Say "--- the stand-in client, injected, told to connect to 203.0.113.9:12191 ---"
    $r = & $inj $fc $dll 0 203.0.113.9 12191 2>&1 | Out-String
    Say $r
    Start-Sleep -Milliseconds 800
    $saw = $false
    try { $saw = $listener.Pending() } catch { }
    Say ("the local listener saw a connection: " + $saw)
    if ($saw) { Say "PASS: the hook sent the client to this machine instead of the real address" } else { Say "FAIL: nothing arrived at the local listener" }
    $listener.Stop()
    Say "--- the same client, not injected, for comparison ---"
    $plain = & $fc 203.0.113.9 12191 2>&1 | Out-String
    Say $plain
    if (Test-Path "$env:TEMP\EsroHunt-hook.log") {
      Say "--- hook log ---"
      Say (Get-Content "$env:TEMP\EsroHunt-hook.log" -Raw)
      Copy-Item "$env:TEMP\EsroHunt-hook.log" docs\ -Force
    } else { Say "no hook log was written" }
  }
}

Say "=== done ==="
# the chain self test: a mock server that speaks the frame format, run inside the built exe
$stFile = Join-Path $env:TEMP 'EsroHunt-selftest.txt'
if (Test-Path $stFile) { Remove-Item $stFile -Force }
$st = Start-Process -FilePath $exe -ArgumentList '--selftest' -Wait -PassThru
$stText = if (Test-Path $stFile) { Get-Content $stFile -Raw } else { "the self test wrote no result file" }
$out += "`n--- chain self test (exit $($st.ExitCode)) ---`n" + $stText
Copy-Item $stFile docs\selftest.txt -Force -ErrorAction SilentlyContinue

$out | Set-Content "$evidence\smoke.txt"
New-Item -ItemType Directory -Force -Path docs | Out-Null
Copy-Item "$evidence\smoke.txt" docs\ -Force
if (Test-Path "$evidence\hunt-window.png") { Copy-Item "$evidence\hunt-window.png" docs\ -Force }
if (Test-Path "$evidence\hunt-after.png") { Copy-Item "$evidence\hunt-after.png" docs\ -Force }
if (Test-Path "$evidence\hunt-general.png") { Copy-Item "$evidence\hunt-general.png" docs\ -Force }

# touched to trigger the smoke run for the section-button build

# trigger: menu build

# trigger: opens on General

# trigger: key work off the path

# trigger: shell build

# trigger: shell docking fixed

# trigger: layout line

# trigger: crash reporting

# trigger: page index bounds

# trigger: wsasend hook build

# trigger: injection only

# trigger: background input

# trigger: hook log and plain start

# trigger: hook race fix

# trigger: hook pointers

# trigger: observer only

# trigger: traffic-based screen detection

# trigger: server select and pin

# trigger: tcp offsets

# trigger: foreground gate

# trigger: client-area clicks

# trigger: frame logging

# trigger: frame dump

# trigger: duplicate fix

# trigger: redaction

# trigger: frame builder
// run 1797774818
// run 1797775165
// run 1797775556
// run 1797775738
// run 1797777264
// run 1797777419
// run 1797777591
// run 1797779017
// run 1797779272
// run 1797783092
// run 1797796157
