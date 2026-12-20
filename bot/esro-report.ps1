# esro-report.ps1 - the run's report, sent out on its own at the end.
#
# Nobody should have to sit and copy a log out of a window at two in the morning. When a run
# ends, its report - the session log and the gateway frame dump, as text - is posted to a
# public paste service and the resulting link is printed as the last line of the window.
#
# Two services, tried in order, both with a plain POST and no key of any kind:
#   dpaste.com   form post, 250 KB, seven day expiry
#   paste.rs     raw body post, smaller limit, so the text is cut for it
# If both fail the run is untouched: the local file paths are printed as they always were.
#
# What goes out is text only - never the capture, never the session bundle - and the log says
# so, because the report carries the account name, the character name and everything the run
# did. Anyone with the link can read it.

function ConvertTo-EsroFormValue([string]$text) {
  # Percent-encoding done here rather than with EscapeDataString, which throws on long input.
  $sb = New-Object System.Text.StringBuilder
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
  foreach ($b in $bytes) {
    if (($b -ge 48 -and $b -le 57) -or ($b -ge 65 -and $b -le 90) -or ($b -ge 97 -and $b -le 122) -or $b -eq 45 -or $b -eq 46 -or $b -eq 95 -or $b -eq 126) {
      [void]$sb.Append([char]$b)
    } else {
      [void]$sb.Append('%' + $b.ToString('X2'))
    }
  }
  return $sb.ToString()
}

function Send-EsroReport {
  param([string]$Text, [string]$Title = 'EsroBot run')

  # 1. dpaste: takes the whole report, expires on its own
  try {
    $body = 'content=' + (ConvertTo-EsroFormValue $Text) + '&expiry_days=7&title=' + (ConvertTo-EsroFormValue $Title)
    $r = Invoke-WebRequest -Uri 'https://dpaste.com/api/v2/' -Method POST -Body $body -ContentType 'application/x-www-form-urlencoded' -UseBasicParsing -TimeoutSec 25
    $url = ([string]$r.Content).Trim()
    if ($url -match '^https?://[^\s]+$') { return (New-Object psobject -Property @{ Url = $url; Service = 'dpaste.com' }) }
    Write-Detail ('dpaste answered with something that is not a link: ' + $url.Substring(0, [Math]::Min(200, $url.Length)))
  } catch {
    Write-Detail ('the upload to dpaste failed: ' + $_.Exception.Message)
  }

  # 2. paste.rs: plain body, but it refuses anything large, so the text is cut to fit
  try {
    $cut = $Text
    if ($cut.Length -gt 56000) { $cut = $cut.Substring(0, 56000) + [Environment]::NewLine + '... [the rest is in the session bundle on this machine]' }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($cut)
    $r2 = Invoke-WebRequest -Uri 'https://paste.rs/' -Method POST -Body $bytes -ContentType 'text/plain; charset=utf-8' -UseBasicParsing -TimeoutSec 25
    $url2 = ([string]$r2.Content).Trim()
    if ($url2 -match '^https?://[^\s]+$') { return (New-Object psobject -Property @{ Url = $url2; Service = 'paste.rs' }) }
    Write-Detail ('paste.rs answered with something that is not a link: ' + $url2.Substring(0, [Math]::Min(200, $url2.Length)))
  } catch {
    Write-Detail ('the upload to paste.rs failed: ' + $_.Exception.Message)
  }

  return $null
}

function New-EsroReportText {
  param([string]$HopLine = '', [string]$Zip = '')
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.AppendLine('EsroBot run report')
  [void]$sb.AppendLine('version ' + $script:BotVersion + ' at ' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))
  if ($script:AppVersion) { [void]$sb.AppendLine('exe ' + $script:AppVersion) }
  if ($HopLine) { [void]$sb.AppendLine(''); [void]$sb.AppendLine($HopLine) }
  [void]$sb.AppendLine('')
  [void]$sb.AppendLine('==== session log ====')
  try {
    if ($script:LogPath -and (Test-Path $script:LogPath)) { [void]$sb.AppendLine((Get-Content -Path $script:LogPath -Raw -ErrorAction Stop)) }
    else { [void]$sb.AppendLine('(no session log was written)') }
  } catch { [void]$sb.AppendLine('(the session log could not be read: ' + $_.Exception.Message + ')') }
  try {
    if ($script:SessionDir) {
      $frames = Join-Path $script:SessionDir 'gateway-frames.txt'
      if (Test-Path $frames) {
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('==== gateway frames ====')
        [void]$sb.AppendLine((Get-Content -Path $frames -Raw -ErrorAction Stop))
      }
    }
  } catch { [void]$sb.AppendLine('(the frame dump could not be read: ' + $_.Exception.Message + ')') }
  return $sb.ToString()
}
