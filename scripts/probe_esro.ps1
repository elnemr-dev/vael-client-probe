# ESRO probe: launcher-start path, PIN entry, character creation
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
function Step($n) { Write-Output ""; Write-Output ("===== " + $n + " =====") }
New-Item -ItemType Directory -Force C:\evidence | Out-Null
$docs = Join-Path $env:GITHUB_WORKSPACE 'docs'
New-Item -ItemType Directory -Force $docs | Out-Null
try { Start-Transcript -Path (Join-Path $docs 'transcript.txt') -Force | Out-Null } catch { }

# TEMPORARY raw socket probe v3, remove after reading the result
& (Join-Path $PSScriptRoot 'pktmon_format_probe.ps1')
exit 0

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
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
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
  public static void KeyDown(ushort vk) {
    INPUT[] a = new INPUT[1];
    a[0].type = 1; a[0].ki.wVk = vk;
    SendInput(1, a, Marshal.SizeOf(typeof(INPUT)));
  }
  public static void KeyUp(ushort vk) {
    INPUT[] a = new INPUT[1];
    a[0].type = 1; a[0].ki.wVk = vk; a[0].ki.dwFlags = 0x0002;
    SendInput(1, a, Marshal.SizeOf(typeof(INPUT)));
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

function Save-Evidence([string]$stage) {
  try {
    $repo = $env:GITHUB_WORKSPACE
    git -C $repo add -A docs 2>&1 | Out-Null
    git -C $repo -c user.email=actions@github.com -c user.name=probe commit -m ("stage " + $stage) 2>&1 | Select-Object -Last 2 | ForEach-Object { Write-Output $_ }
    for ($i = 1; $i -le 6; $i++) {
      git -C $repo rebase --abort 2>&1 | Out-Null
      git -C $repo checkout -- . 2>&1 | Out-Null
      git -C $repo pull --rebase --autostash origin main 2>&1 | Select-Object -Last 1 | ForEach-Object { Write-Output $_ }
      git -C $repo push 2>&1 | Select-Object -Last 1 | ForEach-Object { Write-Output $_ }
      if ($LASTEXITCODE -eq 0) { Write-Output ("evidence pushed: " + $stage); return }
      git -C $repo rebase --abort 2>&1 | Out-Null
      Write-Output ("evidence push attempt " + $i + " failed: " + $stage)
      Start-Sleep -Seconds 8
    }
    Write-Output ("evidence push failed after 3 tries: " + $stage)
  } catch { Write-Output ("ERR evidence " + $stage + " " + $_) }
}

function Click-Rel($rr,[int]$x,[int]$y,[int]$settleMs=500) {
  [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + $x), ([int]$rr.T + $y))
  Start-Sleep -Milliseconds $settleMs
  [Native.Mouse]::mouse_event(0x0002,0,0,0,0)
  Start-Sleep -Milliseconds 180
  [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
}

function Dump-Packets([string]$name, [double]$t0, [double]$t1, [int]$maxLines = 6000, [string]$pcapPath = 'C:\evidence\login.pcap', [switch]$flags) {
  try {
    $pcap = $pcapPath
    if (-not (Test-Path $pcap)) { Write-Output ("no pcap for " + $name); return }
    $out = Join-Path $docs ("packets_" + $name + ".txt")
    $exe = $null
    $c1 = Get-Command python -ErrorAction SilentlyContinue
    if ($c1) { $exe = $c1.Source }
    if (-not $exe) { $c2 = Get-Command py -ErrorAction SilentlyContinue; if ($c2) { $exe = $c2.Source } }
    if (-not $exe) { Write-Output 'python not found on the runner'; return }
    $script = Join-Path $env:GITHUB_WORKSPACE 'scripts\parse_pcap.py'
    if (-not (Test-Path $script)) { Write-Output ('parser missing: ' + $script); return }
    $extra = @()
    if ($flags) { $extra += '--flags' }
    & $exe $script $pcap $out --from "$t0" --to "$t1" --ports 18017 --max $maxLines @extra 2>&1 | ForEach-Object { Write-Output $_ }
    if (Test-Path $out) { Write-Output ("packets written: " + $out) } else { Write-Output ("packets missing: " + $name) }
  } catch { Write-Output ("ERR packets " + $name + " " + $_) }
}

function Test-Alive($procId) {
  try {
    $c = Get-NetTCPConnection -OwningProcess $procId -ErrorAction SilentlyContinue | Where-Object { $_.State -eq 'Established' -and $_.RemotePort -eq 18017 }
    return (@($c).Count -gt 0)
  } catch { return $false }
}

function Get-Sock($procId) {
  try {
    $c = Get-NetTCPConnection -OwningProcess $procId -ErrorAction SilentlyContinue | Where-Object { $_.RemotePort -gt 0 -and $_.RemotePort -ne 443 }
    if (-not $c) { return 'none' }
    return ((@($c) | ForEach-Object { "" + $_.RemoteAddress + ":" + $_.RemotePort + "=" + $_.State }) -join ',')
  } catch { return 'err' }
}

function Get-Guard($procId) {
  Write-Output '--- guard and host diagnostics'
  try {
    Get-Process -Id $procId -Module -ErrorAction SilentlyContinue | Where-Object { $_.ModuleName -match 'maxi|guard|vortex|replacer|srwb|protect' } | Select-Object ModuleName,FileName | Format-Table -AutoSize
  } catch { Write-Output ('ERR modules ' + $_) }
  try {
    Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match 'maxi|guard|protect|vortex|replacer' } | Select-Object Id,ProcessName,Path | Format-Table -AutoSize
  } catch { Write-Output ('ERR guard procs ' + $_) }
  try {
    Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'maxi|guard|protect' -or $_.DisplayName -match 'maxi|guard|protect' } | Select-Object Name,Status,StartType | Format-Table -AutoSize
  } catch { Write-Output ('ERR guard services ' + $_) }
  try {
    Get-CimInstance Win32_ComputerSystem | Select-Object Manufacturer,Model,HypervisorPresent | Format-List
    Get-CimInstance Win32_Processor | Select-Object Name,VirtualizationFirmwareEnabled,SecondLevelAddressTranslationExtensions | Format-List
  } catch { Write-Output ('ERR host ' + $_) }
  try {
    Get-ChildItem $client -Recurse -Include '*maxi*','*guard*' -File -ErrorAction SilentlyContinue | Select-Object -First 10 FullName,Length | Format-Table -AutoSize
  } catch { }
  try {
    foreach ($d in @($env:TEMP, $env:APPDATA, 'C:\ProgramData', 'C:\Windows\Temp')) {
      if (Test-Path $d) {
        Get-ChildItem $d -Recurse -Depth 2 -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'maxi|guard' } | Select-Object -First 8 FullName,Length,LastWriteTime | Format-Table -AutoSize
      }
    }
  } catch { Write-Output ('ERR guard files ' + $_) }
  try {
    $cut = (Get-Date).AddMinutes(-25)
    foreach ($d in @($env:TEMP, 'C:\ProgramData', 'C:\Windows\Temp')) {
      if (Test-Path $d) {
        Get-ChildItem $d -Filter '*.log' -Recurse -Depth 2 -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt $cut } | Select-Object -First 5 | ForEach-Object {
          Write-Output ('== log ' + $_.FullName)
          Get-Content $_.FullName -Tail 12 -ErrorAction SilentlyContinue
        }
      }
    }
  } catch { Write-Output ('ERR guard logs ' + $_) }
}

function Dump-Flows([string]$name, [string]$pcapPath) {
  try {
    if (-not (Test-Path $pcapPath)) { Write-Output ('no pcap for flows ' + $name); return }
    $exe = $null
    $c1 = Get-Command python -ErrorAction SilentlyContinue
    if ($c1) { $exe = $c1.Source }
    if (-not $exe) { $c2 = Get-Command py -ErrorAction SilentlyContinue; if ($c2) { $exe = $c2.Source } }
    if (-not $exe) { Write-Output 'python not found for flows'; return }
    $out = Join-Path $docs ('flows_' + $name + '.txt')
    & $exe (Join-Path $env:GITHUB_WORKSPACE 'scripts\parse_pcap.py') $pcapPath $out --flows-only 2>&1 | ForEach-Object { Write-Output $_ }
    Write-Output ('flows written: ' + $out)
  } catch { Write-Output ('ERR flows ' + $name + ' ' + $_) }
}

function Test-Dialog($handle) {
  try {
    $r = New-Object W+RECT
    [W]::GetWindowRect($handle,[ref]$r) | Out-Null
    $w = [Math]::Max($r.R-$r.L,1); $h = [Math]::Max($r.B-$r.T,1)
    $bmp = New-Object System.Drawing.Bitmap $w,$h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $hdc = $g.GetHdc()
    [W]::PrintWindow($handle,$hdc,2) | Out-Null
    $g.ReleaseHdc($hdc); $g.Dispose()
    $px = $bmp.GetPixel(405,365)
    $bmp.Dispose()
    return ($px.R -gt 200 -and $px.G -gt 190 -and $px.B -gt 140)
  } catch { return $false }
}

