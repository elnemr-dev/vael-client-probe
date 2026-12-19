# esro-lib.ps1 - primitives for the ESRO bot.
# Dot-sourced by esro-bot.ps1. Nothing here talks to the network or to GitHub.
#
# All screen coordinates in this file and in esro-bot.ps1 are relative to the top-left
# corner of the game client window, never to the screen. The client draws its own fixed
# 806x629 frame, so the same offsets work on any monitor, at any resolution or DPI.

# Make this process DPI aware before anything measures a window. Without it, Windows
# virtualises GetWindowRect on a scaled display and the pixel reads land in the wrong place.
try {
  Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public class Dpi { [DllImport("user32.dll")] public static extern bool SetProcessDPIAware(); }' -ErrorAction SilentlyContinue
  [void][Dpi]::SetProcessDPIAware()
} catch { }
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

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
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint attach, uint attachTo, bool join);
  [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
  public static bool ForceForeground(IntPtr h) {
    ShowWindow(h, 9);
    SetForegroundWindow(h);
    BringWindowToTop(h);
    System.Threading.Thread.Sleep(300);
    if (GetForegroundWindow() == h) return true;
    // Windows refuses SetForegroundWindow to a process that does not own the foreground.
    // Attaching to the foreground thread's input queue is the documented way round it.
    IntPtr fg = GetForegroundWindow();
    uint other = 0;
    GetWindowThreadProcessId(fg, out other);
    uint mine = GetCurrentThreadId();
    if (other != 0 && other != mine) {
      AttachThreadInput(other, mine, true);
      SetForegroundWindow(h);
      BringWindowToTop(h);
      System.Threading.Thread.Sleep(300);
      AttachThreadInput(other, mine, false);
    }
    return GetForegroundWindow() == h;
  }
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint SendInput(uint n, INPUT[] i, int s);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, uint e);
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
  [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint code, uint type);
  [DllImport("user32.dll")] public static extern short VkKeyScan(char c);
  static void ScanKey(ushort vk, bool down) {
    ushort sc = (ushort)MapVirtualKey(vk, 0);
    INPUT[] a = new INPUT[1];
    a[0].type = 1; a[0].ki.wVk = 0; a[0].ki.wScan = sc;
    a[0].ki.dwFlags = 0x0008 | (down ? 0u : 0x0002u);
    SendInput(1, a, Marshal.SizeOf(typeof(INPUT)));
  }
  // The unicode path above is what an ordinary window reads. A client that reads the
  // keyboard as raw scan codes ignores it, so this second path presses real scan codes
  // with the shift state the character needs. Still plain SendInput, nothing clever.
  public static void TypeTextScan(string s) {
    foreach (char c in s) {
      short vk = VkKeyScan(c);
      if (vk == -1) continue;
      bool shift = ((vk >> 8) & 1) == 1;
      if (shift) ScanKey(0x10, true);
      ScanKey((ushort)(vk & 0xFF), true);
      ScanKey((ushort)(vk & 0xFF), false);
      if (shift) ScanKey(0x10, false);
    }
  }
  [DllImport("user32.dll")] public static extern bool ScreenToClient(IntPtr h, ref POINT p);
  [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr h, ref POINT p);
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
  // A click delivered as messages to the window: the cursor does not move and the pointer
  // never leaves whatever the user is doing. The coordinates are the window's client area.
  public static void PostClick(IntPtr h, int x, int y) {
    IntPtr lp = (IntPtr)((y << 16) | (x & 0xFFFF));
    PostMessage(h, 0x0200, IntPtr.Zero, lp);          // WM_MOUSEMOVE
    System.Threading.Thread.Sleep(60);
    PostMessage(h, 0x0201, (IntPtr)1, lp);            // WM_LBUTTONDOWN, MK_LBUTTON
    System.Threading.Thread.Sleep(80);
    PostMessage(h, 0x0202, IntPtr.Zero, lp);          // WM_LBUTTONUP
  }
  // Input posted straight to the window: no foreground focus, and nothing can leak into
  // whatever the user is doing in another window.
  public static void PostChar(IntPtr h, char c) {
    PostMessage(h, 0x0102, (IntPtr)(int)c, (IntPtr)1);      // WM_CHAR
  }
  public static void PostKey(IntPtr h, ushort vk) {
    uint sc = MapVirtualKey(vk, 0);
    PostMessage(h, 0x0100, (IntPtr)vk, (IntPtr)(1 | (sc << 16)));                        // WM_KEYDOWN
    System.Threading.Thread.Sleep(25);
    PostMessage(h, 0x0101, (IntPtr)vk, (IntPtr)unchecked((int)(0xC0000001 | (sc << 16)))); // WM_KEYUP
    System.Threading.Thread.Sleep(25);
  }
  public static void PostText(IntPtr h, string s) {
    foreach (char c in s) { PostChar(h, c); System.Threading.Thread.Sleep(15); }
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
  public static void KeyCombo(ushort mod, ushort vk) {
    INPUT[] a = new INPUT[4];
    a[0].type = 1; a[0].ki.wVk = mod;
    a[1].type = 1; a[1].ki.wVk = vk;
    a[2].type = 1; a[2].ki.wVk = vk; a[2].ki.dwFlags = 0x0002;
    a[3].type = 1; a[3].ki.wVk = mod; a[3].ki.dwFlags = 0x0002;
    SendInput(4, a, Marshal.SizeOf(typeof(INPUT)));
  }
  public static void KeyUp(ushort vk) {
    INPUT[] a = new INPUT[1];
    a[0].type = 1; a[0].ki.wVk = vk; a[0].ki.dwFlags = 0x0002;
    SendInput(1, a, Marshal.SizeOf(typeof(INPUT)));
  }
}
"@

