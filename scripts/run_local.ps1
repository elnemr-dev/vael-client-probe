# run_local.ps1 - run the ESRO probe on a real Windows machine, without GitHub Actions.
#
#   powershell -ExecutionPolicy Bypass -File scripts\run_local.ps1 -ClientRoot "D:\esro\client"
#
# What it does:
#   - refuses to run unless the shell is elevated (DEP, HKLM registry and the runtime
#     install all need admin)
#   - reads ESRO_USER, ESRO_PASS and ESRO_PIN from local.env in the repository root
#   - points the probe at this machine's docs folder
#   - makes a copy of probe_esro.ps1 with the git push in Save-Evidence disabled, so the
#     run never tries to push anything anywhere, and runs that copy
#
# Nothing here talks to GitHub.

param(
  [string]$ClientRoot = '',
  [string]$EvidenceRoot = ''
)

$ErrorActionPreference = 'Continue'

$repo = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path $repo)) { Write-Output ("cannot find the repository root above " + $PSScriptRoot); exit 1 }
if (-not $EvidenceRoot) { $EvidenceRoot = Join-Path $repo 'docs' }
if (-not (Test-Path $EvidenceRoot)) { New-Item -ItemType Directory -Force $EvidenceRoot | Out-Null }

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  Write-Output 'This needs an elevated PowerShell: DEP, the HKLM registry key and the runtime install all require admin.'
  Write-Output 'Right-click PowerShell, Run as administrator, then run this again.'
  exit 1
}

$envFile = Join-Path $repo 'local.env'
if (-not (Test-Path $envFile)) {
  Write-Output ("Create " + $envFile + " with three lines:")
  Write-Output 'ESRO_USER=the account name'
  Write-Output 'ESRO_PASS=the password'
  Write-Output 'ESRO_PIN=the four digit PIN'
  exit 1
}
Get-Content $envFile | ForEach-Object {
  if ($_ -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$') {
    Set-Item -Path ("env:" + $matches[1]) -Value $matches[2].Trim()
  }
}
if (-not $env:ESRO_USER -or -not $env:ESRO_PASS) {
  Write-Output ('local.env did not give ESRO_USER and ESRO_PASS; read: ' + $envFile)
  exit 1
}
$env:MANUAL_LOGIN = '1'

$env:GITHUB_WORKSPACE = $repo
if ($ClientRoot) { $env:ESRO_CLIENT_ROOT = $ClientRoot }
Write-Output ("repository: " + $repo)
Write-Output ("evidence:   " + $EvidenceRoot)
if ($env:ESRO_CLIENT_ROOT) { Write-Output ("client:     " + $env:ESRO_CLIENT_ROOT) } else { Write-Output "client:     D:\esro\client (the default)" }

$src = Join-Path $PSScriptRoot 'probe_esro.ps1'
if (-not (Test-Path $src)) { Write-Output ("missing " + $src); exit 1 }
$text = Get-Content $src -Raw

$oldEvidence = 'function Save-Evidence([string]$stage) {'
$newEvidence = 'function Save-Evidence([string]$stage) { Write-Output ("evidence stage " + $stage + " (local run, nothing pushed)"); return'
if (-not $text.Contains($oldEvidence)) {
  Write-Output 'Save-Evidence in probe_esro.ps1 no longer matches what this wrapper expects; not running rather than pushing to a remote by accident.'
  exit 1
}
$text = $text.Replace($oldEvidence, $newEvidence)

$oldClient = '$client = Join-Path $root ''client'''
$newClient = '$client = if ($env:ESRO_CLIENT_ROOT) { $env:ESRO_CLIENT_ROOT } else { Join-Path $root ''client'' }'
if (-not $text.Contains($oldClient)) {
  Write-Output 'the client-root line in probe_esro.ps1 no longer matches what this wrapper expects; not running.'
  exit 1
}
$text = $text.Replace($oldClient, $newClient)

$local = Join-Path $env:TEMP 'probe_esro_local.ps1'
Set-Content -Path $local -Value $text -Encoding UTF8
Write-Output ("running " + $local)

& pwsh -NoProfile -ExecutionPolicy Bypass -File $local
Write-Output ("probe finished, exit code " + $LASTEXITCODE)
Write-Output ("evidence is in " + $EvidenceRoot)
