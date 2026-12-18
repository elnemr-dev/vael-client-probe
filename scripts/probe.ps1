$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
function Step($n) { Write-Output ""; Write-Output ("===== " + $n + " =====") }
New-Item -ItemType Directory -Force C:\evidence | Out-Null
$docs = Join-Path $env:GITHUB_WORKSPACE 'docs'
New-Item -ItemType Directory -Force $docs | Out-Null
try { Start-Transcript -Path (Join-Path $docs 'transcript.txt') -Force | Out-Null } catch { }

Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public class W {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint flags);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint SendInput(uint n, INPUT[] i, int s);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L,T,R,B; }
  [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT { public int dx,dy; public uint mouseData,dwFlags,time; public IntPtr dwExtraInfo; }
  [StructLayout(LayoutKind.Sequential)] public struct KEYBDINPUT { public ushort wVk,wScan; public uint dwFlags,time; public IntPtr dwExtraInfo; }
  [StructLayout(LayoutKind.Explicit)] public struct INPUT { [FieldOffset(0)] public uint type; [FieldOffset(8)] public KEYBDINPUT ki; [FieldOffset(8)] public MOUSEINPUT mi; }
  public static void TypeText(string s) {
    foreach (char c in s) {
      INPUT[] a = new INPUT[2];
      a[0].type = 1; a[0].ki.wScan = (ushort)c; a[0].ki.dwFlags = 0x0004;
      a[1].type = 1; a[1].ki.wScan = (ushort)c; a[1].ki.dwFlags = 0x0004 | 0x0002;
      SendInput(2, a, Marshal.SizeOf(typeof(INPUT)));
    }
  }
  public static void Key(ushort vk) {
    INPUT[] a = new INPUT[2];
    a[0].type = 1; a[0].ki.wVk = vk;
    a[1].type = 1; a[1].ki.wVk = vk; a[1].ki.dwFlags = 0x0002;
    SendInput(2, a, Marshal.SizeOf(typeof(INPUT)));
  }
}
"@

function Get-ClientWindows($pidWanted) {
  $found = New-Object System.Collections.Generic.List[object]
  $cb = [W+EnumProc]{
    param($h,$l)
    $p = 0
    [W]::GetWindowThreadProcessId($h,[ref]$p) | Out-Null
    if ($pidWanted -eq 0 -or $p -eq $pidWanted) {
      $sb = New-Object System.Text.StringBuilder 512
      [W]::GetWindowText($h,$sb,512) | Out-Null
      $cn = New-Object System.Text.StringBuilder 256
      [W]::GetClassName($h,$cn,256) | Out-Null
      $r = New-Object W+RECT
      [W]::GetWindowRect($h,[ref]$r) | Out-Null
      $found.Add([pscustomobject]@{ H=$h; Pid=$p; Title=$sb.ToString(); Class=$cn.ToString(); W=($r.R-$r.L); Hh=($r.B-$r.T); Vis=[W]::IsWindowVisible($h) })
    }
    return $true
  }
  [W]::EnumWindows($cb,[IntPtr]::Zero) | Out-Null
  return $found
}

function Save-Shot($handle, $path) {
  $r = New-Object W+RECT
  [W]::GetWindowRect($handle,[ref]$r) | Out-Null
  $w = [Math]::Max($r.R-$r.L,1); $h = [Math]::Max($r.B-$r.T,1)
  $bmp = New-Object System.Drawing.Bitmap $w,$h
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $hdc = $g.GetHdc()
  [W]::PrintWindow($handle,$hdc,2) | Out-Null
  $g.ReleaseHdc($hdc)
  $g.Dispose()
  $bmp.Save($path,[System.Drawing.Imaging.ImageFormat]::Png)
  $bmp.Dispose()
  Write-Output ("saved " + $path + " " + $w + "x" + $h)
}

