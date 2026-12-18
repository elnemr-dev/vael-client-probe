$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
function Step($n) { Write-Output ""; Write-Output ("===== " + $n + " =====") }
New-Item -ItemType Directory -Force C:\evidence | Out-Null
$docs = Join-Path $env:GITHUB_WORKSPACE 'docs'
New-Item -ItemType Directory -Force $docs | Out-Null

$root = 'D:\sro'
$client = Join-Path $root 'client'
$exePath = Join-Path $client 'sro_client.exe'

Step 'state'
Write-Output ("client present: " + (Test-Path $exePath))
Get-PSDrive -PSProvider FileSystem | Select-Object Name,Used,Free | Format-Table

if (-not (Test-Path $exePath)) {
  Step 'download'
  try {
    New-Item -ItemType Directory -Force $root | Out-Null
    $rar = Join-Path $root 'client.rar'
    $ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36'
    curl.exe -L -A $ua -e "https://files.fm/f/sqg7y9jsag5wqvcu" -o $rar "https://files.fm/down.php?i=sqg7y9jsag5wqvcu"
    Write-Output ("curl exit=" + $LASTEXITCODE)
    Get-Item $rar | Select-Object Length | Format-List
    Step 'extract'
    New-Item -ItemType Directory -Force $client | Out-Null
    & 'C:\Program Files\7-Zip\7z.exe' x $rar ("-o" + $client) -y -bso0 -bsp0
    Write-Output ("7z exit=" + $LASTEXITCODE)
    Remove-Item $rar -Force -ErrorAction SilentlyContinue
    Get-ChildItem $client | Select-Object Name,Length | Sort-Object Length -Descending | Format-Table -AutoSize
  } catch { Write-Output ("ERR download/extract " + $_) }
} else {
  Write-Output 'client already present, skipping download'
}

if (-not (Test-Path $exePath)) { Write-Output 'NO CLIENT - stopping'; exit 0 }

Step 'launch'
$proc = $null
try {
  Add-MpPreference -ExclusionPath $client -ErrorAction SilentlyContinue
  Set-Location $client
  $proc = Start-Process -FilePath $exePath -WorkingDirectory $client -ArgumentList '/18','0','0','0','0','0','0','0' -PassThru
  Write-Output ("pid=" + $proc.Id)
  Start-Sleep -Seconds 35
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
  [DllImport("user32.dll")] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint flags);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr SetFocus(IntPtr h);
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
if ($proc) {
  $wins = Get-ClientWindows $proc.Id
  Step 'client windows'
  $wins | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
  $main = ($wins | Where-Object { $_.W -gt 200 -and $_.Hh -gt 200 } | Select-Object -First 1)
  if (-not $main) { $main = ($wins | Select-Object -First 1) }
  if ($main) {
    Write-Output ("main window: " + $main.Title + " class=" + $main.Class)
    Save-Shot $main.H (Join-Path $docs 'before.png')
  }
}

$u = $env:VAEL_USER
$p = $env:VAEL_PASS
if ($u -and $p -and $main) {
  Step 'login input'
  [W]::ShowWindow($main.H, 9) | Out-Null
  [W]::BringWindowToTop($main.H) | Out-Null
  [W]::SetForegroundWindow($main.H) | Out-Null
  Start-Sleep -Milliseconds 800
  Write-Output ("foreground match: " + ([W]::GetForegroundWindow() -eq $main.H))
  [W]::TypeText($u)
  Start-Sleep -Milliseconds 400
  [W]::Key(0x09)
  Start-Sleep -Milliseconds 300
  [W]::TypeText($p)
  Start-Sleep -Milliseconds 400
  [W]::Key(0x0D)
  Write-Output 'credentials submitted'
  Start-Sleep -Seconds 30
  if (-not $proc.HasExited) {
    Save-Shot $main.H (Join-Path $docs 'after.png')
    Step 'post-login windows'
    Get-ClientWindows $proc.Id | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
    Step 'post-login sockets'
    Get-NetTCPConnection -OwningProcess $proc.Id -ErrorAction SilentlyContinue | Select-Object LocalPort,RemoteAddress,RemotePort,State | Format-Table -AutoSize
    Get-Process -Id $proc.Id | Select-Object Id,Responding,MainWindowTitle | Format-Table -AutoSize
  } else {
    Write-Output ("client exited after login attempt, code=" + $proc.ExitCode)
  }
} else {
  Write-Output 'no credentials in env, skipped login input'
}

Step 'sockets'
if ($proc -and -not $proc.HasExited) {
  Get-NetTCPConnection -OwningProcess $proc.Id -ErrorAction SilentlyContinue | Select-Object LocalPort,RemoteAddress,RemotePort,State | Format-Table -AutoSize
}

Step 'collect'
Get-ChildItem C:\evidence -ErrorAction SilentlyContinue | Select-Object Name,Length | Format-Table -AutoSize
Copy-Item (Join-Path $docs 'before.png') C:\evidence\before.png -ErrorAction SilentlyContinue
Copy-Item (Join-Path $docs 'after.png') C:\evidence\after.png -ErrorAction SilentlyContinue
Get-ChildItem $docs | Select-Object Name,Length | Format-Table -AutoSize
Write-Output "===== done ====="
