# Temporary: what does pktmon real-time actually print, and does it include payload bytes?
# Answers one question: can the bot read game packets live from pktmon's console output,
# or does it have to rotate short ETL captures instead?
$ErrorActionPreference = 'Continue'
New-Item -ItemType Directory -Force C:\evidence | Out-Null
$out = 'C:\evidence\pktmon_rt.txt'
$err = 'C:\evidence\pktmon_rt_err.txt'
Remove-Item $out, $err -ErrorAction SilentlyContinue

Write-Output ('pktmon present: ' + [bool](Get-Command pktmon -ErrorAction SilentlyContinue))
pktmon filter remove 2>&1 | Out-Null
pktmon filter add -p 80 -m tcp 2>&1 | Out-Null
Write-Output '--- filters'
pktmon filter list 2>&1 | Write-Output

$proc = Start-Process pktmon -ArgumentList @('start', '--capture', '--pkt-size', '0', '--log-mode', 'real-time') `
  -RedirectStandardOutput $out -RedirectStandardError $err -NoNewWindow -PassThru
Start-Sleep -Seconds 2

try {
  $r = Invoke-WebRequest -Uri 'http://example.com/' -UseBasicParsing -TimeoutSec 15
  Write-Output ('http status ' + $r.StatusCode)
} catch { Write-Output ('http failed: ' + $_.Exception.Message) }

try {
  $c = New-Object System.Net.Sockets.TcpClient
  $c.Connect('example.com', 80)
  $s = $c.GetStream()
  $msg = [Text.Encoding]::ASCII.GetBytes("GET /MARKERX HTTP/1.0`r`nHost: example.com`r`n`r`n")
  $s.Write($msg, 0, $msg.Length); $s.Flush()
  Start-Sleep -Milliseconds 500
  $c.Close()
  Write-Output 'raw tcp sent'
} catch { Write-Output ('raw tcp failed: ' + $_.Exception.Message) }

Start-Sleep -Seconds 3
pktmon stop 2>&1 | Write-Output
Start-Sleep -Seconds 1
try { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } catch { }

$lines = @(Get-Content $out -ErrorAction SilentlyContinue)
Write-Output ('real-time lines: ' + $lines.Count)
Write-Output '--- first 30 lines'
$lines | Select-Object -First 30 | Write-Output
Write-Output '--- lines containing MARKERX in hex (4d41524b455258) or GET (47455420)'
$lines | Select-String -SimpleMatch '4d41524b455258' | Select-Object -First 3 | ForEach-Object { $_.Line }
$lines | Select-String -SimpleMatch '47455420' | Select-Object -First 3 | ForEach-Object { $_.Line }
Write-Output '--- last 15 lines'
$lines | Select-Object -Last 15 | Write-Output
Write-Output '--- stderr'
Get-Content $err -ErrorAction SilentlyContinue | Select-Object -First 20 | Write-Output
