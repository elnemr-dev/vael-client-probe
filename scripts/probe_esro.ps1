# The recorder, tested end to end on Windows: the recorder starts first, a stand-in sBot starts
# afterwards and opens a connection, and the report has to show the SYN and the first frames.

$ErrorActionPreference = 'Continue'
New-Item -ItemType Directory -Force C:\evidence | Out-Null
$repo = $env:GITHUB_WORKSPACE
function Step($n) { Write-Output ""; Write-Output ("===== " + $n + " =====") }

Step 'build'
Push-Location (Join-Path $repo 'record')
dotnet build -c Release -v q --nologo 2>&1 | Select-Object -Last 4 | ForEach-Object { Write-Output $_ }
Pop-Location
Push-Location (Join-Path $repo 'recordtest')
dotnet build -c Release -v q --nologo 2>&1 | Select-Object -Last 4 | ForEach-Object { Write-Output $_ }
Pop-Location
$rec = Join-Path $repo 'record\bin\Release\net48\EsroRecord.exe'
$sbot = Join-Path $repo 'recordtest\bin\Release\net48\sbot.exe'
Write-Output ("recorder present: " + (Test-Path $rec) + "   stand-in present: " + (Test-Path $sbot))

Step 'the recorder first, with nothing running'
$rp = Start-Process -FilePath $rec -PassThru -RedirectStandardOutput C:\evidence\record.log -RedirectStandardError C:\evidence\record.err
Start-Sleep -Seconds 8
Write-Output ("recorder pid " + $rp.Id + " running=" + (-not $rp.HasExited))

Step 'the stand-in sBot, started afterwards'
& $sbot 51.254.3.210 11101 12 2>&1 | ForEach-Object { Write-Output $_ }
Write-Output ("stand-in exit " + $LASTEXITCODE)
Start-Sleep -Seconds 4

Step 'waiting for the recorder to finish by itself'
$deadline = (Get-Date).AddSeconds(150)
while (-not $rp.HasExited -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 3 }
Write-Output ("recorder exited: " + $rp.HasExited)

Step 'the recorder report'
Get-Content C:\evidence\record.log -ErrorAction SilentlyContinue | ForEach-Object { Write-Output $_ }
Write-Output "--- stderr ---"
Get-Content C:\evidence\record.err -ErrorAction SilentlyContinue | ForEach-Object { Write-Output $_ }