# The integrity level of a process: Windows lets a window be read from any level, but it
# silently drops synthetic input that crosses from a lower level to a higher one. Reading
# both levels is how a "window found, text never arrived" case is told apart from a client
# that does not read ordinary Windows input at all.
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class Guard {
  [DllImport("kernel32.dll", SetLastError=true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool CloseHandle(IntPtr h);
  [DllImport("advapi32.dll", SetLastError=true)] static extern bool OpenProcessToken(IntPtr proc, uint access, out IntPtr token);
  [DllImport("advapi32.dll", SetLastError=true)] static extern bool GetTokenInformation(IntPtr token, int cls, IntPtr info, int len, out int ret);
  [DllImport("advapi32.dll", SetLastError=true)] static extern bool ConvertSidToStringSid(IntPtr sid, out IntPtr str);
  [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr p);

  // The level is the last number of the token's integrity SID, S-1-16-<level>: 4096 low,
  // 8192 medium, 12288 high, 16384 system. Reading it as text avoids the two sub-authority
  // calls, which are easy to marshal wrongly - that is what produced "untrusted" for two
  // processes that were both high. -1 means the level could not be read at all.
  public static int Rid(int pid) {
    IntPtr p = OpenProcess(0x1000, false, pid);
    if (p == IntPtr.Zero) p = OpenProcess(0x0400, false, pid);
    if (p == IntPtr.Zero) return -1;
    IntPtr tok = IntPtr.Zero;
    try {
      if (!OpenProcessToken(p, 0x0008, out tok)) return -1;
      int len = 0;
      GetTokenInformation(tok, 25, IntPtr.Zero, 0, out len);
      if (len <= 0) return -1;
      IntPtr buf = Marshal.AllocHGlobal(len);
      try {
        int ret = 0;
        if (!GetTokenInformation(tok, 25, buf, len, out ret)) return -1;
        IntPtr sid = Marshal.ReadIntPtr(buf);
        if (sid == IntPtr.Zero) return -1;
        IntPtr str = IntPtr.Zero;
        if (!ConvertSidToStringSid(sid, out str) || str == IntPtr.Zero) return -1;
        try {
          string text = Marshal.PtrToStringUni(str);
          if (text == null) return -1;
          int cut = text.LastIndexOf('-');
          if (cut < 0) return -1;
          int value = 0;
          if (!int.TryParse(text.Substring(cut + 1), out value)) return -1;
          return value;
        } finally { LocalFree(str); }
      } finally { Marshal.FreeHGlobal(buf); }
    } finally { if (tok != IntPtr.Zero) CloseHandle(tok); CloseHandle(p); }
  }

  public static string Name(int pid) {
    int r = Rid(pid);
    if (r < 0) return "unknown";
    if (r >= 0x5000) return "protected (0x" + r.ToString("X") + ")";
    if (r >= 0x4000) return "system";
    if (r >= 0x3000) return "high (elevated)";
    if (r >= 0x2000) return "medium (normal)";
    if (r >= 0x1000) return "low";
    if (r == 0) return "untrusted";
    return "unknown (0x" + r.ToString("X") + ")";
  }
}
"@

# Checks that everything this engine needs actually exists before it touches the game.
# Returns a list of problems; an empty list means the engine is complete.
function Test-Engine {
  $problems = @()
  if (-not ('W' -as [type])) { return @('the native window type W did not compile') }
  if (-not ('Guard' -as [type])) { $problems += 'the integrity helper Guard did not compile' }
  foreach ($m in @('mouse_event','PrintWindow','SetForegroundWindow','PostMessage','ShowWindow','GetForegroundWindow','EnumWindows','GetWindowRect','GetWindowText','GetClassName','IsWindowVisible','GetWindowThreadProcessId')) {
    if (-not ([W].GetMethod($m))) { $problems += ('W.' + $m + ' is missing') }
  }
  foreach ($m in @('TypeText','TypeTextScan','Key','KeyDown','KeyUp','KeyCombo')) {
    if (-not ([W].GetMethod($m))) { $problems += ('W.' + $m + ' is missing') }
  }
  foreach ($f in @('Write-Action','Write-Detail','Start-Logging','Get-GameWindow','Get-SelfPids','Get-DescendantPids','Describe-Window','Test-GameWindow','Write-WindowPoll','Compare-Integrity','Get-ClientPoint','Get-IntegrityLine','Describe-Foreground','Assert-Foreground','Test-DisconnectBox','Invoke-ClientClick','Measure-SliderRow','Save-Shot','Get-WindowBitmap','Get-BlackFraction','Get-ShotSignature','Get-Sock','Get-RegionSig','Test-RedStatusLine','Find-ClientLogText')) {
    if (-not (Get-Command $f -ErrorAction SilentlyContinue)) { $problems += ('function ' + $f + ' is missing') }
  }
  return $problems
}

# ---------------------------------------------------------------- logging

$script:BotVersion = '0.4.0'
$script:LogPath = $null
$script:DetailPath = $null
$script:SessionDir = $null
$script:ShotDir = $null
$script:ActionCount = 0
$script:Problems = New-Object System.Collections.ArrayList

function Start-Logging([string]$logsRoot) {
  $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
  # the version goes in the name so two runs are told apart at a glance, not only by time
  $ver = $script:AppVersion
  if (-not $ver) { $ver = 'x' }
  $script:SessionDir = Join-Path $logsRoot ('esro-session-v' + $ver + '-' + $stamp)
  New-Item -ItemType Directory -Force $script:SessionDir | Out-Null
  $script:ShotDir = Join-Path $script:SessionDir 'screenshots'
  New-Item -ItemType Directory -Force $script:ShotDir | Out-Null
  $script:LogPath = Join-Path $script:SessionDir 'session.log'
  $script:DetailPath = Join-Path $script:SessionDir 'detail.log'
  Set-Content -Path $script:LogPath -Value '' -Encoding UTF8
  Set-Content -Path $script:DetailPath -Value '' -Encoding UTF8
  Write-Detail ('bot ' + $script:BotVersion + ' started ' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))
}

# One line per action, plain wording, timestamped. This is the file the user sends back.
function Write-Action([string]$area, [string]$text) {
  $script:ActionCount = $script:ActionCount + 1
  $line = (Get-Date).ToString('HH:mm:ss') + '  ' + $area.PadRight(10) + '  ' + $text
  # A log line must never be able to kill a run: if the log file is not open yet, say it on
  # the console and carry on. This is what an empty path did to a whole session.
  if ($script:LogPath) {
    try { Add-Content -Path $script:LogPath -Value $line -Encoding UTF8 }
    catch { Write-Host ('log write failed: ' + $_.Exception.Message) }
  }
  Write-Host $line
}

# Everything technical: exact coordinates, pixel readings, raw command output.
function Write-Detail([string]$text) {
  if (-not $script:DetailPath) { return }
  Add-Content -Path $script:DetailPath -Value ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff') + '  ' + $text) -Encoding UTF8
}

function Write-Problem([string]$text) {
  [void]$script:Problems.Add($text)
  Write-Action 'problem' $text
  Write-Detail ('PROBLEM ' + $text)
}

function Write-SessionHeader($config, $geometry) {
  $os = 'unknown'
  try { $os = (Get-CimInstance Win32_OperatingSystem).Caption + ' build ' + (Get-CimInstance Win32_OperatingSystem).BuildNumber } catch { }
  $screen = 'unknown'
  try { $screen = '' + [System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Width + 'x' + [System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Height } catch { }
  $lines = @()
  $lines += 'ESRO bot session log'
  $lines += '==================='
  $lines += 'bot version   : ' + $script:BotVersion + $(if ($script:AppVersion) { '  (EsroBot.exe ' + $script:AppVersion + ')' } else { '' })
  $lines += 'started       : ' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
  $lines += 'computer      : ' + $env:COMPUTERNAME
  $lines += 'windows       : ' + $os
  $lines += 'screen        : ' + $screen
  $lines += 'powershell    : ' + $PSVersionTable.PSVersion.ToString()
  $lines += 'client window : ' + $geometry
  $lines += 'account       : ' + $config.account.username + ' (password not written to this file)'
  $lines += 'character     : ' + $config.character.name
  $lines += 'client folder : ' + $config.client.root
  $lines += 'settings      : autoHunt=' + $config.features.autoHunt + ' readPotionThresholds=' + $config.features.readPotionThresholds + ' autoLoot=' + $config.features.autoLoot + ' movement=' + $config.features.movement + ' autoStore=' + $config.features.autoStore
  $lines += 'reconnect     : on drop=' + $config.session.reconnectOnDrop + ' max=' + $config.session.maxReconnects + ' delay=' + $config.session.reconnectDelaySeconds + 's'
  $lines += ''
  $lines += 'Every line below is one action the bot took, oldest first.'
  $lines += ''
  $existing = Get-Content $script:LogPath -Raw -ErrorAction SilentlyContinue
  Set-Content -Path $script:LogPath -Value (($lines -join "`r`n") + "`r`n" + $existing) -Encoding UTF8
  foreach ($l in $lines) { Write-Detail ('HEADER ' + $l) }
  $script:HeaderWritten = $true
}

function Write-SessionTail([string]$result) {
  $tail = @()
  $tail += ''
  $tail += '---'
  $tail += 'result        : ' + $result
  $tail += 'ended         : ' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
  $tail += 'actions logged: ' + $script:ActionCount
  if ($script:Problems.Count -gt 0) {
    $tail += 'problems      :'
    foreach ($p in $script:Problems) { $tail += '  - ' + $p }
  } else {
    $tail += 'problems      : none'
  }
  $tail += 'not implemented yet: movement, Auto Store, Auto-Loot switch (see README)'
  Add-Content -Path $script:LogPath -Value ($tail -join "`r`n") -Encoding UTF8
  foreach ($l in $tail) { Write-Detail ('TAIL ' + $l) }
}

# ---------------------------------------------------------------- windows

function Get-ClientWindows($processId) {
  $found = New-Object System.Collections.Generic.List[object]
  $cb = [W+EnumProc]{
    param($h, $l)
    $procId = 0
    [void][W]::GetWindowThreadProcessId($h, [ref]$procId)
    if ($procId -eq $processId) {
      $sb = New-Object System.Text.StringBuilder 256
      [void][W]::GetWindowText($h, $sb, 256)
      $cb2 = New-Object System.Text.StringBuilder 256
      [void][W]::GetClassName($h, $cb2, 256)
      $r = New-Object W+RECT
      [void][W]::GetWindowRect($h, [ref]$r)
      $found.Add([pscustomobject]@{
        H = $h; Title = $sb.ToString(); Class = $cb2.ToString();
        W = ($r.R - $r.L); Hh = ($r.B - $r.T); Vis = [W]::IsWindowVisible($h)
        L = $r.L; T = $r.T
      })
    }
    return $true
  }
  [void][W]::EnumWindows($cb, [IntPtr]::Zero)
  return $found
}

# Every visible top-level window worth looking at, with its process, class, title and size.
function Get-TopWindows {
  $list = New-Object System.Collections.Generic.List[object]
  $cb = [W+EnumProc]{
    param($h, $l)
    if (-not [W]::IsWindowVisible($h)) { return $true }
    $sb = New-Object System.Text.StringBuilder 256
    [void][W]::GetWindowText($h, $sb, 256)
    $cb2 = New-Object System.Text.StringBuilder 256
    [void][W]::GetClassName($h, $cb2, 256)
    $r = New-Object W+RECT
    [void][W]::GetWindowRect($h, [ref]$r)
    $w = $r.R - $r.L; $hh = $r.B - $r.T
    if ($w -lt 120 -or $hh -lt 120) { return $true }
    $procId = 0
    [void][W]::GetWindowThreadProcessId($h, [ref]$procId)
    $pname = ''
    try { $pname = (Get-Process -Id $procId -ErrorAction SilentlyContinue).ProcessName } catch { }
    $list.Add([pscustomobject]@{ H = $h; Title = $sb.ToString(); Class = $cb2.ToString(); W = $w; Hh = $hh; L = $r.L; T = $r.T; Pid = $procId; Proc = $pname; Vis = $true })
    return $true
  }
  [void][W]::EnumWindows($cb, [IntPtr]::Zero)
  return $list
}

# The processes that can never be the game: this engine, the app that started it, and the
# shells around them. The bot's own window title says "ESRO BOT", so any search that only
# reads window text finds the bot itself and then waits for a login form that never comes.
# The exclusion is by process id, not by text.
function Get-SelfPids {
  # Only this engine and the app that started it. Not a name blocklist: marking explorer as
  # ours because its name appeared in a list is how a dump becomes untrustworthy, and how a
  # real game window could be thrown away one day.
  if ($script:SelfPids) { return $script:SelfPids }
  $set = New-Object System.Collections.Generic.List[int]
  $set.Add([int]$PID)
  $cur = [int]$PID
  for ($i = 0; $i -lt 2; $i++) {
    $parent = 0
    try {
      $row = Get-CimInstance Win32_Process -Filter ('ProcessId=' + $cur) -ErrorAction Stop
      if ($row) { $parent = [int]$row.ParentProcessId }
    } catch { $parent = 0 }
    if ($parent -le 0) { break }
    if ($set.Contains($parent)) { break }
    $set.Add($parent); $cur = $parent
  }
  $script:SelfPids = $set
  return $set
}

# Every process whose parent chain reaches the launcher we started. The client on his
# machine is SRO_Client_VTX.exe started by Silkroad.exe, and its name is not something to
# depend on, so being a child of our launcher is the reliable signal.
function Get-DescendantPids([int]$rootPid) {
  $out = New-Object System.Collections.Generic.List[int]
  if ($rootPid -le 0) { return $out }
  $table = @{}
  try {
    foreach ($row in @(Get-CimInstance Win32_Process -ErrorAction Stop)) {
      $table[[int]$row.ProcessId] = [int]$row.ParentProcessId
    }
  } catch { return $out }
  foreach ($procId in @($table.Keys)) {
    $cur = $procId
    for ($i = 0; $i -lt 8; $i++) {
      if (-not $table.ContainsKey($cur)) { break }
      $parent = $table[$cur]
      if ($parent -eq $rootPid) { $out.Add($procId); break }
      if ($parent -le 0 -or $parent -eq $cur) { break }
      $cur = $parent
    }
  }
  return $out
}

# The comparison on its own, so it can be tested without Windows: an unreadable level is
# never treated as higher, and two equal levels are never a mismatch. A false blocker
# warning teaches the reader to ignore the log.
function Compare-Integrity([int]$other, [int]$mine) {
  return @{
    Higher = ($other -ge 0 -and $mine -ge 0 -and $other -gt $mine)
    Equal = ($other -ge 0 -and $mine -ge 0 -and $other -eq $mine)
    Unreadable = ($other -lt 0 -or $mine -lt 0)
  }
}

# Both integrity levels in one line, plus whether the other process sits higher than this
# one. Windows drops synthetic input that crosses upward, so "higher" is the case where
# typing would silently do nothing.
function Get-IntegrityLine($otherPid) {
  $other = -1
  $mine = -1
  try { $other = [Guard]::Rid([int]$otherPid) } catch { }
  try { $mine = [Guard]::Rid([int]$PID) } catch { }
  $gameName = 'unknown'
  $myName = 'unknown'
  try { $gameName = [Guard]::Name([int]$otherPid) } catch { }
  try { $myName = [Guard]::Name([int]$PID) } catch { }
  $cmp = Compare-Integrity $other $mine
  return @{
    Line = ('integrity: the game is ' + $gameName + '; this bot is ' + $myName)
    Other = $other
    Mine = $mine
    Higher = $cmp.Higher
    Equal = $cmp.Equal
    Unreadable = $cmp.Unreadable
  }
}

function Describe-Window($w) {
  if (-not $w) { return 'nothing' }
  return ('pid ' + $w.Pid + ' ' + $w.Proc + ', class "' + $w.Class + '", ' + $w.W + 'x' + $w.Hh + ', title "' + $w.Title + '"')
}

# A game window is the client's own window: class MaxiGuard, process SRO_Client_VTX or
# sro_client. The launcher's window is not it, and neither is anything this bot owns.
function Test-GameWindow($w, $selfPids, $searchStart, $launcherPids = @()) {
  if (-not $w) { return $false }
  if (-not $w.Vis) { return $false }
  if ($w.W -lt 400 -or $w.Hh -lt 300) { return $false }
  if ($w.Pid -le 0) { return $false }
  if ($selfPids -contains $w.Pid) { return $false }
  # a window whose process started after this search began cannot be the one we want
  try {
    $p = Get-Process -Id $w.Pid -ErrorAction Stop
    if ($p.StartTime -gt $searchStart.AddSeconds(1)) { return $false }
  } catch { }
  if ($w.Class -match '(?i)maxiguard') { return $true }
  if ($launcherPids -contains $w.Pid) { return $true }
  if ($w.Proc -match '(?i)sro_?client|vtx|macroautologin|maxiguard|replacer') { return $true }
  return $false
}

# Finds the game window without depending on one exact process or class name. The match is
# scored on the class and the process name, and the largest candidate wins.
function Find-GameWindow([int]$preferPid = 0) {
  $searchStart = Get-Date
  $selfPids = @(Get-SelfPids)
  $launcherPids = @(Get-DescendantPids ([int]$script:LauncherPid))
  $best = $null
  $bestScore = 0
  foreach ($w in @(Get-TopWindows)) {
    if (-not (Test-GameWindow $w $selfPids $searchStart $launcherPids)) { continue }
    $score = [int](($w.W * $w.Hh) / 100000)
    if ($w.Class -match '(?i)maxiguard') { $score += 60 }
    if ($launcherPids -contains $w.Pid) { $score += 50 }
    if ($w.Proc -match '(?i)sro_?client') { $score += 50 }
    if ($w.Proc -match '(?i)vtx') { $score += 50 }
    if ($preferPid -gt 0 -and $w.Pid -eq $preferPid) { $score += 100 }
    if ($score -gt $bestScore) { $bestScore = $score; $best = $w }
  }
  return $best
}

# One line per poll, so a wait can never be silent again: how many windows were on screen,
# how many were skipped as our own, how many belong to the launcher, and the best candidate
# with its score.
function Write-WindowPoll([int]$n, [string]$what) {
  $wins = @(Get-TopWindows)
  $self = @(Get-SelfPids)
  $desc = @(Get-DescendantPids ([int]$script:LauncherPid))
  $mine = 0
  foreach ($w in $wins) { if ($self -contains $w.Pid) { $mine++ } }
  $best = Find-GameWindow
  $tail = 'nothing that looks like the game yet'
  if ($best) { $tail = (Describe-Window $best) }
  Write-Action 'wait' ('attempt ' + $n + ' for ' + $what + ': ' + $wins.Count + ' window(s) on screen, ' + $mine + ' skipped as our own, ' + $desc.Count + ' from the launcher; best candidate: ' + $tail)
}

function Dump-Windows([string]$why) {
  try {
    $self = @(Get-SelfPids)
    $wins = @(Get-TopWindows | Sort-Object -Property @{Expression = { $_.W * $_.Hh }} -Descending)
    Write-Action 'windows' ('what is on screen ' + $why + ' (' + $wins.Count + ' windows):')
    $n = 0
    foreach ($w in $wins) {
      $n = $n + 1
      if ($n -gt 10) { break }
      $mine = ''
      if ($self -contains $w.Pid) { $mine = '   <- this bot' }
      Write-Action 'windows' ('   pid ' + $w.Pid + '  ' + $w.Proc + '  class="' + $w.Class + '"  ' + $w.W + 'x' + $w.Hh + '  title="' + $w.Title + '"' + $mine)
    }
  } catch { Write-Detail ('window dump failed ' + $_) }
}

function Get-GameWindow($processId) {
  $wins = Get-ClientWindows $processId
  $cand = $wins | Where-Object { $_.Vis -and $_.W -gt 400 -and $_.Hh -gt 300 } | Sort-Object -Property @{Expression={$_.W * $_.Hh}} -Descending
  return ($cand | Select-Object -First 1)
}

# How much of an image is black, sampled on a grid. Used to tell a real capture from the
# black rectangle PrintWindow hands back for some DirectX windows.
function Get-BlackFraction($bmp) {
  $w = $bmp.Width; $h = $bmp.Height
  if ($w -le 0 -or $h -le 0) { return 1.0 }
  $black = 0; $n = 0
  for ($x = 0; $x -lt $w; $x += 12) {
    for ($y = 0; $y -lt $h; $y += 12) {
      $c = $bmp.GetPixel($x, $y)
      if ((($c.R + $c.G + $c.B) / 3) -lt 10) { $black++ }
      $n++
    }
  }
  if ($n -eq 0) { return 1.0 }
  return ($black / $n)
}

# One capture routine for the whole bot, and it does not accept a black rectangle as an
# answer. Three methods in order: PrintWindow with PW_RENDERFULLCONTENT (2), which renders
# DirectX content even when the window is covered; plain PrintWindow (0); and a copy of the
# screen, which only works while the window is visible and uncovered. Every caller gets the
# same bitmap plus which method produced it, so "can the bot see" is never a guess.
function Get-WindowBitmap($handle) {
  $r = New-Object W+RECT
  [void][W]::GetWindowRect($handle, [ref]$r)
  $w = [Math]::Max($r.R - $r.L, 1); $h = [Math]::Max($r.B - $r.T, 1)
  $chosen = $null
  $method = ''
  foreach ($m in @(@('PrintWindow with PW_RENDERFULLCONTENT', 2), @('plain PrintWindow', 0))) {
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $hdc = $g.GetHdc()
    try { [void][W]::PrintWindow($handle, $hdc, [uint32]$m[1]) } catch { }
    $g.ReleaseHdc($hdc); $g.Dispose()
    if ((Get-BlackFraction $bmp) -lt 0.97) { $chosen = $bmp; $method = $m[0]; break }
    $bmp.Dispose()
  }
  if (-not $chosen) {
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try { $g.CopyFromScreen($r.L, $r.T, 0, 0, (New-Object System.Drawing.Size $w, $h)) } catch { }
    $g.Dispose()
    $chosen = $bmp
    $method = 'a copy of the screen (the window has to stay visible for this one)'
  }
  $nonBlack = [int]((1.0 - (Get-BlackFraction $chosen)) * 100)
  $script:LastCapture = $method
  $script:LastCaptureNonBlack = $nonBlack
  return @{ Bitmap = $chosen; Method = $method; Width = $w; Height = $h; NonBlack = $nonBlack }
}

function Save-Shot($handle, $path) {
  $shot = Get-WindowBitmap $handle
  try { $shot.Bitmap.Save($path, [System.Drawing.Imaging.ImageFormat]::Png) }
  finally { $shot.Bitmap.Dispose() }
  Write-Action 'screen' ('captured ' + $shot.Width + 'x' + $shot.Height + ' with ' + $shot.Method + '; ' + $shot.NonBlack + '% of the image is not black')
  Write-Detail ('shot ' + $path + ' ' + $shot.Width + 'x' + $shot.Height + ' via ' + $shot.Method)
}

function Get-RegionSig($handle, $rx, $ry, $rw, $rh) {
  try {
    $shot = Get-WindowBitmap $handle
    $bmp = $shot.Bitmap
    try {
      $sum = [int64]0
      $x0 = [Math]::Max([int]$rx, 0); $y0 = [Math]::Max([int]$ry, 0)
      $x1 = [Math]::Min([int]($rx + $rw), $bmp.Width - 1); $y1 = [Math]::Min([int]($ry + $rh), $bmp.Height - 1)
      for ($y = $y0; $y -lt $y1; $y += 2) {
        for ($x = $x0; $x -lt $x1; $x += 2) {
          $px = $bmp.GetPixel($x, $y)
          $sum += ($px.R + 2 * $px.G + 3 * $px.B)
        }
      }
      return $sum
    } finally { $bmp.Dispose() }
  } catch { return [int64]0 }
}

function Save-SessionShot($handle, [string]$name) {
  if (-not $script:ShotDir) { return }
  Save-Shot $handle (Join-Path $script:ShotDir ($name + '.png'))
}

# Smaller picture for calibration runs, so a session zip stays sendable.
function Save-SessionShotJpeg($handle, [string]$name) {
  if (-not $script:ShotDir) { return }
  try {
    $r = New-Object W+RECT
    [void][W]::GetWindowRect($handle, [ref]$r)
    $w = [Math]::Max($r.R - $r.L, 1); $h = [Math]::Max($r.B - $r.T, 1)
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $hdc = $g.GetHdc()
    [void][W]::PrintWindow($handle, $hdc, 2)
    $g.ReleaseHdc($hdc); $g.Dispose()
    $path = Join-Path $script:ShotDir ($name + '.jpg')
    $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Jpeg)
    $bmp.Dispose()
    Write-Detail ('jpeg ' + $path + ' ' + $w + 'x' + $h)
  } catch { Write-Detail ('jpeg failed ' + $_) }
}

function Get-ShotSignature($handle) {
  $shot = Get-WindowBitmap $handle
  $bmp = $shot.Bitmap
  try {
    $sum = [int64]0
    $sx = [Math]::Max([int]($bmp.Width / 64), 1); $sy = [Math]::Max([int]($bmp.Height / 64), 1)
    for ($y = 0; $y -lt $bmp.Height; $y += $sy) {
      for ($x = 0; $x -lt $bmp.Width; $x += $sx) {
        $px = $bmp.GetPixel($x, $y)
        $sum += ($px.R + 2 * $px.G + 3 * $px.B)
      }
    }
    return $sum
  } finally { $bmp.Dispose() }
}

function Test-DisconnectBox($handle) {
  try {
    $r = New-Object W+RECT
    [void][W]::GetWindowRect($handle, [ref]$r)
    $w = [Math]::Max($r.R - $r.L, 1); $h = [Math]::Max($r.B - $r.T, 1)
    if ($w -le 405 -or $h -le 365) { return $false }
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $hdc = $g.GetHdc()
    [void][W]::PrintWindow($handle, $hdc, 2)
    $g.ReleaseHdc($hdc); $g.Dispose()
    $bx = 405; $by = 365
    if ($script:Window -and (Get-Command Resolve-Ui -ErrorAction SilentlyContinue)) {
      $pt = Resolve-Ui $script:Window 'box.confirm'
      $bx = $pt.x; $by = $pt.y
    }
    if ($bx -ge $w -or $by -ge $h) { $bmp.Dispose(); return $false }
    $px = $bmp.GetPixel($bx, $by)
    $bmp.Dispose()
    $isBox = ($px.R -gt 200 -and $px.G -gt 190 -and $px.B -gt 140)
    if ($isBox) { Write-Detail ('disconnect box pixel ' + $px.R + ',' + $px.G + ',' + $px.B) }
    return $isBox
  } catch { return $false }
}

# ---------------------------------------------------------------- input

function Set-Foreground($handle) {
  # Windows refuses SetForegroundWindow to a process that does not already own the
  # foreground, so this uses the thread-attach route as well, and says whether it worked.
  for ($i = 0; $i -lt 3; $i++) {
    if ([W]::ForceForeground($handle)) { return $true }
    Start-Sleep -Milliseconds 400
  }
  return $false
}

# Names the window that really has the focus, so a refused foreground is not a mystery.
function Describe-Foreground {
  try {
    $fg = [W]::GetForegroundWindow()
    foreach ($w in @(Get-TopWindows)) { if ($w.H -eq $fg) { return (Describe-Window $w) } }
    return ('hwnd ' + $fg.ToString() + ', which is not one of the top-level windows on screen')
  } catch { return 'a window that could not be read' }
}

# Brings the game window forward and refuses to go on unless it really has the focus:
# keystrokes go to whatever window is focused, not to a handle we name.
function Assert-Foreground([string]$why) {
  if (Set-Foreground $script:MainWindow) { return $true }
  Write-Action 'focus' ('the game window would not take the focus before ' + $why + '; the window that has it is ' + (Describe-Foreground))
  return $false
}

# Window-relative point to the client area of the window, which is what a posted mouse
# message uses. On a window with a frame the two differ by the frame thickness.
function Get-ClientPoint($h, [int]$x, [int]$y) {
  $r = Get-Rect $h
  $p = New-Object W+POINT
  $p.X = [int]($r.L + $x)
  $p.Y = [int]($r.T + $y)
  [void][W]::ScreenToClient($h, [ref]$p)
  return @{ x = $p.X; y = $p.Y }
}

# Window-relative -> client -> screen. The client area is inset from the window rect by the
# border and title bar, so adding the window origin to a window-relative point lands high by
# exactly that inset. Every physical click goes through here so the arithmetic is in the log.
function Get-ScreenPoint($h, [int]$x, [int]$y) {
  $c = Get-ClientPoint $h $x $y
  $p = New-Object W+POINT
  $p.X = [int]$c.x
  $p.Y = [int]$c.y
  [void][W]::ClientToScreen($h, [ref]$p)
  return @{ x = $p.X; y = $p.Y; cx = $c.x; cy = $c.y }
}

# A click at an absolute screen point: the cursor moves there, then the button goes down and up.
function Invoke-ScreenClick([int]$x, [int]$y, [string]$why, [int]$settleMs = 500) {
  [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point($x, $y)
  Start-Sleep -Milliseconds $settleMs
  [W]::mouse_event(0x0002, 0, 0, 0, 0)
  Start-Sleep -Milliseconds 120
  [W]::mouse_event(0x0004, 0, 0, 0, 0)
  Write-Detail ('screen click ' + $x + ',' + $y + ' because ' + $why)
}

function Invoke-ClientClick($rect, [int]$x, [int]$y, [string]$why, [int]$settleMs = 500) {
  [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point(([int]$rect.L + $x), ([int]$rect.T + $y))
  Start-Sleep -Milliseconds $settleMs
  [W]::mouse_event(0x0002, 0, 0, 0, 0)
  Start-Sleep -Milliseconds 150
  [W]::mouse_event(0x0004, 0, 0, 0, 0)
  Write-Detail ('click client ' + $x + ',' + $y + ' because ' + $why)
}

function Invoke-ClientKey([int]$vk, [string]$why) {
  [W]::Key([uint16]$vk)
  Write-Detail ('key vk=' + $vk + ' because ' + $why)
}

# Reads a slider row of the Auto-Potion dialog from the client's own pixels: the bright
# run along the row gives the track's start and end, the dark gap inside it is the handle,
# and the handle's position between those bounds gives the percentage. Nothing is written
# to the slider.
function Measure-SliderRow($handle, [int]$rowY, [int]$xFrom, [int]$xTo) {
  try {
    $r = New-Object W+RECT
    [void][W]::GetWindowRect($handle, [ref]$r)
    $w = [Math]::Max($r.R - $r.L, 1); $h = [Math]::Max($r.B - $r.T, 1)
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $hdc = $g.GetHdc()
    [void][W]::PrintWindow($handle, $hdc, 2)
    $g.ReleaseHdc($hdc); $g.Dispose()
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
      $d = $xs[$i] - $xs[$i - 1]
      if ($d -gt $best -and $d -ge 5) { $best = $d; $gapStart = $xs[$i - 1]; $gapEnd = $xs[$i] }
    }
    if ($best -eq 0) { return ('row=' + $rowY + ' start=' + $start + ' end=' + $end + ' no-handle-gap') }
    $handleX = [int](($gapStart + $gapEnd) / 2)
    $pct = [Math]::Round((($handleX - $start) / [double]($end - $start)) * 100, 1)
    return ('row=' + $rowY + ' start=' + $start + ' end=' + $end + ' handle=' + $handleX + ' pct=' + $pct)
  } catch { return ('row=' + $rowY + ' error ' + $_) }
}

# ---------------------------------------------------------------- system

function Get-GameSocket($processId) {
  try {
    $c = Get-NetTCPConnection -OwningProcess $processId -ErrorAction SilentlyContinue | Where-Object { $_.RemotePort -gt 0 -and $_.RemotePort -ne 443 }
    if (-not $c) { return 'none' }
    return ((@($c) | ForEach-Object { '' + $_.RemoteAddress + ':' + $_.RemotePort + '=' + $_.State }) -join ',')
  } catch { return 'unknown' }
}

# True when the bottom strip of the window shows a red status line, which is how the
# client reports a refused connection on the login screen. No OCR: it looks for the colour.
function Test-RedStatusLine($handle) {
  try {
    $r = New-Object W+RECT
    [void][W]::GetWindowRect($handle, [ref]$r)
    $w = [Math]::Max($r.R - $r.L, 1); $h = [Math]::Max($r.B - $r.T, 1)
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $hdc = $g.GetHdc()
    [void][W]::PrintWindow($handle, $hdc, 2)
    $g.ReleaseHdc($hdc); $g.Dispose()
    $red = 0
    $y0 = [int]($h * 0.86); $y1 = [int]($h * 0.99)
    $x0 = [int]($w * 0.08); $x1 = [int]($w * 0.92)
    for ($y = $y0; $y -lt $y1; $y += 2) {
      for ($x = $x0; $x -lt $x1; $x += 2) {
        $c = $bmp.GetPixel($x, $y)
        if ($c.R -gt 130 -and $c.G -lt 90 -and $c.B -lt 90) { $red = $red + 1 }
      }
    }
    $bmp.Dispose()
    Write-Detail ('red status pixels ' + $red)
    return ($red -gt 25)
  } catch { return $false }
}

# Looks in the client's own recent log files for a line containing the given text.
function Find-ClientLogText([string]$root, [string]$needle) {
  try {
    $cut = (Get-Date).AddMinutes(-20)
    $files = Get-ChildItem $root -Recurse -Include '*.log','*.txt' -File -ErrorAction SilentlyContinue |
             Where-Object { $_.LastWriteTime -gt $cut -and $_.Length -lt 20000000 } | Select-Object -First 12
    foreach ($f in $files) {
      $hit = Select-String -Path $f.FullName -Pattern $needle -SimpleMatch -ErrorAction SilentlyContinue | Select-Object -First 1
      if ($hit) { return ($hit.Line.Trim()) }
    }
  } catch { }
  return ''
}

# The bot calls this name; keep it as the short form of the socket state helper.
function Get-Sock($processId) { return (Get-GameSocket $processId) }

function Get-ClientGeometry($win) {
  return ('' + $win.W + 'x' + $win.Hh + ' class=' + $win.Class + ' title=' + $win.Title)
}