function Now-Epoch { return [double]([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() / 1000.0) }

function Measure-SliderRow($handle, [int]$rowY, [int]$xFrom, [int]$xTo) {
  try {
    $r = New-Object W+RECT
    [W]::GetWindowRect($handle,[ref]$r) | Out-Null
    $w = [Math]::Max($r.R-$r.L,1); $h = [Math]::Max($r.B-$r.T,1)
    $bmp = New-Object System.Drawing.Bitmap $w,$h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $hdc = $g.GetHdc()
    [W]::PrintWindow($handle,$hdc,2) | Out-Null
    $g.ReleaseHdc($hdc)
    $g.Dispose()
    $xs = New-Object System.Collections.ArrayList
    if ($rowY -lt $h) {
      for ($x = $xFrom; $x -lt [Math]::Min($xTo, $w); $x++) {
        $c = $bmp.GetPixel($x, $rowY)
        if ($c.R -gt 150 -and $c.G -gt 130 -and $c.B -lt 180) { [void]$xs.Add($x) }
      }
    }
    $bmp.Dispose()
    if ($xs.Count -lt 10) { return ('row=' + $rowY + ' no-track bright=' + $xs.Count) }
    $start = $xs[0]; $end = $xs[$xs.Count - 1]
    $gapStart = -1; $gapEnd = -1; $best = 0
    for ($i = 1; $i -lt $xs.Count; $i++) {
      $d = $xs[$i] - $xs[$i-1]
      if ($d -gt $best -and $d -ge 5) { $best = $d; $gapStart = $xs[$i-1]; $gapEnd = $xs[$i] }
    }
    if ($best -eq 0) { return ('row=' + $rowY + ' start=' + $start + ' end=' + $end + ' no-handle-gap') }
    $handleX = [int](($gapStart + $gapEnd) / 2)
    $pct = [Math]::Round((($handleX - $start) / [double]($end - $start)) * 100, 1)
    return ('row=' + $rowY + ' start=' + $start + ' end=' + $end + ' handle=' + $handleX + ' pct=' + $pct + ' gap=' + $gapStart + '-' + $gapEnd)
  } catch { return ('row=' + $rowY + ' ERR ' + $_) }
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

function Get-ShotSig($handle) {
  $r = New-Object W+RECT
  [W]::GetWindowRect($handle,[ref]$r) | Out-Null
  $w = [Math]::Max($r.R-$r.L,1); $h = [Math]::Max($r.B-$r.T,1)
  $bmp = New-Object System.Drawing.Bitmap $w,$h
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $hdc = $g.GetHdc()
  [W]::PrintWindow($handle,$hdc,2) | Out-Null
  $g.ReleaseHdc($hdc); $g.Dispose()
  $sum = [int64]0
  $sx = [Math]::Max([int]($w/64),1); $sy = [Math]::Max([int]($h/64),1)
  for ($y=0; $y -lt $h; $y += $sy) { for ($x=0; $x -lt $w; $x += $sx) { $px = $bmp.GetPixel($x,$y); $sum += ($px.R + 2*$px.G + 3*$px.B) } }
  $bmp.Dispose()
  return $sum
}

function Get-RegionSig($handle,$rx,$ry,$rw,$rh) {
  $r = New-Object W+RECT
  [W]::GetWindowRect($handle,[ref]$r) | Out-Null
  $w = [Math]::Max($r.R-$r.L,1); $h = [Math]::Max($r.B-$r.T,1)
  $bmp = New-Object System.Drawing.Bitmap $w,$h
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $hdc = $g.GetHdc()
  [W]::PrintWindow($handle,$hdc,2) | Out-Null
  $g.ReleaseHdc($hdc); $g.Dispose()
  $sum = [int64]0
  $x2 = [Math]::Min($rx+$rw,$w-1); $y2 = [Math]::Min($ry+$rh,$h-1)
  for ($y=$ry; $y -lt $y2; $y += 2) { for ($x=$rx; $x -lt $x2; $x += 2) { $px = $bmp.GetPixel($x,$y); $sum += ($px.R + 2*$px.G + 3*$px.B) } }
  $bmp.Dispose()
  return $sum
}

function Save-Desktop($path) {
  $bmp = New-Object System.Drawing.Bitmap 1280,720
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  try { $g.CopyFromScreen(0,0,0,0,(New-Object System.Drawing.Size 1280,720)) } catch { }
  $g.Dispose(); $bmp.Save($path,[System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
}

$root = 'D:\esro'
$client = Join-Path $root 'client'
$exePath = Join-Path $client 'SRO_Client_VTX.exe'

Step 'state'
$pre = Get-ChildItem -Path $client -Recurse -Filter 'Data.pk2' -ErrorAction SilentlyContinue | Select-Object -First 1
if ($pre -and $pre.DirectoryName -ne $client) {
  Write-Output ("resolved client root from cache: " + $pre.DirectoryName)
  $client = $pre.DirectoryName
  $exePath = Join-Path $client 'SRO_Client_VTX.exe'
}
Write-Output ("client present: " + (Test-Path $exePath))

if (-not (Test-Path $exePath)) {
  Step 'download'
  New-Item -ItemType Directory -Force $root | Out-Null
  New-Item -ItemType Directory -Force $client | Out-Null
  $rar = Join-Path $root 'client.rar'
  $url = 'https://drive.usercontent.google.com/download?id=1hFX17AII5RwE6RIm-w74L9GuSMYAwCKS&export=download&confirm=t'
  $ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'
  $got = 0
  for ($attempt = 1; $attempt -le 3; $attempt++) {
    Remove-Item $rar -Force -ErrorAction SilentlyContinue
    $code = (curl.exe -sS -L --retry 3 --retry-delay 2 --retry-all-errors -A $ua -o $rar -w '%{http_code}' $url)
    $got = 0
    if (Test-Path $rar) { $got = (Get-Item $rar).Length }
    Write-Output ("attempt " + $attempt + " http=" + $code + " bytes=" + $got)
    if ($got -ge 100000000) { break }
    if (Test-Path $rar) {
      $head = Get-Content $rar -TotalCount 1 -ErrorAction SilentlyContinue
      Write-Output ("first line of response: " + $head)
    }
    Start-Sleep -Seconds 15
  }
  $expected = 2520682466
  if ($got -ne $expected) { Write-Output ("SIZE CHECK: expected " + $expected + " got " + $got) } else { Write-Output "SIZE CHECK: matches advertised size" }
  if ($got -lt 100000000) { Write-Output "DOWNLOAD TOO SMALL after retries"; exit 1 }
  & 'C:\Program Files\7-Zip\7z.exe' x $rar ("-o" + $client) -y -bso0 -bsp0
  Write-Output ("7z exit=" + $LASTEXITCODE)
  $found = Get-ChildItem -Path $client -Recurse -Filter 'Data.pk2' -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($found -and $found.DirectoryName -ne $client) {
    Write-Output ("resolved client root after extraction: " + $found.DirectoryName)
    $client = $found.DirectoryName
    $exePath = Join-Path $client 'SRO_Client_VTX.exe'
  } else { Write-Output "client files found directly in " + $client }
  Write-Output ("RESOLVED client root=" + $client + " exe=" + $exePath + " present=" + (Test-Path $exePath))
  Remove-Item $rar -Force -ErrorAction SilentlyContinue
}

Step 'protector strings'
try {
  $txt = Get-ChildItem -Path $client -Recurse -Include '*.txt','*.dat','*.xml' -File -ErrorAction SilentlyContinue | Where-Object { $_.Length -lt 20000000 }
  Write-Output ("text files scanned: " + @($txt).Count)
  $hits = $txt | Select-String -Pattern 'Protector' -SimpleMatch -ErrorAction SilentlyContinue | Select-Object -First 40
  foreach ($h in $hits) { Write-Output ("HIT " + $h.Path + " : " + $h.Line.Trim()) }
  if (-not $hits) { Write-Output 'no Protector text in txt/dat/xml files' }
} catch { Write-Output ("ERR protector strings " + $_) }

Step 'inventory'
$expect = @('sro_client.exe','silkroad.exe','replacer.exe','MaxiGuard.dll','GFXFileManager.dll','srwb.dll','WebView2Loader.dll','d3dx9_43.dll','d3dx9.dll')
foreach ($e in $expect) {
  $p = Join-Path $client $e
  if (Test-Path $p) { Write-Output ("PRESENT " + $e + " " + (Get-Item $p).Length) } else { Write-Output ("MISSING " + $e) }
}
Write-Output '--- top level files'
Get-ChildItem $client -File -ErrorAction SilentlyContinue | Select-Object Name,Length | Sort-Object Name | Format-Table -AutoSize
Write-Output '--- first 30 entries, two levels'
Get-ChildItem $client -Recurse -Depth 1 -ErrorAction SilentlyContinue | Select-Object -First 30 FullName,Length | Format-Table -AutoSize

Step 'runtimes'
if (-not (Test-Path 'C:\Windows\SysWOW64\msvcr100.dll')) {
  choco install vcredist-all -y --no-progress --limit-output 2>&1 | Select-Object -Last 5
  choco install directx -y --no-progress --limit-output 2>&1 | Select-Object -Last 5
} else { Write-Output 'msvcr100 already present, skipping choco' }

Step 'dep'
try {
  bcdedit /enum '{current}' | Select-String 'nx'
  foreach ($n in @('sro_client.exe','silkroad.exe','replacer.exe')) {
    Set-ProcessMitigation -Name $n -Disable Dep -ErrorAction SilentlyContinue
    $m = Get-ProcessMitigation -Name $n -ErrorAction SilentlyContinue
    if ($m) { Write-Output ($n + " DEP.Enable=" + $m.Dep.Enable) } else { Write-Output ($n + " no mitigation entry") }
  }
} catch { Write-Output ("ERR dep " + $_) }

Step 'registry'
try {
  New-Item -Path 'HKLM:\SOFTWARE\WOW6432Node\SilkroadOnline' -Force | Out-Null
  Set-ItemProperty -Path 'HKLM:\SOFTWARE\WOW6432Node\SilkroadOnline' -Name 'InstallPath' -Value $client
  New-Item -Path 'HKLM:\SOFTWARE\SilkroadOnline' -Force | Out-Null
  Set-ItemProperty -Path 'HKLM:\SOFTWARE\SilkroadOnline' -Name 'InstallPath' -Value $client
  Write-Output 'registry set'
} catch { Write-Output ("ERR registry " + $_) }

Step 'compat'
try {
  $k = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers'
  New-Item -Path $k -Force | Out-Null
  Set-ItemProperty -Path $k -Name $exePath -Value '~ WIN7RTM'
  Write-Output 'compat set'
} catch { Write-Output ("ERR compat " + $_) }

Step 'prestart'
foreach ($pn in @('SRO_Client_VTX','Silkroad','MacroAutoLogin','replacer')) {
  Get-Process -Name $pn -ErrorAction SilentlyContinue | ForEach-Object {
    Write-Output ("killing " + $_.ProcessName + " pid=" + $_.Id)
    try { $_.Kill() } catch { }
  }
}
Start-Sleep -Seconds 3
$left = Get-Process -Name 'SRO_Client_VTX','Silkroad','MacroAutoLogin' -ErrorAction SilentlyContinue
if ($left) {
  Write-Output 'PRESTART FAILED: game processes still alive'
  $left | Select-Object Id,ProcessName | Format-Table -AutoSize
  try { Stop-Transcript | Out-Null } catch { }
  exit 1
}
$conn = Get-NetTCPConnection -RemotePort 13006 -State Established -ErrorAction SilentlyContinue
if ($conn) {
  Write-Output 'PRESTART FAILED: gateway connection still held'
  $conn | Select-Object RemoteAddress,RemotePort,State | Format-Table -AutoSize
  try { Stop-Transcript | Out-Null } catch { }
  exit 1
}
Write-Output 'prestart check ok: no game processes, gateway port free'

Step 'strings'
Write-Output '--- exe files in client root'
Get-ChildItem $client -Filter *.exe -ErrorAction SilentlyContinue | Select-Object Name,Length | Format-Table -AutoSize
foreach ($f in @('Silkroad.exe','Vortex.dll','SRO_Client_VTX.exe')) {
  $fp = Join-Path $client $f
  if (Test-Path $fp) {
    $bytes = [System.IO.File]::ReadAllBytes($fp)
    $txt = [System.Text.Encoding]::ASCII.GetString($bytes)
    $ms = [regex]::Matches($txt, '[\x20-\x7E]{5,}') | ForEach-Object { $_.Value }
    $hits = $ms | Where-Object { $_ -match 'SRO_Client|\.exe|CreateProcess|ShellExecute|/start|-start|Vortex|patch|update|Start|launcher' } | Select-Object -Unique -First 40
    Write-Output ("--- strings of " + $f + " (" + $hits.Count + " hits)")
    $hits | ForEach-Object { Write-Output $_ }
  } else { Write-Output ("missing " + $f) }
}

Step 'quickstart'
$qs = Join-Path $client 'setting\CPSQuickStart.ini'
if (Test-Path $qs) {
  Write-Output ("CPSQuickStart.ini before patch (" + (Get-Item $qs).Length + " bytes)")
  Get-Content $qs -ErrorAction SilentlyContinue | Select-Object -First 20
} else { Write-Output 'CPSQuickStart.ini not present before patch' }

Step 'launcher'
pktmon start --capture --pkt-size 0 --file C:\evidence\launcher.etl 2>&1 | Select-Object -Last 1
$launcher = Join-Path $client 'Silkroad.exe'
if (-not (Test-Path $launcher)) {
  Write-Output ("ABORT: launcher missing at " + $launcher)
  Get-ChildItem $client -Recurse -Depth 1 -ErrorAction SilentlyContinue | Select-Object -First 40 FullName,Length | Format-Table -AutoSize
}
if (Test-Path $launcher) {
  Set-Location $client
  Write-Output '--- version-ish files'
  Get-ChildItem $client -Recurse -Include '*.ver','version*','*.ini','*.cfg','*.xml' -ErrorAction SilentlyContinue | Select-Object Name,Length,LastWriteTime | Format-Table -AutoSize
  Write-Output '--- strings in silkroad.exe'
  try {
    $ascii = [System.Text.Encoding]::ASCII.GetString([System.IO.File]::ReadAllBytes($launcher))
    [regex]::Matches($ascii, 'https?://[A-Za-z0-9\./:_-]{4,60}') | ForEach-Object { $_.Value } | Select-Object -Unique -First 10
    [regex]::Matches($ascii, '\b(?:\d{1,3}\.){3}\d{1,3}(?::\d{1,5})?\b') | ForEach-Object { $_.Value } | Select-Object -Unique -First 10
  } catch { Write-Output ("ERR strings " + $_) }
  try {
    $before = Get-Date
    $lp = Start-Process -FilePath $launcher -WorkingDirectory $client -PassThru
    Write-Output ("launcher pid=" + $lp.Id)
    foreach ($t in @(2,6,10,20,30)) {
      Start-Sleep -Seconds $(if ($t -eq 2) {2} else {8})
      $lw2 = Get-ClientWindows $lp.Id
      $lwv = ($lw2 | Where-Object { $_.Vis -and $_.W -gt 150 } | Select-Object -First 1)
      if ($lwv) {
        Write-Output ("launcher window at " + $t + "s: " + $lwv.Title + " " + $lwv.W + "x" + $lwv.Hh)
        Save-Shot $lwv.H (Join-Path $docs ("launcher_at_" + $t + "s.png"))
      } else { Write-Output ("launcher has no visible window at " + $t + "s") }
      $rp = Get-Process -Name 'Replacer' -ErrorAction SilentlyContinue
      if ($rp) { Write-Output ("Replacer.exe alive at " + $t + "s pid=" + ($rp | Select-Object -First 1).Id) }
      if ($lp.HasExited) { Write-Output ("launcher exited at " + $t + "s code=" + $lp.ExitCode) }
    }
    Write-Output '--- waiting for patch to finish (no Replacer, no writes for 20s)'
    $quiet = 0
    for ($k = 1; $k -le 24; $k++) {
      Start-Sleep -Seconds 5
      $rp = Get-Process -Name 'Replacer' -ErrorAction SilentlyContinue
      $wrote = Get-ChildItem $client -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt (Get-Date).AddSeconds(-6) }
      if ($rp -or $wrote) { $quiet = 0 } else { $quiet += 5 }
      Write-Output ("patch watch t+" + ($k*5) + "s replacer=" + [bool]$rp + " writes=" + @($wrote).Count + " quiet=" + $quiet)
      if ($quiet -ge 20) { Write-Output 'patch finished: no patch process and no writes for 20s'; break }
    }
    if (-not $lp.HasExited) { $lp.Kill() }
    Save-Desktop (Join-Path $docs 'after_patch_screen.png')
    Write-Output '--- files touched by the patch'
    Get-ChildItem $client -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt $before } | Select-Object Name,Length,LastWriteTime | Format-Table -AutoSize
    if (Test-Path $qs) {
      Write-Output ("CPSQuickStart.ini after patch (" + (Get-Item $qs).Length + " bytes)")
      Get-Content $qs -ErrorAction SilentlyContinue | Select-Object -First 20
    } else { Write-Output 'CPSQuickStart.ini not present after patch' }
    foreach ($sf in @('Silkroad.exe','Replacer.exe')) {
      $sfp = Join-Path $client $sf
      if (Test-Path $sfp) {
        $stxt = [System.Text.Encoding]::ASCII.GetString([System.IO.File]::ReadAllBytes($sfp))
        $sm = [regex]::Matches($stxt, '[\x20-\x7E]{4,}') | ForEach-Object { $_.Value } | Where-Object { $_ -match '\.exe|\.ini|ShellExecute|start|Start|param' } | Select-Object -Unique -First 25
        Write-Output ("--- launch strings in " + $sf)
        $sm | ForEach-Object { Write-Output $_ }
      }
    }
    Write-Output '--- launcher starts, expecting START; up to 3 attempts'
    Add-Type -MemberDefinition '[DllImport("user32.dll")] public static extern void mouse_event(uint f,uint dx,uint dy,uint d,uint e);' -Name Mouse3 -Namespace Native3 -ErrorAction SilentlyContinue
    $clientProc = $null
    for ($att = 1; $att -le 3; $att++) {
      $existing = Get-Process -Name 'SRO_Client_VTX' -ErrorAction SilentlyContinue
      if ($existing) { $clientProc = $existing | Select-Object -First 1; Write-Output ("client already running pid=" + $clientProc.Id); break }
      $lp2 = Start-Process -FilePath $launcher -WorkingDirectory $client -PassThru
      Write-Output ("attempt " + $att + ": launcher pid=" + $lp2.Id)
      Start-Sleep -Seconds 8
      $lw3 = Get-ClientWindows $lp2.Id
      $lwv3 = ($lw3 | Where-Object { $_.Vis -and $_.W -gt 150 } | Select-Object -First 1)
      if ($lwv3) {
        Write-Output ("attempt " + $att + ": launcher window " + $lwv3.Title + " " + $lwv3.W + "x" + $lwv3.Hh)
        Save-Shot $lwv3.H (Join-Path $docs ("launcher_try_" + $att + ".png"))
        $lrr2 = New-Object W+RECT
        [W]::GetWindowRect($lwv3.H,[ref]$lrr2) | Out-Null
        $px2 = [int]($lrr2.L + ($lwv3.W * 0.473)); $py2 = [int]($lrr2.T + ($lwv3.Hh * 0.728))
        [W]::SetForegroundWindow($lwv3.H) | Out-Null
        Add-Type -AssemblyName System.Windows.Forms
        [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point($px2,$py2)
        Start-Sleep -Milliseconds 300
        [Native3.Mouse3]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 150; [Native3.Mouse3]::mouse_event(0x0004,0,0,0,0)
        Write-Output ("attempt " + $att + ": clicked at " + $px2 + "," + $py2)
        for ($w = 1; $w -le 12; $w++) {
          Start-Sleep -Seconds 2
          $sp = Get-Process -Name 'SRO_Client_VTX' -ErrorAction SilentlyContinue
          if ($sp) { $clientProc = $sp | Select-Object -First 1; break }
        }
        Save-Shot $lwv3.H (Join-Path $docs ("launcher_try_" + $att + "_after.png"))
        if ($clientProc) { Write-Output ("attempt " + $att + ": client spawned pid=" + $clientProc.Id); break }
        Write-Output ("attempt " + $att + ": no client 24s after the click")
      } else { Write-Output ("attempt " + $att + ": launcher had no visible window") }
      if (-not $lp2.HasExited) { try { $lp2.Kill() } catch { } }
      Start-Sleep -Seconds 3
    }
    if (-not $clientProc) { Write-Output 'no client after 3 launcher attempts' }
  } catch { Write-Output ("ERR launcher " + $_) }
} else { Write-Output 'MISSING silkroad.exe' }

Step 'launcher capture'
pktmon stop 2>&1 | Select-Object -Last 1
pktmon etl2txt C:\evidence\launcher.etl -o C:\evidence\launcher.txt 2>&1 | Select-Object -Last 1
if (Test-Path 'C:\evidence\launcher.txt') {
  Write-Output ("launcher capture bytes=" + (Get-Item 'C:\evidence\launcher.txt').Length)
  Write-Output 'launcher text capture stays in C:\evidence only, not committed'
} else { Write-Output 'launcher capture missing' }

Step 'procmon'
$pm = 'C:\procmon\Procmon64.exe'
if (-not (Test-Path $pm)) {
  try {
    New-Item -ItemType Directory -Force C:\procmon | Out-Null
    curl.exe -sS -L -o C:\procmon\pm.zip "https://download.sysinternals.com/files/ProcessMonitor.zip"
    Expand-Archive -Path C:\procmon\pm.zip -DestinationPath C:\procmon -Force
  } catch { Write-Output ("ERR procmon download " + $_) }
}
Write-Output ("procmon present: " + (Test-Path $pm))

Step 'pe'
try {
  $b = [System.IO.File]::ReadAllBytes($exePath)
  $peOff = [BitConverter]::ToInt32($b, 0x3C)
  $chars = [BitConverter]::ToUInt16($b, $peOff + 0x16)
  Write-Output ("Characteristics=0x" + $chars.ToString("X4") + " LARGE_ADDRESS_AWARE=" + [bool]($chars -band 0x20))
} catch { Write-Output ("ERR pe " + $_) }

Step 'launch'
if (-not (Test-Path $exePath)) {
  Write-Output ("ABORT: client executable missing at " + $exePath)
  Get-ChildItem $client -Recurse -Depth 1 -ErrorAction SilentlyContinue | Select-Object -First 40 FullName,Length | Format-Table -AutoSize
  try { Stop-Transcript | Out-Null } catch { }
  exit 1
}
Write-Output ("pre-launch check ok: " + $exePath + " " + (Get-Item $exePath).Length + " bytes")
Get-Process -Name 'sro_client','silkroad' -ErrorAction SilentlyContinue | ForEach-Object { $_.Kill() }
Start-Sleep -Seconds 3
$proc = $null
try {
  Add-MpPreference -ExclusionPath $client -ErrorAction SilentlyContinue
  Set-Location $client
  if (Test-Path $pm) {
    Start-Process -FilePath $pm -ArgumentList '/AcceptEula','/Quiet','/Minimized','/BackingFile','C:\evidence\trace.pml' -PassThru | Out-Null
    Start-Sleep -Seconds 5
    Write-Output 'procmon started'
  }
  $existing = Get-Process -Name 'SRO_Client_VTX' -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($existing) {
    Write-Output ("using launcher-spawned client pid=" + $existing.Id)
    $proc = $existing
  } else {
    Write-Output 'ABORT: launcher did not start a client, and we no longer start it directly'
    Save-Desktop (Join-Path $docs 'no_client_screen.png')
    try { Stop-Transcript | Out-Null } catch { }
    exit 1
  }
  Write-Output ("pid=" + $proc.Id)
  Start-Sleep -Seconds 40
  Get-Process -Id $proc.Id -ErrorAction SilentlyContinue | Select-Object Id,ProcessName,Responding,MainWindowTitle | Format-Table -AutoSize
  Write-Output '--- loaded modules'
  try {
    (Get-Process -Id $proc.Id -ErrorAction SilentlyContinue).Modules | Where-Object { $_.ModuleName -match 'maxi|guard|d3d|msvcr|gfx|sro' } | Select-Object ModuleName | Format-Table -AutoSize
  } catch { Write-Output ("ERR modules " + $_) }
} catch { Write-Output ("ERR launch " + $_) }

Step 'procmon export'
try {
  if (Test-Path $pm) {
    Start-Process -FilePath $pm -ArgumentList '/Terminate' -PassThru | Out-Null
    Start-Sleep -Seconds 5
    Start-Process -FilePath $pm -ArgumentList '/OpenLog','C:\evidence\trace.pml','/SaveAs','C:\evidence\trace.csv' -PassThru | Out-Null
    Start-Sleep -Seconds 25
    Write-Output ("trace.csv bytes=" + (Get-Item C:\evidence\trace.csv -ErrorAction SilentlyContinue).Length)
    Get-Content C:\evidence\trace.csv -ErrorAction SilentlyContinue | Select-String -Pattern 'Data.pk2|Map.pk2|Media.pk2' | Select-Object -First 10 | ForEach-Object { Write-Output $_.Line }
  }
} catch { Write-Output ("ERR procmon export " + $_) }

$main = $null
if ($proc -and -not $proc.HasExited) {
  $wins = Get-ClientWindows $proc.Id
  Step 'client windows'
  $wins | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
  $main = ($wins | Where-Object { $_.W -gt 300 -and $_.Hh -gt 200 } | Select-Object -First 1)
  if (-not $main) { $main = ($wins | Where-Object { $_.Vis } | Select-Object -First 1) }
  if ($main) { Save-Shot $main.H (Join-Path $docs 'before.png') }
  Save-Desktop (Join-Path $docs 'before_screen.png')
  if ($main) {
    $rr = New-Object W+RECT
    [W]::GetWindowRect($main.H,[ref]$rr) | Out-Null
    $cx = [int](($rr.L+$rr.R)/2); $cy = [int](($rr.T+$rr.B)/2)
    [W]::SetForegroundWindow($main.H) | Out-Null
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point($cx,$cy)
    Add-Type -MemberDefinition '[DllImport("user32.dll")] public static extern void mouse_event(uint f,uint dx,uint dy,uint d,uint e);' -Name Mouse -Namespace Native
    [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 150; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
    Write-Output 'clicked centre of client window'
    Start-Sleep -Seconds 4
    Save-Shot $main.H (Join-Path $docs 'login_form.png')
    Save-Desktop (Join-Path $docs 'login_form_screen.png')
    [W]::SetForegroundWindow($main.H) | Out-Null
    [W]::Key(0x0D)
    Write-Output 'pressed Enter to select the server'
    Start-Sleep -Seconds 4
    Save-Shot $main.H (Join-Path $docs 'after_server_select.png')
    Save-Desktop (Join-Path $docs 'after_server_select_screen.png')
    [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 310), ([int]$rr.T + 196))
    Start-Sleep -Milliseconds 300
    [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 150; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
    Write-Output 'clicked the server row'
    Start-Sleep -Seconds 1
    Save-Shot $main.H (Join-Path $docs 'server_row_click.png')
    [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 349), ([int]$rr.T + 520))
    Start-Sleep -Milliseconds 300
    [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 150; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
    Write-Output 'clicked Select on the server list'
    Start-Sleep -Seconds 6
    Save-Shot $main.H (Join-Path $docs 'after_select_click.png')
    Save-Desktop (Join-Path $docs 'after_select_click_screen.png')
    $sizeA = (Get-Item (Join-Path $docs 'after_server_select.png')).Length
    $sizeB = (Get-Item (Join-Path $docs 'after_select_click.png')).Length
    Write-Output ("screen size before=" + $sizeA + " after=" + $sizeB)
    if ($sizeB -eq $sizeA) {
      Write-Output 'screen unchanged after Select click, trying once more'
      [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 150; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
      Start-Sleep -Seconds 6
      Save-Shot $main.H (Join-Path $docs 'after_select_click2.png')
      $sizeC = (Get-Item (Join-Path $docs 'after_select_click2.png')).Length
      Write-Output ("second click size=" + $sizeC)
      if ($sizeC -eq $sizeA) { Write-Output 'SERVER LIST STILL OPEN after two clicks' }
    }
    Get-ClientWindows $proc.Id | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
    Get-ClientWindows $proc.Id | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
    [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 432), ([int]$rr.T + 368))
    Start-Sleep -Milliseconds 300
    [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 150; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
    Write-Output 'clicked the ID field on the login form'
    Start-Sleep -Milliseconds 500
    Save-Shot $main.H (Join-Path $docs 'login_form_focus.png')
  }
}

Step 'macro'
$macro = Join-Path $client 'MacroAutoLogin.exe'
if (Test-Path $macro) {
  pktmon filter remove 2>&1 | Select-Object -Last 1
  pktmon filter list 2>&1 | Select-Object -Last 4
  pktmon start --capture --pkt-size 0 --file C:\evidence\login.etl 2>&1 | Select-Object -Last 2
  Write-Output 'pktmon capture started: every packet, full payload, no port filter'
  $mp = Start-Process -FilePath $macro -WorkingDirectory $client -PassThru
  Write-Output ("macro pid=" + $mp.Id)
  Start-Sleep -Seconds 18
  $mwins = Get-ClientWindows $mp.Id
  $mwins | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
  $mw = ($mwins | Where-Object { $_.Vis -and $_.W -gt 150 } | Select-Object -First 1)
  if ($mw) {
    [W]::ShowWindow($mw.H, 9) | Out-Null
    [W]::SetForegroundWindow($mw.H) | Out-Null
    Start-Sleep -Milliseconds 800
    Save-Shot $mw.H (Join-Path $docs 'macro.png')
    Save-Desktop (Join-Path $docs 'macro_screen.png')
  } else {
    Write-Output 'macro window not found'
    Save-Desktop (Join-Path $docs 'macro_screen.png')
  }
  Write-Output ("macro alive=" + (-not $mp.HasExited))
  Write-Output 'helper discovery before killing it'
  Get-CimInstance Win32_Process -Filter "Name='MacroAutoLogin.exe'" -ErrorAction SilentlyContinue | Select-Object ProcessId,ParentProcessId,CommandLine | Format-List
  Write-Output '--- scheduled tasks mentioning macro or esro'
  schtasks /query /fo LIST 2>&1 | Select-String -Pattern 'Macro|ESRO|esro|silk' -SimpleMatch:$false | Select-Object -First 12 | ForEach-Object { $_.Line }
  Write-Output '--- run keys'
  foreach ($k in @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Run','HKLM:\Software\Microsoft\Windows\CurrentVersion\Run','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run')) {
    if (Test-Path $k) { Get-ItemProperty $k | Format-List }
  }
  Write-Output '--- services mentioning macro or esro'
  Get-Service | Where-Object { $_.Name -match 'macro|esro|silk' -or $_.DisplayName -match 'macro|esro|silk' } | Select-Object Name,Status,StartType | Format-Table -AutoSize
  Write-Output 'killing the macro helper tree before we log in'
  try { & taskkill /F /T /PID $mp.Id 2>&1 | Select-Object -Last 2 } catch { Write-Output ('taskkill failed: ' + $_) }
  Get-Process -Name 'MacroAutoLogin' -ErrorAction SilentlyContinue | ForEach-Object { try { Stop-Process -Id $_.Id -Force } catch { } }
  Start-Sleep -Seconds 3
  Write-Output ('macro helper present after kill: ' + [bool](Get-Process -Name 'MacroAutoLogin' -ErrorAction SilentlyContinue))
  $settingDir = Join-Path $client 'ESRO\setting'
  if (Test-Path $settingDir) {
    Get-ChildItem -Path $settingDir -File -ErrorAction SilentlyContinue | ForEach-Object {
      $bytes = [System.IO.File]::ReadAllBytes($_.FullName)
      $hex = ($bytes | ForEach-Object { $_.ToString('x2') }) -join ' '
      Write-Output ('SETTING ' + $_.Name + ' bytes=' + $bytes.Length + ' : ' + $hex.Substring(0, [Math]::Min(600, $hex.Length)))
    }
  } else { Write-Output ('no setting dir at ' + $settingDir) }
  Save-Evidence 'helper-state'
} else { Write-Output 'MacroAutoLogin.exe not present' }

$u = if ($env:ESRO_USER) { $env:ESRO_USER } else { $env:VAEL_USER }
$pw = if ($env:ESRO_PASS) { $env:ESRO_PASS } else { $env:VAEL_PASS }
if ($env:MANUAL_LOGIN -eq '1' -and $u -and $pw -and $main) {
  Step 'login input'
  [W]::ShowWindow($main.H, 9) | Out-Null
  [W]::SetForegroundWindow($main.H) | Out-Null
  Start-Sleep -Milliseconds 1200
  Write-Output ("foreground match: " + ([W]::GetForegroundWindow() -eq $main.H))
  $sigForm = Get-ShotSig $main.H
  Write-Output ("login form signature " + $sigForm)
  for ($attempt = 1; $attempt -le 2; $attempt++) {
    Write-Output ("login attempt " + $attempt)
    [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 432), ([int]$rr.T + 368))
    Start-Sleep -Milliseconds 300
    [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 150; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
    Start-Sleep -Milliseconds 700
    [W]::TypeText($u)
    Start-Sleep -Milliseconds 600
    Save-Shot $main.H (Join-Path $docs ("login_id_" + $attempt + ".png"))
    $sigId = Get-ShotSig $main.H
    Write-Output ("id field delta=" + [Math]::Abs($sigId - $sigForm))
    [W]::Key(0x09)
    Start-Sleep -Milliseconds 400
    [W]::TypeText($pw)
    Start-Sleep -Milliseconds 600
    Save-Shot $main.H (Join-Path $docs ("login_typed_" + $attempt + ".png"))
    [W]::Key(0x0D)
    Write-Output 'credentials submitted'
    Start-Sleep -Seconds 9
    Save-Shot $main.H (Join-Path $docs ("login_result_" + $attempt + ".png"))
    Save-Desktop (Join-Path $docs ("login_result_" + $attempt + "_screen.png"))
    $sigR = Get-ShotSig $main.H
    $dl = [Math]::Abs($sigR - $sigForm)
    Write-Output ("after submit delta_vs_form=" + $dl)
    if ($dl -gt 100000) { Write-Output 'screen changed after login, going on'; break }
    Write-Output 'screen still looks like the login form, trying once more'
    [W]::SetForegroundWindow($main.H) | Out-Null
    Start-Sleep -Milliseconds 500
  }
  Save-Shot $main.H (Join-Path $docs 'login_typed.png')
  Save-Desktop (Join-Path $docs 'login_typed_screen.png')
  Save-Evidence 'login-submitted'
  Write-Output 'CREATE PIN: clicking the button seen at 537,588, then fallbacks'
  $sig0 = Get-ShotSig $main.H
  Write-Output ("baseline signature " + $sig0)
  $opened = $false
  $tries = @(@(537,588),@(537,595),@(537,580),@(539,615),@(539,625),@(539,635))
  $n = 0
  foreach ($tp in $tries) {
    $n = $n + 1
    [W]::SetForegroundWindow($main.H) | Out-Null
    Start-Sleep -Milliseconds 200
    [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + $tp[0]), ([int]$rr.T + $tp[1]))
    Start-Sleep -Milliseconds 250
    [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 120; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
    Start-Sleep -Milliseconds 1500
    Save-Shot $main.H (Join-Path $docs ("create_pin_try_" + $n + ".png"))
    $sg = Get-ShotSig $main.H
    $dl = [Math]::Abs($sg - $sig0)
    $others = @(Get-ClientWindows $proc.Id | Where-Object { $_.Vis -and $_.H -ne $main.H })
    Write-Output ("try " + $n + " at " + $tp[0] + "," + $tp[1] + " delta=" + $dl + " other_windows=" + $others.Count)
    if ($dl -gt 80000 -or $others.Count -gt 0) { $opened = $true; Write-Output ("dialog detected at try " + $n); break }
  }
  if (-not $opened) {
    Write-Output 'no dialog yet; pressing Tab up to six times'
    for ($t = 1; $t -le 6; $t++) {
      [W]::SetForegroundWindow($main.H) | Out-Null
      Start-Sleep -Milliseconds 200
      [W]::Key(0x09)
      Start-Sleep -Milliseconds 600
      Save-Shot $main.H (Join-Path $docs ("tab_" + $t + ".png"))
      $sg = Get-ShotSig $main.H
      $dl = [Math]::Abs($sg - $sig0)
      $others = @(Get-ClientWindows $proc.Id | Where-Object { $_.Vis -and $_.H -ne $main.H })
      Write-Output ("tab " + $t + " delta=" + $dl + " other_windows=" + $others.Count)
      if ($dl -gt 150000 -or $others.Count -gt 0) { $opened = $true; Write-Output ("field detected after Tab " + $t); break }
    }
  }
  if (-not $opened) {
    Write-Output 'no dialog or field yet; coarse grid over the bottom strip'
    foreach ($gy in @(580,590,600,615)) {
      foreach ($gx in @(470,505,537,570,610)) {
        [W]::SetForegroundWindow($main.H) | Out-Null
        [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + $gx), ([int]$rr.T + $gy))
        Start-Sleep -Milliseconds 180
        [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 100; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
        Start-Sleep -Milliseconds 900
        $sg = Get-ShotSig $main.H
        $dl = [Math]::Abs($sg - $sig0)
        $others = @(Get-ClientWindows $proc.Id | Where-Object { $_.Vis -and $_.H -ne $main.H })
        Write-Output ("grid " + $gx + "," + $gy + " delta=" + $dl + " other_windows=" + $others.Count)
        if ($dl -gt 150000 -or $others.Count -gt 0) { $opened = $true; Save-Shot $main.H (Join-Path $docs 'create_pin_grid_hit.png'); Write-Output ("dialog detected at grid " + $gx + "," + $gy); break }
      }
      if ($opened) { break }
    }
  }
  Write-Output ("pin dialog opened=" + $opened)
  Write-Output 'pin dialog wording is recorded in create_pin.png'
  Save-Shot $main.H (Join-Path $docs 'create_pin.png')
  Save-Desktop (Join-Path $docs 'create_pin_screen.png')
  Get-ClientWindows $proc.Id | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
  if ($env:ESRO_PIN -and $opened) {
    Write-Output 'entering the secondary PIN on the keypad, long gap for a repeated key'
    $keypad = @{ '1'=@(404,246); '2'=@(461,246); '3'=@(518,246); '4'=@(404,298); '5'=@(461,298); '6'=@(518,298); '7'=@(404,350); '8'=@(461,350); '9'=@(518,350); '0'=@(461,398) }
    $pinText = [string]$env:ESRO_PIN
    Write-Output ("pin digit count " + $pinText.Length)
    [W]::SetForegroundWindow($main.H) | Out-Null
    Start-Sleep -Milliseconds 800
    $boxSig = Get-RegionSig $main.H 288 232 68 36
    Write-Output ("box baseline " + $boxSig)
    $good = 0
    $digitNo = 0
    $prevKey = ''
    foreach ($ch in $pinText.ToCharArray()) {
      $digitNo = $digitNo + 1
      $key = [string]$ch
      if (-not $keypad.ContainsKey($key)) { Write-Output ("position " + $digitNo + " is not a keypad digit, stopping"); break }
      $pt = $keypad[$key]
      $done = $false
      [W]::SetForegroundWindow($main.H) | Out-Null
      [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 100), ([int]$rr.T + 100))
      Start-Sleep -Milliseconds 300
      [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + $pt[0]), ([int]$rr.T + $pt[1]))
      Start-Sleep -Milliseconds 600
      [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 250; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
      Start-Sleep -Milliseconds 1500
      $now = Get-RegionSig $main.H 288 232 68 36
      $dl = [Math]::Abs($now - $boxSig)
      Write-Output ("position " + $digitNo + " press 1 box delta=" + $dl)
      if ($dl -gt 40) { $done = $true; $boxSig = $now }
      if (-not $done) {
        if ($key -eq $prevKey) {
          Write-Output ("position " + $digitNo + " same-key repeat, long gap")
          [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 100), ([int]$rr.T + 100))
          Start-Sleep -Seconds 5
          [W]::SetForegroundWindow($main.H) | Out-Null
          [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + $pt[0]), ([int]$rr.T + $pt[1]))
          Start-Sleep -Milliseconds 700
          [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 300; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
          Start-Sleep -Milliseconds 1800
          $now = Get-RegionSig $main.H 288 232 68 36
          $dl = [Math]::Abs($now - $boxSig)
          Write-Output ("position " + $digitNo + " press 2 after long gap box delta=" + $dl)
          if ($dl -gt 40) { $done = $true; $boxSig = $now }
          if (-not $done) {
            [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 100), ([int]$rr.T + 100))
            Start-Sleep -Seconds 4
            [W]::SetForegroundWindow($main.H) | Out-Null
            [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + $pt[0]), ([int]$rr.T + $pt[1]))
            Start-Sleep -Milliseconds 700
            [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 300; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
            Start-Sleep -Milliseconds 1800
            $now = Get-RegionSig $main.H 288 232 68 36
            $dl = [Math]::Abs($now - $boxSig)
            Write-Output ("position " + $digitNo + " press 3 after long gap box delta=" + $dl)
            if ($dl -gt 40) { $done = $true; $boxSig = $now }
          }
        } else {
          foreach ($off in @(@(-10,0),@(10,0),@(0,-8),@(0,8))) {
            $cx = [int]$pt[0] + [int]$off[0]
            $cy = [int]$pt[1] + [int]$off[1]
            [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 100), ([int]$rr.T + 100))
            Start-Sleep -Milliseconds 300
            [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + $cx), ([int]$rr.T + $cy))
            Start-Sleep -Milliseconds 600
            [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 250; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
            Start-Sleep -Milliseconds 1500
            $now = Get-RegionSig $main.H 288 232 68 36
            $dl = [Math]::Abs($now - $boxSig)
            Write-Output ("position " + $digitNo + " offset " + $off[0] + "," + $off[1] + " box delta=" + $dl)
            if ($dl -gt 40) { $done = $true; $boxSig = $now; break }
          }
        }
      }
      Save-Shot $main.H (Join-Path $docs ("pin_pos_" + $digitNo + ".png"))
      if (-not $done) { Write-Output ("position " + $digitNo + " did not register, stopping"); break }
      $good = $good + 1
      $prevKey = $key
      Write-Output ("position " + $digitNo + " registered, box now shows " + $good + " of " + $pinText.Length)
      [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 100), ([int]$rr.T + 100))
      Start-Sleep -Milliseconds 700
    }
    Write-Output ("digits registered " + $good + " of " + $pinText.Length)
    if ($good -eq $pinText.Length) {
      [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 293), ([int]$rr.T + 444))
      Start-Sleep -Milliseconds 500
      [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 250; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
      Start-Sleep -Milliseconds 900
      Save-Shot $main.H (Join-Path $docs 'pin_remember.png')
      for ($lt = 1; $lt -le 3; $lt++) {
        [W]::SetForegroundWindow($main.H) | Out-Null
        [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 330), ([int]$rr.T + 375))
        Start-Sleep -Milliseconds 600
        [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 300; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
        Start-Sleep -Seconds 3
        Save-Shot $main.H (Join-Path $docs ("pin_lock_" + $lt + ".png"))
        Save-Desktop (Join-Path $docs ("pin_lock_" + $lt + "_screen.png"))
        $sigAfter = Get-ShotSig $main.H
        $dl2 = [Math]::Abs($sigAfter - $sig0)
        Write-Output ("lock try " + $lt + " delta_vs_charselect=" + $dl2)
        if ($dl2 -lt 30000) { Write-Output 'dialog closed, PIN accepted'; break }
      }
    } else {
      Write-Output 'not all digits registered, leaving the PIN dialog untouched'
      Save-Shot $main.H (Join-Path $docs 'pin_stopped.png')
    }
    Start-Sleep -Seconds 4
    Save-Shot $main.H (Join-Path $docs 'pin_done.png')
    Save-Desktop (Join-Path $docs 'pin_done_screen.png')
    Get-ClientWindows $proc.Id | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
    Save-Shot $main.H (Join-Path $docs 'charselect_after_pin.png')
    Save-Evidence 'pin-done'
    Save-Desktop (Join-Path $docs 'charselect_after_pin_screen.png')
    Write-Output 'after the PIN: waiting for the character screen to settle'
    Start-Sleep -Seconds 3
    Save-Shot $main.H (Join-Path $docs 'nav_wait_3.png')
    $sig3 = Get-ShotSig $main.H
    Start-Sleep -Seconds 5
    Save-Shot $main.H (Join-Path $docs 'nav_wait_8.png')
    $sig8 = Get-ShotSig $main.H
    Write-Output ("wait deltas: 3->8 " + [Math]::Abs($sig8 - $sig3))
    Write-Output 'clicking the horse piece to leave region select'
    [W]::SetForegroundWindow($main.H) | Out-Null
    Start-Sleep -Milliseconds 400
    [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 210), ([int]$rr.T + 250))
    Start-Sleep -Milliseconds 600
    [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 200; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
    Start-Sleep -Seconds 5
    Save-Shot $main.H (Join-Path $docs 'cs_1.png')
    Save-Desktop (Join-Path $docs 'cs_1_screen.png')
    Start-Sleep -Seconds 4
    Save-Shot $main.H (Join-Path $docs 'cs_2.png')
    Write-Output 'leaving the creation screen with Cancel to reach the character list'
    [W]::SetForegroundWindow($main.H) | Out-Null
    Start-Sleep -Milliseconds 400
    [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 745), ([int]$rr.T + 588))
    Start-Sleep -Milliseconds 600
    [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 200; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
    Start-Sleep -Seconds 4
    Save-Shot $main.H (Join-Path $docs 'cs_list_1.png')
    Save-Desktop (Join-Path $docs 'cs_list_1_screen.png')
    Start-Sleep -Seconds 3
    Save-Shot $main.H (Join-Path $docs 'cs_list_2.png')
    Write-Output 'selecting Capo080 then trying a double click and Enter to enter the world'
    [W]::SetForegroundWindow($main.H) | Out-Null
    Start-Sleep -Milliseconds 400
    [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 403), ([int]$rr.T + 300))
    Start-Sleep -Milliseconds 600
    [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 200; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
    Start-Sleep -Seconds 2
    Save-Shot $main.H (Join-Path $docs 'sel_1.png')
    Save-Desktop (Join-Path $docs 'sel_1_screen.png')
    Write-Output 'clicking Start now that the character is selected'
    [W]::SetForegroundWindow($main.H) | Out-Null
    Start-Sleep -Milliseconds 400
    [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 531), ([int]$rr.T + 588))
    Start-Sleep -Milliseconds 600
    [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 200; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
    Start-Sleep -Seconds 5
    Save-Shot $main.H (Join-Path $docs 'enter_1.png')
    Save-Desktop (Join-Path $docs 'enter_1_screen.png')
    Start-Sleep -Seconds 8
    Save-Shot $main.H (Join-Path $docs 'enter_2.png')
    Save-Desktop (Join-Path $docs 'enter_2_screen.png')
    Start-Sleep -Seconds 10
    Save-Shot $main.H (Join-Path $docs 'enter_3.png')
    Save-Desktop (Join-Path $docs 'enter_3_screen.png')
    Start-Sleep -Seconds 10
    Save-Shot $main.H (Join-Path $docs 'enter_4.png')
    Save-Desktop (Join-Path $docs 'enter_4_screen.png')
    Write-Output 'world-entry sequence done: cs_list, sel_1, enter_1..4 captured'
    Save-Evidence 'world-entry'
    Write-Output 'in game: quick walk out, then the macro and Auto-Hunt, all inside the first minute'
    Start-Sleep -Seconds 2
    Save-Shot $main.H (Join-Path $docs 'world_quiet_1.png')
    $script:tSession0 = Now-Epoch
    $script:tDeath = 0
    Save-Evidence 'world-quiet'
    Write-Output ('after 8s dialog=' + (Test-Dialog $main.H) + ' helper=' + [bool](Get-Process -Name 'MacroAutoLogin' -ErrorAction SilentlyContinue))
    function Log([string]$m) { Write-Output ((Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ') + ' LOG ' + $m) }
    $script:died = 0
    $script:lastSock = ''
    function Track-Sock {
      try {
        $cur = Get-Sock $proc.Id
        if ($cur -ne $script:lastSock) { Log ('SOCKET ' + $script:lastSock + ' -> ' + $cur); $script:lastSock = $cur }
      } catch { }
    }
    function Wait-Check([int]$ms) {
      $el = 0
      $sockTick = 0
      while ($el -lt $ms) {
        Start-Sleep -Milliseconds 250
        $el += 250
        $sockTick += 250
        if ($sockTick -ge 10000) { $sockTick = 0; Track-Sock }
        if ($script:died -eq 0) {
          if (Test-Dialog $main.H) { $script:died = 1; if ($script:tDeath -eq 0) { $script:tDeath = Now-Epoch }; Log ('DISCONNECT-BOX-FIRST-SEEN during wait at +' + $el + 'ms socket=' + (Get-Sock $proc.Id) + ' alive=' + (-not $proc.HasExited)) }
        }
      }
    }
    Log ('world appears dialog=' + (Test-Dialog $main.H) + ' socket=' + (Get-Sock $proc.Id))
    if ((Test-Dialog $main.H) -and $script:tDeath -eq 0) { $script:tDeath = Now-Epoch; Log 'DROP AT WORLD ENTRY: dialog already up when the world appeared' }
    Get-Guard $proc.Id
    Save-Evidence 'world-entry-drop-check'
    Save-Shot $main.H (Join-Path $docs 'w0.png')
    Log ('capture w0 written dialog=' + (Test-Dialog $main.H))
    $script:tMove0 = Now-Epoch
    function RightDragSlow([int]$dx, [int]$dy, [int]$steps) {
      $rnd = New-Object System.Random
      [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 400), ([int]$rr.T + 300))
      Start-Sleep -Milliseconds 300
      [Native.Mouse]::mouse_event(0x0008,0,0,0,0)
      Start-Sleep -Milliseconds 350
      $sx = [int]($dx / $steps); $sy = [int]($dy / $steps)
      for ($s = 1; $s -le $steps; $s++) {
        [Native.Mouse]::mouse_event(0x0001,[uint32]([int64]$sx -band 0xFFFFFFFF),[uint32]([int64]$sy -band 0xFFFFFFFF),0,0)
        Start-Sleep -Milliseconds ($rnd.Next(35, 95))
      }
      Start-Sleep -Milliseconds 400
      [Native.Mouse]::mouse_event(0x0010,0,0,0,0)
      Start-Sleep -Milliseconds 350
    }
    function PressUp([string]$tag, [int]$ms) {
      [W]::SetForegroundWindow($main.H) | Out-Null
      Log ('KEYDOWN UP ' + $tag + ' dialog-before=' + (Test-Dialog $main.H) + ' fg=' + ([W]::GetForegroundWindow() -eq $main.H))
      [W]::KeyDown([uint16]0x26)
      Wait-Check $ms
      [W]::KeyUp([uint16]0x26)
      Log ('KEYUP UP ' + $tag + ' dialog-after=' + (Test-Dialog $main.H))
      Start-Sleep -Milliseconds 700
      Save-Shot $main.H (Join-Path $docs ('s_' + $tag + '.png'))
      Log ('capture s_' + $tag + ' dialog=' + (Test-Dialog $main.H))
    }
    Log 'STAGE Q0: photograph the world'
    Save-Shot $main.H (Join-Path $docs 'q0_world.png')
    Log ('capture q0_world dialog=' + (Test-Dialog $main.H))
    Log 'STAGE Q1: bag before, gold read'
    [W]::SetForegroundWindow($main.H) | Out-Null
    Start-Sleep -Milliseconds 400
    [W]::KeyDown([uint16]0x49); Start-Sleep -Milliseconds 130; [W]::KeyUp([uint16]0x49)
    Start-Sleep -Milliseconds 1300
    Save-Shot $main.H (Join-Path $docs 'q1_bag_before.png')
    Log ('capture q1_bag_before dialog=' + (Test-Dialog $main.H))
    [W]::KeyDown([uint16]0x49); Start-Sleep -Milliseconds 130; [W]::KeyUp([uint16]0x49)
    Start-Sleep -Milliseconds 900
    Save-Evidence 'gold-before'
    Log 'STAGE Q2: idle sixty seconds with the dialog polled, then gold again'
    $idle = 0
    while ($idle -lt 60000 -and $script:died -eq 0) { Wait-Check 5000; $idle += 5000 }
    Log ('idle done at +' + ($idle/1000) + 's died=' + $script:died)
    Save-Shot $main.H (Join-Path $docs 'q2_idle_end.png')
    Log ('capture q2_idle_end dialog=' + (Test-Dialog $main.H))
    if ($script:died -eq 0) {
      [W]::SetForegroundWindow($main.H) | Out-Null
      Start-Sleep -Milliseconds 300
      [W]::KeyDown([uint16]0x49); Start-Sleep -Milliseconds 130; [W]::KeyUp([uint16]0x49)
      Start-Sleep -Milliseconds 1300
      Save-Shot $main.H (Join-Path $docs 'q2_bag_idle.png')
      Log ('capture q2_bag_idle dialog=' + (Test-Dialog $main.H))
      [W]::KeyDown([uint16]0x49); Start-Sleep -Milliseconds 130; [W]::KeyUp([uint16]0x49)
      Start-Sleep -Milliseconds 900
    }
    Save-Evidence 'gold-idle'
    if ($script:died -eq 0) {
      Log 'STAGE Q3: Auto-Potion, read the configured thresholds, change nothing'
      Click-Rel $rr 778 313 300
      Start-Sleep -Milliseconds 1200
      Click-Rel $rr 492 256 300
      Start-Sleep -Milliseconds 1500
      Save-Shot $main.H (Join-Path $docs 'q3_potion_open.png')
      Log ('capture q3_potion_open dialog=' + (Test-Dialog $main.H))
      Start-Sleep -Milliseconds 300
      $hpLine = Measure-SliderRow $main.H 244 240 570
      $mpLine = Measure-SliderRow $main.H 319 240 570
      Log ('potion readback HP ' + $hpLine)
      Log ('potion readback MP ' + $mpLine)
      Save-Shot $main.H (Join-Path $docs 'q3_potion_measured.png')
      Click-Rel $rr 382 621 300
      Start-Sleep -Milliseconds 1000
      Save-Shot $main.H (Join-Path $docs 'q3_potion_cancelled.png')
      Log ('capture q3_potion_cancelled dialog=' + (Test-Dialog $main.H))
      Save-Evidence 'potions'
      Log 'STAGE Q4: Auto-Hunt on'
      Click-Rel $rr 418 373 250
      Start-Sleep -Milliseconds 1500
      Save-Shot $main.H (Join-Path $docs 'q4_autohunt.png')
      Log ('capture q4_autohunt dialog=' + (Test-Dialog $main.H))
      Save-Evidence 'hunt-on'
    } else { Log 'STAGE Q3/Q4 skipped: already disconnected' }
    Log 'STAGE Q5: long watch, five minutes, dialog polled every 250 ms'
    try {
      pktmon stop 2>&1 | Select-Object -Last 1
      pktmon etl2pcap C:\evidence\login.etl -o C:\evidence\login.pcap 2>&1 | Select-Object -Last 1
      pktmon start --capture --pkt-size 0 --file C:\evidence\watch.etl 2>&1 | Select-Object -Last 1
      Write-Output ('watch capture started at ' + (Now-Epoch))
    } catch { Write-Output ('ERR watch capture ' + $_) }
    $script:tWatch0 = Now-Epoch
    $w = 0
    while ($w -lt 300000 -and $script:died -eq 0) {
      Wait-Check 30000
      $w += 30000
      $n = [int]($w / 30000)
      Save-Shot $main.H (Join-Path $docs ('q5_watch_' + $n + '.png'))
      Log ('capture q5_watch_' + $n + ' at +' + ($w/1000) + 's dialog=' + (Test-Dialog $main.H) + ' died=' + $script:died)
    }
    Log ('watch over died=' + $script:died + ' tDeath=' + $script:tDeath)
    if ($script:died -gt 0) {
      Log ('at death: client alive=' + (-not $proc.HasExited) + ' socket=' + (Get-Sock $proc.Id))
      Get-Guard $proc.Id
      Save-Shot $main.H (Join-Path $docs 'q5_drop.png')
      Log ('capture q5_drop dialog=' + (Test-Dialog $main.H))
      Save-Evidence 'drop'
    } else {
      Log 'STAGE Q6: still alive, close panel and photograph the bag after'
      Click-Rel $rr 539 195 250
      Start-Sleep -Milliseconds 1000
      Save-Shot $main.H (Join-Path $docs 'q6_panel_closed.png')
      [W]::SetForegroundWindow($main.H) | Out-Null
      Start-Sleep -Milliseconds 300
      [W]::KeyDown([uint16]0x49); Start-Sleep -Milliseconds 130; [W]::KeyUp([uint16]0x49)
      Start-Sleep -Milliseconds 1400
      Save-Shot $main.H (Join-Path $docs 'q6_bag_after.png')
      Log ('capture q6_bag_after dialog=' + (Test-Dialog $main.H))
      [W]::KeyDown([uint16]0x49); Start-Sleep -Milliseconds 130; [W]::KeyUp([uint16]0x49)
      Start-Sleep -Milliseconds 800
      Save-Evidence 'bag-after'
    }
    Log 'STAGE Q7: end of run'
    Step 'setting folder dump'
    $setDir = 'D:\esro\client\ESRO\setting'
    if (Test-Path $setDir) {
      Get-ChildItem $setDir -File -ErrorAction SilentlyContinue | ForEach-Object {
        Write-Output ('== SET ' + $_.Name + ' bytes=' + $_.Length)
        if ($_.Length -le 8192) {
          $b = [System.IO.File]::ReadAllBytes($_.FullName)
          $txt = [System.Text.Encoding]::ASCII.GetString($b)
          Write-Output ('ASCII: ' + ($txt -replace '[^\x20-\x7E]', '.'))
        }
      }
    } else { Write-Output ('missing ' + $setDir) }
    Step 'settings dump'
    foreach ($sf in @('SROptionSet.dat','settingsv2.json')) {
      $sp = Join-Path 'D:\esro\client\ESRO\setting' $sf
      if (Test-Path $sp) {
        $bytes = [System.IO.File]::ReadAllBytes($sp)
        Write-Output ('== ' + $sf + ' bytes=' + $bytes.Length)
        Write-Output ([System.BitConverter]::ToString($bytes))
      } else { Write-Output ('missing ' + $sp) }
    }
    Log ('keyboard section over dialog=' + (Test-Dialog $main.H))
    $script:tMove1 = Now-Epoch
    Save-Evidence 'walk' 
    if ($false) {
      Write-Output 'opening the macro panel and switching Auto-Hunt on'
      [W]::SetForegroundWindow($main.H) | Out-Null
      Start-Sleep -Milliseconds 300
      Click-Rel $rr 778 313 300
      Start-Sleep -Seconds 1
      Save-Shot $main.H (Join-Path $docs 'macro_panel_1.png')
      Click-Rel $rr 418 373 250
      Start-Sleep -Seconds 1
      Save-Shot $main.H (Join-Path $docs 'hunt_toggle_1.png')
      Write-Output ('after toggle dialog=' + (Test-Dialog $main.H))
      $script:tHunt0 = Now-Epoch
      for ($h = 1; $h -le 8; $h++) {
        Start-Sleep -Seconds 5
        Save-Shot $main.H (Join-Path $docs ('hunt_' + $h + '.png'))
        $d = Test-Dialog $main.H
        Write-Output ('hunt t+' + ($h * 5) + ' dialog=' + $d)
        if ($d) { $script:tDeath = Now-Epoch; Write-Output ('DIALOG during hunt at t+' + ($h * 5)); break }
      }
      $script:tHunt1 = Now-Epoch
      Save-Evidence 'hunt'
    } else { Write-Output 'dialog up before the macro, skipping' }
    Log 'STAGE Q8: closing the client window so it can send its own disconnect'
    try {
      [W]::PostMessage($main.H, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
      Start-Sleep -Seconds 10
      Log ('after WM_CLOSE client alive=' + (-not $proc.HasExited) + ' socket=' + (Get-Sock $proc.Id))
      Save-Shot $main.H (Join-Path $docs 'q8_closed.png')
      Start-Sleep -Seconds 10
      Log ('settle done client alive=' + (-not $proc.HasExited) + ' socket=' + (Get-Sock $proc.Id))
    } catch { Write-Output ('ERR logout ' + $_) }
    Write-Output 'stopping the packet capture now so the session can be dumped'
    pktmon stop 2>&1 | Select-Object -Last 1
    pktmon etl2pcap C:\evidence\watch.etl -o C:\evidence\watch.pcap 2>&1 | Select-Object -Last 1
    if (Test-Path 'C:\evidence\watch.pcap') { Write-Output ('watch.pcap bytes=' + (Get-Item 'C:\evidence\watch.pcap').Length) }
    pktmon etl2pcap C:\evidence\login.etl -o C:\evidence\login.pcap 2>&1 | Select-Object -Last 1
    if (Test-Path 'C:\evidence\login.pcap') { Write-Output ('login.pcap bytes=' + (Get-Item 'C:\evidence\login.pcap').Length) }
    Dump-Packets 'session' $script:tSession0 (Now-Epoch)
    if ($script:tHunt0) { Dump-Packets 'hunt' $script:tHunt0 $script:tHunt1 }
    if ($script:tMove0) { Dump-Packets 'move' $script:tMove0 $script:tMove1 }
    Dump-Packets 'cal' ($script:tSession0 - 30) ((Now-Epoch) + 5) 30000
    if ($script:tWatch0) { Dump-Packets 'watch' $script:tWatch0 ((Now-Epoch) + 3) 20000 'C:\evidence\watch.pcap' }
    if ($script:tDeath -gt 0) { Dump-Packets 'predeath' ($script:tDeath - 180) ($script:tDeath + 5) 20000 'C:\evidence\watch.pcap' -flags }
    if ($script:tDeath -gt 0) { Dump-Packets 'predeath_login' ($script:tDeath - 180) ($script:tDeath + 5) 20000 'C:\evidence\login.pcap' -flags }
    Dump-Flows 'login' 'C:\evidence\login.pcap'
    Dump-Flows 'watch' 'C:\evidence\watch.pcap'
    pktmon etl2txt C:\evidence\login.etl -o C:\evidence\login.txt 2>&1 | Select-Object -Last 1
    try {
      if (Test-Path 'C:\evidence\login.txt') {
        $tailf = Join-Path $docs 'login_tail.txt'
        Get-Content 'C:\evidence\login.txt' -Tail 120 | Set-Content -Path $tailf -Encoding utf8
        Write-Output ('login tail written: ' + (Get-Item $tailf).Length + ' bytes')
      }
    } catch { Write-Output ('ERR login tail ' + $_) }
    try {
    Get-ChildItem $docs -File -Include *.pcap,*.etl,*_capture.txt -ErrorAction SilentlyContinue | ForEach-Object {
      if ($_.Length -gt 500000) { Write-Output ('dropping heavy artefact ' + $_.Name + ' ' + $_.Length); Remove-Item $_.FullName -Force -ErrorAction SilentlyContinue }
    }
  } catch { Write-Output ('ERR sweep ' + $_) }
  Save-Evidence 'packets'
    Write-Output 'packet stage done, finishing the run here'
    try { Stop-Transcript | Out-Null } catch { }
    exit 0
    Write-Output 'packet stage done, finishing the run here'
    try { Stop-Transcript | Out-Null } catch { }
    exit 0
    Write-Output 'packet stage done, finishing the run here'
    try { Stop-Transcript | Out-Null } catch { }
    exit 0
    Write-Output 'packet stage done, finishing the run here'
    try { Stop-Transcript | Out-Null } catch { }
    exit 0
    Write-Output 'packet stage done, finishing the run here'
    try { Stop-Transcript | Out-Null } catch { }
    exit 0




    Start-Sleep -Seconds 2
    Save-Shot $main.H (Join-Path $docs 'field_quiet_1.png')
    Save-Desktop (Join-Path $docs 'field_quiet_1_screen.png')
    Save-Evidence 'field-quiet'
    Write-Output 'opening the macro panel outside the city'
    [W]::SetForegroundWindow($main.H) | Out-Null
    Start-Sleep -Milliseconds 500
    Click-Rel $rr 778 313 500
    Start-Sleep -Seconds 2
    Save-Shot $main.H (Join-Path $docs 'macro_field_1.png')
    Save-Desktop (Join-Path $docs 'macro_field_1_screen.png')
    Save-Evidence 'macro-field'
    Write-Output 'opening each Options dialog in the macro panel, one at a time'
    $opts = @(@(491,256,'opt_potion'),@(491,314,'opt_skills'),@(491,372,'opt_hunt'),@(491,431,'opt_alchemy'))
    foreach ($o in $opts) {
      [W]::SetForegroundWindow($main.H) | Out-Null
      Start-Sleep -Milliseconds 300
      Click-Rel $rr $o[0] $o[1] 400
      Start-Sleep -Seconds 2
      Save-Shot $main.H (Join-Path $docs ($o[2] + '.png'))
      Save-Desktop (Join-Path $docs ($o[2] + '_screen.png'))
      Write-Output ('options dialog captured: ' + $o[2])
    }
    Save-Evidence 'macro-options'
    Write-Output 'closing the macro panel and any dialog it opened'
    [W]::SetForegroundWindow($main.H) | Out-Null
    Start-Sleep -Milliseconds 300
    Click-Rel $rr 778 313 400
    Start-Sleep -Seconds 2
    Save-Shot $main.H (Join-Path $docs 'panel_closed_1.png')
    Write-Output 'reopening the macro panel cleanly'
    Click-Rel $rr 778 313 400
    Start-Sleep -Seconds 2
    Save-Shot $main.H (Join-Path $docs 'panel_reopen_1.png')
    Write-Output 'turning Auto-Hunt on'
    [W]::SetForegroundWindow($main.H) | Out-Null
    Start-Sleep -Milliseconds 300
    Click-Rel $rr 418 373 400
    Start-Sleep -Seconds 2
    Save-Shot $main.H (Join-Path $docs 'hunt_on_1.png')
    Save-Desktop (Join-Path $docs 'hunt_on_1_screen.png')
    $script:tHunt0 = Now-Epoch
    Start-Sleep -Seconds 15
    Save-Shot $main.H (Join-Path $docs 'hunt_on_2.png')
    Start-Sleep -Seconds 15
    Save-Shot $main.H (Join-Path $docs 'hunt_on_3.png')
    Start-Sleep -Seconds 15
    Save-Shot $main.H (Join-Path $docs 'hunt_on_4.png')
    Start-Sleep -Seconds 15
    Save-Shot $main.H (Join-Path $docs 'hunt_on_5.png')
    Start-Sleep -Seconds 15
    Save-Shot $main.H (Join-Path $docs 'hunt_on_6.png')
    $script:tHunt1 = Now-Epoch
    Save-Evidence 'hunt-on'
    Write-Output 'capturing the state after the hunt window'
    Save-Desktop (Join-Path $docs 'hunt_on_6_screen.png')
    $script:tSession1 = Now-Epoch
    Save-Evidence 'field-state'

    Get-ClientWindows $proc.Id | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
    Get-ClientWindows $proc.Id | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
    Get-ClientWindows $proc.Id | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
    Get-ClientWindows $proc.Id | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
    Get-ClientWindows $proc.Id | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
    Get-ClientWindows $proc.Id | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
    Get-ClientWindows $proc.Id | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
  } else { Write-Output ('PIN entry skipped: ESRO_PIN set=' + [bool]$env:ESRO_PIN + ' dialog_opened=' + $opened) }
  Start-Sleep -Seconds 22
  Save-Shot $main.H (Join-Path $docs 'after.png')
  Save-Desktop (Join-Path $docs 'after_screen.png')
  Write-Output 'diagnostics after Connect'
  for ($i = 1; $i -le 8; $i++) {
    $cs = Get-NetTCPConnection -OwningProcess $proc.Id -ErrorAction SilentlyContinue | Where-Object { $_.RemotePort -gt 0 }
    $line = ($cs | ForEach-Object { "" + $_.RemoteAddress + ":" + $_.RemotePort + "=" + $_.State }) -join ", "
    Write-Output ("t+" + $i + "s " + $line)
    Start-Sleep -Seconds 1
  }
  foreach ($pp in @(13006,11101)) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $ok = Test-NetConnection -ComputerName 51.254.3.210 -Port $pp -InformationLevel Quiet -WarningAction SilentlyContinue
    $sw.Stop()
    Write-Output ("probe port " + $pp + " tcp_ok=" + $ok + " ms=" + $sw.ElapsedMilliseconds)
  }
  Write-Output 'retry 1: clicking Connect again with the same fields'
  [W]::SetForegroundWindow($main.H) | Out-Null
  [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 349), ([int]$rr.T + 501))
  Start-Sleep -Milliseconds 300
  [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 150; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
  Start-Sleep -Seconds 8
  Save-Shot $main.H (Join-Path $docs 'retry1_connect.png')
  Write-Output 'retry 2: LIST, server row, Select, clear fields, retype, Connect'
  [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 477), ([int]$rr.T + 427))
  Start-Sleep -Milliseconds 300
  [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 150; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
  Start-Sleep -Seconds 3
  Save-Shot $main.H (Join-Path $docs 'retry2_list.png')
  [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 310), ([int]$rr.T + 196))
  Start-Sleep -Milliseconds 300
  [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 150; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
  Start-Sleep -Milliseconds 800
  [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 349), ([int]$rr.T + 520))
  Start-Sleep -Milliseconds 300
  [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 150; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
  Start-Sleep -Seconds 6
  [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 432), ([int]$rr.T + 368))
  Start-Sleep -Milliseconds 300
  [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 150; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
  for ($i = 0; $i -lt 24; $i++) { [W]::Key(0x08) }
  [W]::TypeText($u)
  [W]::Key(0x09)
  for ($i = 0; $i -lt 24; $i++) { [W]::Key(0x08) }
  [W]::TypeText($pw)
  [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rr.L + 349), ([int]$rr.T + 501))
  Start-Sleep -Milliseconds 300
  [Native.Mouse]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 150; [Native.Mouse]::mouse_event(0x0004,0,0,0,0)
  Start-Sleep -Seconds 10
  Save-Shot $main.H (Join-Path $docs 'retry2_connect.png')
  Save-Desktop (Join-Path $docs 'retry2_connect_screen.png')
  Get-ClientWindows $proc.Id | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
  if (-not $proc.HasExited) {
    Save-Shot $main.H (Join-Path $docs 'after.png')
    Save-Desktop (Join-Path $docs 'after_screen.png')
    Get-ClientWindows $proc.Id | Select-Object Title,Class,W,Hh,Vis | Format-Table -AutoSize
    Get-NetTCPConnection -OwningProcess $proc.Id -ErrorAction SilentlyContinue | Select-Object RemoteAddress,RemotePort,State | Format-Table -AutoSize
  } else { Write-Output ("client exited, code=" + $proc.ExitCode) }
} elseif ($env:MANUAL_LOGIN -eq '1') {
  Write-Output 'LOGIN FAILED: flag set but no client window or no credentials'
  Write-Output ("credentials present: user=" + [bool]$u + " pass=" + [bool]$pw + " window=" + [bool]$main)
  Save-Desktop (Join-Path $docs 'login_failed_screen.png')
  Get-Process | Where-Object { $_.MainWindowTitle } | Select-Object Id,ProcessName,MainWindowTitle | Format-Table -AutoSize
  try { Stop-Transcript | Out-Null } catch { }
  exit 1
} else { Write-Output 'manual login not requested (MANUAL_LOGIN not set)' }

Step 'capture stop'
try {
  pktmon stop 2>&1 | Select-Object -Last 2
  pktmon etl2txt C:\evidence\login.etl -o C:\evidence\login.txt 2>&1 | Select-Object -Last 2
  pktmon etl2pcap C:\evidence\login.etl -o C:\evidence\login.pcap 2>&1 | Select-Object -Last 2
  if (Test-Path 'C:\evidence\login.pcap') {
    Write-Output ("login.pcap bytes=" + (Get-Item 'C:\evidence\login.pcap').Length)
    Write-Output 'pcap stays in C:\evidence only, not committed'
  }
  if (Test-Path 'C:\evidence\login.txt') { Write-Output ("login.txt bytes=" + (Get-Item 'C:\evidence\login.txt').Length) }
  Write-Output '===== labelled packet dumps ====='
  if ($script:tSession0) { Dump-Packets 'session' $script:tSession0 $script:tSession1 }
  if ($script:tDeath -gt 0) { Dump-Packets 'predeath' ($script:tDeath - 60) ($script:tDeath + 3) 20000 }
  if ($script:tHunt0) { Dump-Packets 'hunt' $script:tHunt0 $script:tHunt1 }
  try {
    if (Test-Path 'C:\evidence\login.txt') {
      $ctl = Join-Path $docs 'control_packets.txt'
      Select-String -Path 'C:\evidence\login.txt' -Pattern 'FIN|RST' -ErrorAction SilentlyContinue | Select-Object -Last 60 | ForEach-Object { $_.Line } | Set-Content -Path $ctl -Encoding utf8
      if (Test-Path $ctl) { Write-Output ('control packets written: ' + (Get-Item $ctl).Length + ' bytes') } else { Write-Output 'control packets: none matched' }
    }
  } catch { Write-Output ('ERR control packets ' + $_) }
  Save-Evidence 'packets'
  Write-Output 'login text capture stays in C:\evidence only, not committed'
} catch { Write-Output ("ERR capture " + $_) }

Step 'evidence'
$cfg = Join-Path $client 'silkcfg.dat'
if (Test-Path $cfg) {
  $raw = [System.IO.File]::ReadAllBytes($cfg)
  Write-Output ("silkcfg.dat text: " + ([System.Text.Encoding]::ASCII.GetString($raw)))
  Write-Output ("silkcfg.dat hex: " + (($raw | ForEach-Object { $_.ToString('x2') }) -join ' '))
} else { Write-Output 'silkcfg.dat missing' }
Write-Output '--- first packets touching 11101 in login capture'
if (Test-Path 'C:\evidence\login.txt') {
  Get-Content 'C:\evidence\login.txt' -TotalCount 4000 | Select-String '11101' | Select-Object -First 25 | ForEach-Object { $_.Line }
} else { Write-Output 'login.txt missing' }
Write-Output '--- files written in the last 3 minutes under client root and TEMP'
$cut = (Get-Date).AddMinutes(-3)
Get-ChildItem $client -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt $cut } | Select-Object FullName,Length,LastWriteTime | Format-Table -AutoSize
Get-ChildItem $env:TEMP -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt $cut } | Select-Object -First 20 FullName,Length | Format-Table -AutoSize
Write-Output '--- tails of any guard or client logs'
Get-ChildItem $client -Recurse -Include *.log,*.txt -ErrorAction SilentlyContinue | Select-Object -First 5 | ForEach-Object {
  Write-Output ("== " + $_.FullName)
  Get-Content $_.FullName -Tail 15 -ErrorAction SilentlyContinue
}

Step 'done'
Get-ChildItem $docs | Select-Object Name,Length | Format-Table -AutoSize
try { Stop-Transcript | Out-Null } catch { }