function Save-Desktop($path) {
  $bmp = New-Object System.Drawing.Bitmap 1280,720
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  try { $g.CopyFromScreen(0,0,0,0,(New-Object System.Drawing.Size 1280,720)) } catch { Write-Output ("desktop grab failed " + $_) }
  $g.Dispose(); $bmp.Save($path,[System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
  Write-Output ("desktop " + $path)
}

$root = 'D:\sro'
$client = Join-Path $root 'client'
$exePath = Join-Path $client 'sro_client.exe'

Step 'state'
Write-Output ("client present: " + (Test-Path $exePath))
Get-PSDrive -PSProvider FileSystem | Select-Object Name,Used,Free | Format-Table

if (-not (Test-Path $exePath)) {
  Step 'download'
  New-Item -ItemType Directory -Force $root | Out-Null
  New-Item -ItemType Directory -Force $client | Out-Null
  $rar = Join-Path $root 'client.rar'
  $want = 1757526111
  $got = 0
  for ($attempt = 1; $attempt -le 3; $attempt++) {
    if (Test-Path $rar) { Remove-Item $rar -Force -ErrorAction SilentlyContinue }
    $ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36'
    curl.exe -sS -L --retry 3 --retry-delay 2 --retry-all-errors -A $ua -e "https://files.fm/f/sqg7y9jsag5wqvcu" -o $rar "https://files.fm/down.php?i=sqg7y9jsag5wqvcu"
    $code = $LASTEXITCODE
    $got = 0
    if (Test-Path $rar) { $got = (Get-Item $rar).Length }
    Write-Output ("attempt " + $attempt + " curl exit=" + $code + " bytes=" + $got + " want=" + $want)
    if ($got -eq $want) { break }
    Start-Sleep -Seconds 5
  }
  if ($got -ne $want) { Write-Output ("DOWNLOAD INCOMPLETE " + $got + " of " + $want); exit 1 }
  Step 'extract'
  & 'C:\Program Files\7-Zip\7z.exe' x $rar ("-o" + $client) -y -bso0 -bsp0
  Write-Output ("7z exit=" + $LASTEXITCODE)
  Remove-Item $rar -Force -ErrorAction SilentlyContinue
}

Step 'tree'
try {
  Get-ChildItem -Path $client -Filter '*.pk2' -Recurse -ErrorAction SilentlyContinue | ForEach-Object { Write-Output ("PK2 " + $_.FullName + " " + $_.Length) }
  Get-ChildItem -Path $client -Filter 'sro_client.exe' -Recurse -ErrorAction SilentlyContinue | ForEach-Object { Write-Output ("EXE " + $_.FullName + " " + $_.Length) }
  Get-ChildItem $client -Directory -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
} catch { Write-Output ("ERR tree " + $_) }

Step 'runtimes'
try {
  Write-Output '--- choco vcredist-all'
  choco install vcredist-all -y --no-progress --limit-output 2>&1 | Select-Object -Last 25
  Write-Output ("choco vcredist exit=" + $LASTEXITCODE)
  Write-Output '--- choco directx'
  choco install directx -y --no-progress --limit-output 2>&1 | Select-Object -Last 15
  Write-Output ("choco directx exit=" + $LASTEXITCODE)
  Write-Output '--- vc runtime dlls present'
  Get-ChildItem C:\Windows\System32\msvcr*.dll, C:\Windows\SysWOW64\msvcr*.dll -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
  Get-ChildItem C:\Windows\System32\d3dx9*.dll, C:\Windows\SysWOW64\d3dx9*.dll -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
} catch { Write-Output ("ERR runtimes " + $_) }

Step 'compat'
try {
  $k = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers'
  New-Item -Path $k -Force | Out-Null
  Set-ItemProperty -Path $k -Name $exePath -Value '~ WIN7RTM'
  Get-ItemProperty -Path $k | Format-List
} catch { Write-Output ("ERR compat " + $_) }

Step 'registry'
try {
  New-Item -Path 'HKLM:\SOFTWARE\WOW6432Node\SilkroadOnline' -Force | Out-Null
  Set-ItemProperty -Path 'HKLM:\SOFTWARE\WOW6432Node\SilkroadOnline' -Name 'InstallPath' -Value $client
  New-Item -Path 'HKLM:\SOFTWARE\SilkroadOnline' -Force | Out-Null
  Set-ItemProperty -Path 'HKLM:\SOFTWARE\SilkroadOnline' -Name 'InstallPath' -Value $client
  Get-ItemProperty -Path 'HKLM:\SOFTWARE\WOW6432Node\SilkroadOnline' | Format-List
  Get-ItemProperty -Path 'HKLM:\SOFTWARE\SilkroadOnline' | Format-List
} catch { Write-Output ("ERR registry " + $_) }

Step 'launcher'
$launcher = Get-ChildItem -Path $client -Filter 'silkroad.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
if ($launcher) {
  Write-Output ("launcher: " + $launcher.FullName)
  $ldir = $launcher.DirectoryName
  Set-Location $ldir
  Write-Output '--- version-ish files'
  Get-ChildItem $ldir -Recurse -Include '*.ver','version*','*.ini','*.cfg','*.txt','*.xml' -ErrorAction SilentlyContinue | Select-Object FullName,Length,LastWriteTime | Format-Table -AutoSize
  Write-Output '--- urls / ips inside silkroad.exe'
  try {
    $bytes = [System.IO.File]::ReadAllBytes($launcher.FullName)
    $ascii = [System.Text.Encoding]::ASCII.GetString($bytes)
    [regex]::Matches($ascii, 'https?://[A-Za-z0-9\./:_-]{4,60}') | ForEach-Object { $_.Value } | Select-Object -Unique -First 15
    [regex]::Matches($ascii, '\b(?:\d{1,3}\.){3}\d{1,3}(?::\d{1,5})?\b') | ForEach-Object { $_.Value } | Select-Object -Unique -First 15
    [regex]::Matches($ascii, '[A-Za-z0-9_\-]*(?:patch|update|version)[A-Za-z0-9_\.\-]*') | ForEach-Object { $_.Value } | Select-Object -Unique -First 25
  } catch { Write-Output ("ERR strings " + $_) }
  try {
    $before = Get-Date
    $lp = Start-Process -FilePath $launcher.FullName -WorkingDirectory $ldir -PassThru
    Write-Output ("launcher pid=" + $lp.Id)
    for ($i = 1; $i -le 20; $i++) {
      Start-Sleep -Seconds 2
      if ($lp.HasExited) { Write-Output ("exited after " + ($i*2) + "s code=" + $lp.ExitCode); break }
      $c = Get-NetTCPConnection -OwningProcess $lp.Id -ErrorAction SilentlyContinue
      if ($c) { $c | Select-Object LocalPort,RemoteAddress,RemotePort,State | Format-Table -AutoSize | Out-String | Write-Output }
      $w = Get-ClientWindows $lp.Id
      if ($w) { $w | Where-Object { $_.Title } | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize | Out-String | Write-Output }
    }
    if (-not $lp.HasExited) { Write-Output 'launcher still alive at 40s' }
    Write-Output '--- files written in the last 2 minutes'
    Get-ChildItem $ldir -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt $before.AddMinutes(-1) } | Select-Object FullName,Length,LastWriteTime | Format-Table -AutoSize
    Write-Output '--- dns cache entries for game domains'
    try { Get-DnsClientCache -ErrorAction SilentlyContinue | Where-Object { $_.Entry -match 'vael|silk|patch|update' } | Select-Object Entry,Data | Format-Table -AutoSize } catch {}
    if (-not $lp.HasExited) { $lp.Kill() }
    Start-Sleep -Seconds 3
  } catch { Write-Output ("ERR launcher " + $_) }
} else { Write-Output 'no silkroad.exe found' }

Step 'procmon'
$pm = 'C:\procmon\Procmon64.exe'
try {
  New-Item -ItemType Directory -Force C:\procmon | Out-Null
  curl.exe -sS -L -o C:\procmon\pm.zip "https://download.sysinternals.com/files/ProcessMonitor.zip"
  Expand-Archive -Path C:\procmon\pm.zip -DestinationPath C:\procmon -Force
  Get-ChildItem C:\procmon | Select-Object Name,Length | Format-Table -AutoSize
} catch { Write-Output ("ERR procmon download " + $_) }

Step 'pe'
try {
  $b = [System.IO.File]::ReadAllBytes($exePath)
  $peOff = [BitConverter]::ToInt32($b, 0x3C)
  $chars = [BitConverter]::ToUInt16($b, $peOff + 0x16)
  Write-Output ("Characteristics=0x" + $chars.ToString("X4") + " LARGE_ADDRESS_AWARE=" + [bool]($chars -band 0x20))
  $magic = [BitConverter]::ToUInt16($b, $peOff + 0x18)
  Write-Output ("OptionalHeaderMagic=0x" + $magic.ToString("X4"))
} catch { Write-Output ("ERR pe " + $_) }

Step 'launch'
$exe = Get-ChildItem -Path $client -Filter 'sro_client.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
$proc = $null
if ($exe) {
  $workdir = $exe.DirectoryName
  Write-Output ("exe: " + $exe.FullName + " workdir: " + $workdir)
  try {
    Add-MpPreference -ExclusionPath $client -ErrorAction SilentlyContinue
    Get-Process -Name 'sro_client','silkroad','maxiguard' -ErrorAction SilentlyContinue | ForEach-Object { Write-Output ("killing leftover " + $_.ProcessName + " " + $_.Id); $_.Kill() }
    Start-Sleep -Seconds 3
    Set-Location $workdir
    if (Test-Path $pm) {
      Start-Process -FilePath $pm -ArgumentList '/AcceptEula','/Quiet','/Minimized','/BackingFile','C:\evidence\trace.pml' -PassThru | Out-Null
      Start-Sleep -Seconds 5
      Write-Output 'procmon started'
    }
    $proc = Start-Process -FilePath $exe.FullName -WorkingDirectory $workdir -ArgumentList '/18','0','0','0','0','0','0','0' -PassThru
    Write-Output ("pid=" + $proc.Id)
    Start-Sleep -Seconds 45
    Get-Process -Id $proc.Id | Select-Object Id,ProcessName,Responding,MainWindowTitle,WorkingSet64 | Format-Table -AutoSize
    Write-Output '--- procmon stop and export'
    try {
      if (Test-Path $pm) {
        Start-Process -FilePath $pm -ArgumentList '/Terminate' -PassThru | Out-Null
        Start-Sleep -Seconds 5
        Start-Process -FilePath $pm -ArgumentList '/OpenLog','C:\evidence\trace.pml','/SaveAs','C:\evidence\trace.csv' -PassThru | Out-Null
        Start-Sleep -Seconds 20
        Write-Output ("trace.csv size=" + (Get-Item C:\evidence\trace.csv -ErrorAction SilentlyContinue).Length)
        Write-Output '--- pk2 file events'
        Get-Content C:\evidence\trace.csv -ErrorAction SilentlyContinue | Select-String -Pattern 'Data.pk2|Map.pk2|Media.pk2' | Select-Object -First 12 | ForEach-Object { Write-Output $_.Line }
      }
    } catch { Write-Output ("ERR procmon export " + $_) }
    Write-Output '--- loaded modules'
    try {
      (Get-Process -Id $proc.Id).Modules | Where-Object { $_.ModuleName -match 'maxi|guard|d3d|msvcr|gfx|sro' } | Select-Object ModuleName,FileName | Format-Table -AutoSize
    } catch { Write-Output ("ERR modules " + $_) }
    Write-Output '--- guard files in client dir'
    Get-ChildItem $client -Filter '*guard*' -Recurse -ErrorAction SilentlyContinue | Select-Object FullName,Length
    Get-ChildItem $client -Filter '*.log' -Recurse -ErrorAction SilentlyContinue | Select-Object FullName,Length
  } catch { Write-Output ("ERR launch " + $_) }
} else { Write-Output 'no sro_client.exe after extract' }

$main = $null
if ($proc -and -not $proc.HasExited) {
  $wins = Get-ClientWindows $proc.Id
  Step 'client windows'
  $wins | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
  $main = ($wins | Where-Object { $_.W -gt 300 -and $_.Hh -gt 200 } | Select-Object -First 1)
  if (-not $main) { $main = ($wins | Where-Object { $_.Vis } | Select-Object -First 1) }
  if ($main) {
    Write-Output ("main window: " + $main.Title + " class=" + $main.Class + " " + $main.W + "x" + $main.Hh)
    Save-Shot $main.H (Join-Path $docs 'before.png')
  }
  Save-Desktop (Join-Path $docs 'before_screen.png')
}

$u = $env:VAEL_USER
$pw = $env:VAEL_PASS
if ($u -and $pw -and $main) {
  Step 'login input'
  [W]::ShowWindow($main.H, 9) | Out-Null
  [W]::SetForegroundWindow($main.H) | Out-Null
  Start-Sleep -Milliseconds 1000
  Write-Output ("foreground match: " + ([W]::GetForegroundWindow() -eq $main.H))
  [W]::TypeText($u)
  Start-Sleep -Milliseconds 500
  [W]::Key(0x09)
  Start-Sleep -Milliseconds 400
  [W]::TypeText($pw)
  Start-Sleep -Milliseconds 500
  [W]::Key(0x0D)
  Write-Output 'credentials submitted'
  Start-Sleep -Seconds 35
  if (-not $proc.HasExited) {
    Save-Shot $main.H (Join-Path $docs 'after.png')
    Save-Desktop (Join-Path $docs 'after_screen.png')
    Step 'post-login'
    Get-ClientWindows $proc.Id | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
    Get-NetTCPConnection -OwningProcess $proc.Id -ErrorAction SilentlyContinue | Select-Object LocalPort,RemoteAddress,RemotePort,State | Format-Table -AutoSize
    Get-Process -Id $proc.Id | Select-Object Id,Responding,MainWindowTitle | Format-Table -AutoSize
  } else {
    Write-Output ("client exited after login attempt, code=" + $proc.ExitCode)
  }
} else {
  Write-Output 'no credentials or no window, skipped login input'
}

Step 'sockets'
if ($proc -and -not $proc.HasExited) {
  Get-NetTCPConnection -OwningProcess $proc.Id -ErrorAction SilentlyContinue | Select-Object LocalPort,RemoteAddress,RemotePort,State | Format-Table -AutoSize
}

Step 'collect'
Get-ChildItem $docs | Select-Object Name,Length | Format-Table -AutoSize
Write-Output "===== done ====="
try { Stop-Transcript | Out-Null } catch { }
