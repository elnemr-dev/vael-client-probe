# Temporary: does the bot's own ETW consumer receive live packets?
$ErrorActionPreference = 'Continue'
$root = $env:GITHUB_WORKSPACE
if (-not $root) { $root = (Get-Location).Path }
$netSrc = Get-Content (Join-Path $root 'bot/app/engine/esro-net.ps1') -Raw
$etwSrc = Get-Content (Join-Path $root 'bot/app/engine/esro-etw.ps1') -Raw
# a checkout on Windows has CRLF line endings, so the here-string markers have to allow it;
# the earlier probe matched nothing and compiled an empty source, which is why the type was
# never found
$netSrc = $netSrc -replace "`r`n", "`n"
$etwSrc = $etwSrc -replace "`r`n", "`n"
$m1 = [regex]::Match($netSrc, "(?s)@'\n(.*?)\n'@").Groups[1].Value
$m2 = [regex]::Match($etwSrc, "(?s)@'\n(.*?)\n'@").Groups[1].Value
Write-Output ('net block: ' + $m1.Length + ' chars, etw block: ' + $m2.Length + ' chars')
$m2 = $m2 -replace '(?m)^using [^;]+;\s*$', ''
try { Add-Type -TypeDefinition ($m1 + "`n" + $m2) -Language CSharp -ErrorAction Stop; Write-Output 'compile: ok' }
catch { Write-Output ('compile failed: ' + $_.Exception.Message); exit 0 }

$c = New-Object System.Net.Sockets.TcpClient
$c.Connect('example.com', 80)
$local = $c.Client.LocalEndPoint
$remote = $c.Client.RemoteEndPoint
Write-Output ('connection ' + $local + ' -> ' + $remote)

$lip = $local.Address.ToString(); if ($lip.StartsWith('::ffff:')) { $lip = $lip.Substring(7) }
$rip = $remote.Address.ToString(); if ($rip.StartsWith('::ffff:')) { $rip = $rip.Substring(7) }
$e = New-Object EsroEtw -ArgumentList 'EsroNetProbe', $lip, $local.Port, $rip, $remote.Port
$e.Start()
Write-Output ('after start: running=' + $e.Running + ' error=' + $e.Error)
Start-Sleep -Milliseconds 700

$marker = 'LIVEMARKER777'
$s = $c.GetStream()
$msg = [Text.Encoding]::ASCII.GetBytes("GET /$marker HTTP/1.0`r`nHost: example.com`r`n`r`n")
$s.Write($msg, 0, $msg.Length); $s.Flush()
$buf = New-Object byte[] 2048
$n = $s.Read($buf, 0, $buf.Length)
Write-Output ('read back ' + $n + ' bytes')
Start-Sleep -Milliseconds 1500
$c.Close()
Start-Sleep -Milliseconds 500

Write-Output ($e.Status())
Write-Output ('last packet hex (first 96 bytes): ' + $e.LastHex)
$hexMarker = -join ([Text.Encoding]::ASCII.GetBytes($marker) | ForEach-Object { $_.ToString('x2') })
Write-Output ('marker in hex: ' + $hexMarker)
Write-Output ('marker found in captured packet: ' + $e.LastHex.Contains($hexMarker))
$e.Stop()
Write-Output 'stopped'
