# Temporary: read the exact layout of an NDIS packet capture event.
# pktmon writes those events and can rebuild packets from them, so the bytes are in there.
$ErrorActionPreference = 'Continue'
New-Item -ItemType Directory -Force C:\evidence | Out-Null
$etl = 'C:\evidence\etw.etl'
$xml = 'C:\evidence\etw.xml'
Remove-Item $etl, $xml -Force -ErrorAction SilentlyContinue

pktmon filter remove 2>&1 | Out-Null
$add = & pktmon filter add -p 80 -t tcp 2>&1
Write-Output ('filter add said: ' + ($add -join ' | '))
Write-Output ('filter list: ' + ((& pktmon filter list 2>&1) -join ' | '))

& pktmon start --capture --pkt-size 0 --file $etl 2>&1 | Out-Null
Start-Sleep -Milliseconds 500
try {
  $c = New-Object System.Net.Sockets.TcpClient
  $c.Connect('example.com', 80)
  $s = $c.GetStream()
  $msg = [Text.Encoding]::ASCII.GetBytes("GET /ETWMARKER99 HTTP/1.0`r`nHost: example.com`r`n`r`n")
  $s.Write($msg, 0, $msg.Length); $s.Flush()
  $buf = New-Object byte[] 1024
  $n = $s.Read($buf, 0, $buf.Length)
  Write-Output ('read back ' + $n + ' bytes')
  $c.Close()
} catch { Write-Output ('tcp failed: ' + $_.Exception.Message) }
Start-Sleep -Milliseconds 800
& pktmon stop 2>&1 | Out-Null
pktmon filter remove 2>&1 | Out-Null

Write-Output ('etl size: ' + (Get-Item $etl -ErrorAction SilentlyContinue).Length)
& tracerpt $etl -of XML -o $xml -y 2>&1 | Out-Null
if (-not (Test-Path $xml)) { Write-Output 'no xml was written'; exit 0 }

$text = Get-Content $xml -Raw
Write-Output ('xml size: ' + $text.Length)
$mk = '4554574d41524b45523939'
Write-Output ('marker as hex in xml: ' + $text.ToLower().Contains($mk))

$blobs = [regex]::Matches($text, '>([0-9A-Fa-f]{40,})<')
Write-Output ('hex blobs of 40+ chars: ' + $blobs.Count)

$hit = $null
foreach ($b in $blobs) { if ($b.Groups[1].Value.ToLower().Contains($mk)) { $hit = $b; break } }

if ($hit -eq $null) {
  Write-Output 'no blob carries the marker'
  exit 0
}

$v = $hit.Groups[1].Value
Write-Output ('blob hex length ' + $v.Length + ' = ' + ($v.Length / 2) + ' bytes')
Write-Output ('marker starts at byte ' + ($v.ToLower().IndexOf($mk) / 2))
Write-Output '--- the whole blob'
Write-Output $v
Write-Output '--- the four blobs before it and the four after'
$idx = $blobs.IndexOf($hit)
for ($i = [Math]::Max(0, $idx - 4); $i -le [Math]::Min($blobs.Count - 1, $idx + 4); $i++) {
  $bv = $blobs[$i].Groups[1].Value
  Write-Output ('  [' + $i + '] ' + ($bv.Length / 2) + ' bytes: ' + $bv.Substring(0, [Math]::Min(120, $bv.Length)))
}
