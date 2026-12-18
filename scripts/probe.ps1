$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
function Step($n) { Write-Output ""; Write-Output ("===== " + $n + " =====") }
New-Item -ItemType Directory -Force C:\evidence | Out-Null

Step 'os'
try {
  (Get-CimInstance Win32_OperatingSystem).Caption
  (Get-CimInstance Win32_OperatingSystem).Version
  Get-CimInstance Win32_ComputerSystem | Select-Object NumberOfLogicalProcessors,TotalPhysicalMemory | Format-List
  Get-CimInstance Win32_VideoController | Select-Object Name,DriverVersion | Format-List
  Get-PSDrive -PSProvider FileSystem | Select-Object Name,Used,Free | Format-Table
  Write-Output "--- d3d dlls"
  Get-ChildItem C:\Windows\System32\d3d*.dll -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
  Write-Output "--- d3dx9 dlls"
  Get-ChildItem C:\Windows\System32\d3dx9*.dll -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
  Write-Output ("whoami=" + (whoami))
  Write-Output ("session=" + (Get-Process -Id $PID).SessionId)
} catch { Write-Output ("ERR os " + $_) }

$drive = (Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Free -gt 0 } | Sort-Object Free -Descending | Select-Object -First 1).Name
$root = $drive + ':\sro'
New-Item -ItemType Directory -Force $root | Out-Null
Write-Output ("root=" + $root)

Step 'download'
$rar = Join-Path $root 'client.rar'
try {
  $ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36'
  curl.exe -L -A $ua -e "https://files.fm/f/sqg7y9jsag5wqvcu" -o $rar "https://files.fm/down.php?i=sqg7y9jsag5wqvcu"
  Write-Output ("curl exit=" + $LASTEXITCODE)
  Get-Item $rar | Select-Object FullName,Length | Format-List
} catch { Write-Output ("ERR download " + $_) }

Step 'extract'
$client = Join-Path $root 'client'
try {
  New-Item -ItemType Directory -Force $client | Out-Null
  & 'C:\Program Files\7-Zip\7z.exe' x $rar ("-o" + $client) -y -bso0 -bsp0
  Write-Output ("7z exit=" + $LASTEXITCODE)
  Write-Output "--- top level"
  Get-ChildItem $client | Select-Object Name,Length | Sort-Object Length -Descending | Format-Table -AutoSize
  Write-Output "--- key files"
  foreach ($f in @('sro_client.exe','silkroad.exe','MaxiGuard.dll')) {
    $p = Get-ChildItem -Path $client -Filter $f -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($p) { Write-Output ($f + " -> " + $p.FullName + " " + $p.Length) } else { Write-Output ($f + " MISSING") }
  }
  Write-Output "--- shipped d3d dlls"
  Get-ChildItem $client -Filter 'd3d*.dll' -Recurse -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
  Get-PSDrive -PSProvider FileSystem | Select-Object Name,Used,Free | Format-Table
} catch { Write-Output ("ERR extract " + $_) }

Step 'launch'
try {
  Add-MpPreference -ExclusionPath $client -ErrorAction SilentlyContinue
  $exe = Get-ChildItem -Path $client -Filter 'sro_client.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $exe) { Write-Output 'no sro_client.exe to launch' }
  else {
    $dir = $exe.DirectoryName
    Write-Output ("exe=" + $exe.FullName)
    Set-Location $dir
    $p = Start-Process -FilePath $exe.FullName -WorkingDirectory $dir -ArgumentList '/18','0','0','0','0','0','0','0' -PassThru
    Write-Output ("pid=" + $p.Id)
    Start-Sleep -Seconds 40
    Write-Output "--- processes"
    Get-Process | Where-Object { $_.ProcessName -match 'sro|silk|guard|maxi' } | Select-Object Id,ProcessName,Responding,MainWindowTitle,WorkingSet64 | Format-Table -AutoSize
    if ($p.HasExited) { Write-Output ("exited code=" + $p.ExitCode) } else { Write-Output 'still running' }
    Write-Output "--- tcp to gateway"
    Get-NetTCPConnection -ErrorAction SilentlyContinue | Where-Object { $_.RemotePort -eq 12191 -or $_.RemoteAddress -eq '51.77.190.98' } | Select-Object LocalPort,RemoteAddress,RemotePort,State,OwningProcess | Format-Table -AutoSize
    Write-Output "--- client pids and their sockets"
    $cpids = (Get-Process | Where-Object { $_.ProcessName -match 'sro|silk' }).Id
    foreach ($x in $cpids) { Get-NetTCPConnection -OwningProcess $x -ErrorAction SilentlyContinue | Select-Object LocalPort,RemoteAddress,RemotePort,State | Format-Table -AutoSize }
  }
} catch { Write-Output ("ERR launch " + $_) }

