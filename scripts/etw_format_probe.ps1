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
  Write-Output ('marker as ascii in xml: ' + ($text.Contains('ETWMARKER99')))
  Write-Output ('marker as hex in xml: ' + ($text.ToLower().Contains('4554574d41524b45523939')))
  $blobs = [regex]::Matches($text, '>([0-9A-Fa-f]{200,})<')
  Write-Output ('long hex blobs: ' + $blobs.Count)
  for ($i = 0; $i -lt [Math]::Min(2, $blobs.Count); $i++) {
    $b = $blobs[$i].Groups[1].Value
    Write-Output ('  blob ' + $i + ' length ' + $b.Length + ' starts ' + $b.Substring(0, [Math]::Min(160, $b.Length)))
  }
  $provs = [regex]::Matches($text, 'Provider Guid="\{([0-9a-fA-F-]+)\"')
  $counts = @{}
  foreach ($p in $provs) { $g = $p.Groups[1].Value; if ($counts.ContainsKey($g)) { $counts[$g]++ } else { $counts[$g] = 1 } }
  Write-Output '--- providers by event count'
  $counts.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 6 | ForEach-Object { Write-Output ('  ' + $_.Key + '  ' + $_.Value) }
  Write-Output '--- the event block that carries the first long hex blob'
  if ($blobs.Count -gt 0) {
    $idx = $blobs[0].Index
    $start = [Math]::Max(0, $idx - 900)
    Write-Output $text.Substring($start, [Math]::Min(1400, $text.Length - $start))
  }
}

  Write-Output '--- the full blob that carries the marker'
  $mk = '4554574d41524b45523939'
  $hit = $null
  foreach ($b in $blobs) { if ($b.Groups[1].Value.ToLower().Contains($mk)) { $hit = $b; break } }
  if ($hit) {
    $v = $hit.Groups[1].Value
    Write-Output ('blob length ' + $v.Length + ' (bytes ' + ($v.Length / 2) + ')')
    Write-Output $v
    $idx = $v.ToLower().IndexOf($mk)
    Write-Output ('marker at hex offset ' + $idx + ', which is ' + ($idx / 2) + ' bytes into the blob')
    $from = [Math]::Max(0, $idx - 160)
    Write-Output ('context before the marker: ' + $v.Substring($from, [Math]::Min($idx - $from, 200)))
  } else { Write-Output 'the marker blob was not found among the long blobs' }

}
