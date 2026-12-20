# The clientless probe, run on a Windows runner.
#
# No game client is needed for the question this answers: can a program that only speaks the
# protocol get through the gateway's security handshake and log in? The probe does the whole
# handshake itself, prints every byte both ways, and ends with one verdict line and a report link.
#
# It runs twice: once on a clean machine, and once with the launcher started first, because the
# launcher may be what makes the server accept a connection from this address.

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
New-Item -ItemType Directory -Force C:\evidence | Out-Null
$repo = $env:GITHUB_WORKSPACE
function Step($n) { Write-Output ""; Write-Output ("===== " + $n + " =====") }

Step 'state'
Write-Output ("user set: " + [bool]$env:ESRO_USER + "   password set: " + [bool]$env:ESRO_PASS)
foreach ($p in @('D:\esro\client','D:\sro\client')) {
  Write-Output ("check " + $p + " exists=" + (Test-Path $p))
  if (Test-Path $p) { Get-ChildItem $p -Filter *.exe -ErrorAction SilentlyContinue | Select-Object -First 10 Name,Length | Format-Table | Out-String | Write-Output }
}
$launchers = @(Get-ChildItem D:\ -Recurse -Filter 'Silkroad.exe' -ErrorAction SilentlyContinue | Select-Object -First 3)
foreach ($h in $launchers) { Write-Output ("launcher found: " + $h.FullName) }
if (-not $launchers) { Write-Output "no launcher on this runner" }

Step 'build the probe'
Push-Location (Join-Path $repo 'probe')
dotnet build -c Release -v q --nologo 2>&1 | Select-Object -Last 6 | ForEach-Object { Write-Output $_ }
$exe = Join-Path $repo 'probe\bin\Release\net48\EsroProbe.exe'
Write-Output ("probe exe present: " + (Test-Path $exe))
if (-not (Test-Path $exe)) { Write-Output "the probe did not build; stopping"; Pop-Location; exit 1 }

Step 'attempt 1: the probe alone'
& $exe --fast --label=alone 2>&1 | ForEach-Object { Write-Output $_ }
Write-Output ("attempt 1 exit " + $LASTEXITCODE)
Copy-Item (Join-Path $repo 'probe\bin\Release\net48\*.log') C:\evidence\ -ErrorAction SilentlyContinue

if ($launchers.Count -gt 0) {
  Step 'the launcher'
  $launcher = $launchers[0].FullName
  $dir = Split-Path $launcher
  Write-Output ("starting " + $launcher)
  try { Start-Process -FilePath $launcher -WorkingDirectory $dir } catch { Write-Output ("the launcher did not start: " + $_) }
  Start-Sleep -Seconds 45
  Write-Output "processes after the launcher:"
  Get-Process | Where-Object { $_.ProcessName -match 'Silkroad|SRO|Macro|Vortex|MaxiGuard|Replacer' } | Select-Object Id,ProcessName | Format-Table | Out-String | Write-Output
  Write-Output "game connections:"
  Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue | Where-Object { $_.RemotePort -in @(11101,18017,15779) } | Select-Object RemoteAddress,RemotePort,OwningProcess | Format-Table | Out-String | Write-Output

  Step 'attempt 2: the probe again, with the launcher and whatever it started'
  & $exe --fast --label=after-launcher 2>&1 | ForEach-Object { Write-Output $_ }
  Write-Output ("attempt 2 exit " + $LASTEXITCODE)
  Copy-Item (Join-Path $repo 'probe\bin\Release\net48\*.log') C:\evidence\ -ErrorAction SilentlyContinue
}

Step 'done'
Get-ChildItem C:\evidence | Select-Object Name,Length | Format-Table | Out-String | Write-Output
Pop-Location
