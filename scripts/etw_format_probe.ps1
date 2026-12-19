# Temporary: what is actually inside a Microsoft-Windows-NDIS-PacketCapture event?
# pktmon writes those events and can turn them into packets, so the bytes are in there.
# Before writing a real-time ETW consumer, look at the raw event payload.
$ErrorActionPreference = 'Continue'
New-Item -ItemType Directory -Force C:\evidence | Out-Null
$etl = 'C:\evidence\etw.etl'
$xml = 'C:\evidence\etw.xml'
Remove-Item $etl, $xml -Force -ErrorAction SilentlyContinue

pktmon filter remove 2>&1 | Out-Null
$add = & pktmon filter add -p 80 -t tcp 2>&1
Write-Output ('filter add said: ' + ($add -join ' | '))
$list = & pktmon filter list 2>&1
Write-Output ('filter list: ' + ($list -join ' | '))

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
& tracerpt $etl -of XML -o $xml -y 2>&1 | Select-Object -Last 3 | ForEach-Object { Write-Output ('tracerpt: ' + $_) }
if (Test-Path $xml) {
  $text = Get-Content $xml -Raw
  Write-Output ('xml size: ' + $text.Length)
  Write-Output ('xml mentions the provider: ' + ($text -match 'NDIS-PacketCapture|2ed6006e'))
  Write-Output '--- first 60 lines of the xml'
  Get-Content $xml -TotalCount 60 | ForEach-Object { Write-Output $_ }
  Write-Output '--- first event block that carries data'
  $m = [regex]::Match($text, '(?s)<Event[^>]*>.{0,1500}')
  if ($m.Success) { Write-Output $m.Value } else { Write-Output 'no <Event> element found' }
}
