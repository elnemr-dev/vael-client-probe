# esro-hosts.ps1 - pointing one hostname at this machine, and taking that back off again.
#
# The client asks for its gateway by name (esro2026.maxiguard.org on this server), and the
# name is what the DNS answer turns into an address. One line in the hosts file therefore
# moves the gateway hop onto this machine without touching the client, without a driver and
# without changing anything in the game folder - and it comes off by deleting that one line.
#
# Only that one name is touched, and only inside a block with markers around it, so the rest
# of the file is left exactly as it was. The file is backed up the first time and every edit
# is written to the log, including the exact lines added and removed.

$script:EsroHostsBegin = '# --- ESRO bot: gateway redirect, added by EsroBot. Delete this block to undo. ---'
$script:EsroHostsEnd = '# --- end ESRO bot ---'

function Get-EsroHostsPath {
  $root = $env:SystemRoot
  if (-not $root) { $root = 'C:\Windows' }
  return (Join-Path $root 'System32\drivers\etc\hosts')
}

function Get-EsroHostsLines {
  $path = Get-EsroHostsPath
  if (-not (Test-Path $path)) { return @() }
  return @(Get-Content -Path $path -ErrorAction SilentlyContinue)
}

function Get-EsroHostsState {
  $lines = Get-EsroHostsLines
  $inBlock = $false
  $inside = @()
  foreach ($line in $lines) {
    if ($line -eq $script:EsroHostsBegin) { $inBlock = $true; continue }
    if ($line -eq $script:EsroHostsEnd) { $inBlock = $false; continue }
    if ($inBlock) { $inside += $line }
  }
  if ($inside.Count -eq 0) { return 'absent' }
  return ('present: ' + ($inside -join ' | '))
}

function Remove-EsroHostsEntry {
  $path = Get-EsroHostsPath
  if (-not (Test-Path $path)) { return 'there is no hosts file to clean' }
  $lines = Get-EsroHostsLines
  if (-not ($lines -contains $script:EsroHostsBegin)) { return 'the hosts file holds no ESRO block, so nothing was removed' }
  $kept = @()
  $inBlock = $false
  $removed = @()
  foreach ($line in $lines) {
    if ($line -eq $script:EsroHostsBegin) { $inBlock = $true; continue }
    if ($line -eq $script:EsroHostsEnd) { $inBlock = $false; continue }
    if ($inBlock) { $removed += $line } else { $kept += $line }
  }
  try {
    Set-Content -Path $path -Value $kept -Encoding ASCII
  } catch {
    return ('the hosts file could not be written (' + $_.Exception.Message + '); the block is still there: ' + ($removed -join ' | '))
  }
  try { & ipconfig /flushdns 2>&1 | Out-Null } catch { }
  return ('removed from the hosts file: ' + ($removed -join ' | ') + '; the file is back to what it was and the DNS cache was flushed')
}

function Add-EsroHostsEntry {
  param([string]$HostName, [string]$Address = '127.0.0.1')
  $path = Get-EsroHostsPath
  if (-not (Test-Path $path)) { return ('there is no hosts file at ' + $path + ', so the redirect cannot be set up this way') }
  $lines = Get-EsroHostsLines
  $state = Get-EsroHostsState
  if ($state -like ('present: ' + $Address + ' ' + $HostName)) { return ('the hosts file already points ' + $HostName + ' at ' + $Address) }
  if ($state -ne 'absent') {
    $clean = Remove-EsroHostsEntry
    Write-Action 'hosts' ('an old block was removed first: ' + $clean)
    $lines = Get-EsroHostsLines
  }
  # one backup, kept beside the file, and never overwritten by a later run
  $backup = $path + '.esrobot-backup'
  if (-not (Test-Path $backup)) {
    try { Copy-Item $path $backup -Force; Write-Action 'hosts' ('the hosts file was backed up to ' + $backup) } catch { Write-Action 'hosts' ('the hosts file could not be backed up: ' + $_.Exception.Message) }
  }
  $new = @()
  $new += $lines
  $new += $script:EsroHostsBegin
  $new += ($Address + ' ' + $HostName)
  $new += $script:EsroHostsEnd
  try {
    Set-Content -Path $path -Value $new -Encoding ASCII
  } catch {
    return ('the hosts file could not be written (' + $_.Exception.Message + '); nothing was changed')
  }
  try { & ipconfig /flushdns 2>&1 | Out-Null } catch { }
  $script:HostsEdited = $true
  return ('the hosts file now sends ' + $HostName + ' to ' + $Address + '; one line was added between two marker lines, the rest of the file is untouched, and the original is at ' + $backup)
}
