$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
function Step($n) { Write-Output ""; Write-Output ("===== " + $n + " =====") }
New-Item -ItemType Directory -Force C:\evidence | Out-Null
$docs = Join-Path $env:GITHUB_WORKSPACE 'docs'
New-Item -ItemType Directory -Force $docs | Out-Null

$root = 'D:\sro'
$client = Join-Path $root 'client'

Step 'tree'
try {
  $exes = Get-ChildItem -Path $client -Filter 'sro_client.exe' -Recurse -ErrorAction SilentlyContinue
  foreach ($e in $exes) { Write-Output ("EXE " + $e.FullName + " " + $e.Length) }
  $pk2 = Get-ChildItem -Path $client -Filter '*.pk2' -Recurse -ErrorAction SilentlyContinue
  foreach ($p in $pk2) { Write-Output ("PK2 " + $p.FullName + " " + $p.Length) }
  Write-Output '--- top level dirs'
  Get-ChildItem $client -Directory | Select-Object -ExpandProperty Name
  Write-Output '--- top level files'
  Get-ChildItem $client -File | Select-Object Name,Length | Sort-Object Length -Descending | Format-Table -AutoSize
} catch { Write-Output ("ERR tree " + $_) }

$pk2dir = $null
$p = Get-ChildItem -Path $client -Filter 'Data.pk2' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
if ($p) { $pk2dir = $p.DirectoryName; Write-Output ("pk2 dir: " + $pk2dir) }
$exe = Get-ChildItem -Path $client -Filter 'sro_client.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
$workdir = $client
if ($pk2dir) { $workdir = $pk2dir } elseif ($exe) { $workdir = $exe.DirectoryName }
Write-Output ("workdir: " + $workdir)
if ($exe) { Write-Output ("exe: " + $exe.FullName) }

$root = 'D:\sro'
$client = Join-Path $root 'client'
$exePath = Join-Path $client 'sro_client.exe'

Step 'state'
Write-Output ("client present: " + (Test-Path $exePath))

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
    curl.exe -L --retry 3 --retry-delay 2 --retry-all-errors -A $ua -e "https://files.fm/f/sqg7y9jsag5wqvcu" -o $rar "https://files.fm/down.php?i=sqg7y9jsag5wqvcu"
    $code = $LASTEXITCODE
    $got = 0
    if (Test-Path $rar) { $got = (Get-Item $rar).Length }
    Write-Output ("attempt " + $attempt + " curl exit=" + $code + " bytes=" + $got + " want=" + $want)
    if ($got -eq $want) { break }
    Start-Sleep -Seconds 5
  }
  if ($got -ne $want) { Write-Output ("DOWNLOAD INCOMPLETE " + $got + " of " + $want); exit 1 }
  Step 'extract'
  New-Item -ItemType Directory -Force $client | Out-Null
  & 'C:\Program Files\7-Zip\7z.exe' x $rar ("-o" + $client) -y -bso0 -bsp0
  Write-Output ("7z exit=" + $LASTEXITCODE)
  Remove-Item $rar -Force -ErrorAction SilentlyContinue
}

Step 'launcher'
$launcher = Get-ChildItem -Path $client -Filter 'silkroad.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
if ($launcher) {
  Write-Output ("launcher: " + $launcher.FullName)
  $ldir = $launcher.DirectoryName
  Set-Location $ldir
  try {
    $lp = Start-Process -FilePath $launcher.FullName -WorkingDirectory $ldir -PassThru
    Write-Output ("launcher pid=" + $lp.Id)
    Start-Sleep -Seconds 40
    $lw = Get-ClientWindows $lp.Id
    Write-Output '--- launcher windows'
    $lw | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
    $lmain = ($lw | Where-Object { $_.W -gt 300 -and $_.Hh -gt 150 } | Select-Object -First 1)
    if ($lmain) { Save-Shot $lmain.H (Join-Path $docs 'launcher.png') }
    $bmpL = New-Object System.Drawing.Bitmap 1280,720
    $gL = [System.Drawing.Graphics]::FromImage($bmpL)
    try { $gL.CopyFromScreen(0,0,0,0,(New-Object System.Drawing.Size 1280,720)) } catch {}
    $gL.Dispose(); $bmpL.Save((Join-Path $docs 'launcher_screen.png'),[System.Drawing.Imaging.ImageFormat]::Png); $bmpL.Dispose()
    Write-Output ("launcher alive: " + (-not $lp.HasExited))
    if (-not $lp.HasExited) { $lp.Kill() }
    Start-Sleep -Seconds 3
  } catch { Write-Output ("ERR launcher " + $_) }
} else { Write-Output 'no silkroad.exe found' }

Step 'launch'
Get-Process -Name 'sro_client','silkroad' -ErrorAction SilentlyContinue | ForEach-Object { Write-Output ("killing stale " + $_.Id); $_.Kill() }
Start-Sleep -Seconds 3
$proc = $null
try {
  Add-MpPreference -ExclusionPath $client -ErrorAction SilentlyContinue
  Set-Location $workdir
  $proc = Start-Process -FilePath $exe.FullName -WorkingDirectory $workdir -ArgumentList '/18','0','0','0','0','0','0','0' -PassThru
  Write-Output ("pid=" + $proc.Id)
  Start-Sleep -Seconds 50
  Get-Process -Id $proc.Id | Select-Object Id,ProcessName,Responding,MainWindowTitle,WorkingSet64 | Format-Table -AutoSize
} catch { Write-Output ("ERR launch " + $_) }

Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public class W {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr p, EnumProc cb, IntPtr l);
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
    $bmp2 = New-Object System.Drawing.Bitmap 1280,720
    $g2 = [System.Drawing.Graphics]::FromImage($bmp2)
    try { $g2.CopyFromScreen(0,0,0,0,(New-Object System.Drawing.Size 1280,720)) } catch { Write-Output ("screen grab failed " + $_) }
    $g2.Dispose(); $bmp2.Save((Join-Path $docs 'before_screen.png'),[System.Drawing.Imaging.ImageFormat]::Png); $bmp2.Dispose()
  }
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
    $bmp3 = New-Object System.Drawing.Bitmap 1280,720
    $g3 = [System.Drawing.Graphics]::FromImage($bmp3)
    try { $g3.CopyFromScreen(0,0,0,0,(New-Object System.Drawing.Size 1280,720)) } catch {}
    $g3.Dispose(); $bmp3.Save((Join-Path $docs 'after_screen.png'),[System.Drawing.Imaging.ImageFormat]::Png); $bmp3.Dispose()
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