Step 'evidence'
try {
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
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L,T,R,B; }
}
"@
  $lines = New-Object System.Collections.Generic.List[string]
  $handles = New-Object System.Collections.Generic.List[IntPtr]
  $cb = [W+EnumProc]{
    param($h,$l)
    $sb = New-Object System.Text.StringBuilder 512
    [W]::GetWindowText($h,$sb,512) | Out-Null
    $cn = New-Object System.Text.StringBuilder 256
    [W]::GetClassName($h,$cn,256) | Out-Null
    $t = $sb.ToString()
    if ($t.Length -gt 0) {
      $r = New-Object W+RECT
      [W]::GetWindowRect($h,[ref]$r) | Out-Null
      $lines.Add(($t + "|" + $cn.ToString() + "|" + ($r.R-$r.L) + "x" + ($r.B-$r.T) + "|vis=" + [W]::IsWindowVisible($h)))
      if ($t -match 'Silk|SRO|Vael|Guard|Maxi|Error') { $handles.Add($h) }
    }
    return $true
  }
  [W]::EnumWindows($cb,[IntPtr]::Zero) | Out-Null
  $lines | Out-File -Encoding utf8 C:\evidence\windows.txt
  Write-Output ("windows=" + $lines.Count)
  $lines | Select-Object -First 40
  $i = 0
  foreach ($h in $handles) {
    $r = New-Object W+RECT
    [W]::GetWindowRect($h,[ref]$r) | Out-Null
    $w = [Math]::Max($r.R-$r.L,1); $ht = [Math]::Max($r.B-$r.T,1)
    $bmp = New-Object System.Drawing.Bitmap $w,$ht
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $hdc = $g.GetHdc()
    [W]::PrintWindow($h,$hdc,2) | Out-Null
    $g.ReleaseHdc($hdc)
    $g.Dispose()
    $bmp.Save(("C:\evidence\window" + $i + ".png"),[System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    $i++
  }
  Write-Output ("captured=" + $i)
  $bmp2 = New-Object System.Drawing.Bitmap 1280,720
  $g2 = [System.Drawing.Graphics]::FromImage($bmp2)
  try { $g2.CopyFromScreen(0,0,0,0,(New-Object System.Drawing.Size 1280,720)) } catch { Write-Output ("screen grab failed " + $_) }
  $g2.Dispose()
  $bmp2.Save('C:\evidence\screen.png',[System.Drawing.Imaging.ImageFormat]::Png)
  $bmp2.Dispose()
  Get-ChildItem C:\evidence | Select-Object Name,Length | Format-Table -AutoSize
} catch { Write-Output ("ERR evidence " + $_) }

Step 'client logs'
try {
  Get-ChildItem $client -Filter '*.log' -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
    Write-Output ("LOG " + $_.FullName)
    Get-Content $_.FullName -Tail 30
  }
  Get-ChildItem $client -Filter '*.dmp' -Recurse -ErrorAction SilentlyContinue | Select-Object FullName,Length
} catch { Write-Output ("ERR logs " + $_) }

Write-Output ""
Write-Output "===== done ====="
