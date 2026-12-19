# esro-redirect.ps1 - catching the client's connection at the network layer.
#
# The client decides for itself where the server is; the address is in no file we can find.
# So instead of pointing the client somewhere, this sits between the machine and the wire:
# WinDivert, a signed Windows packet filter, hands us the client's packets before they are
# sent, we rewrite the address to our own relay on 127.0.0.1, and we rewrite the relay's
# answers back so they look like they came from the server. The client is not touched, no
# file in the game folder changes, and nothing is patched.
#
# The sequence numbers are the reason this can be simple: we do not translate them. The
# client's SYN is delivered to the loopback stack with its original sequence number, so the
# kernel's listener is already in the client's sequence space, and its own initial sequence
# number goes back to the client unchanged. Only the four address fields move, in both
# directions, and the checksums are recomputed after each rewrite.
#
# Three modes, all off unless the config says otherwise:
#   off      nothing runs
#   sniff    packets are copied to us and still delivered. Proves the driver loads, the
#            filter matches, and the parser sees the same bytes the capture path saw, with
#            no chance of breaking the client's connection. Also logs every TCP flow any
#            process opens, which is how we find out where the client learns the address.
#   redirect the packets are taken, rewritten and put back as described above, and the
#            relay (esro-relay.ps1) owns both ends.
#
# Nothing here reads or writes the game's memory, and nothing is installed until the mode
# is turned on. Removal: close the bot (the driver unloads at the next reboot) or run
# EsroBot.exe --remove-driver.

$script:EsroRedirectSource = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;

public class Pkt {
  public int IpLen, TcpOff, PayloadOff, PayloadLen;
  public uint SrcIp, DstIp;
  public ushort SrcPort, DstPort;
  public uint Seq, Ack;
  public byte Flags;

  public static uint Ip4(byte[] p, int o) { return ((uint)p[o] << 24) | ((uint)p[o + 1] << 16) | ((uint)p[o + 2] << 8) | p[o + 3]; }
  public static void PutIp4(byte[] p, int o, uint v) { p[o] = (byte)(v >> 24); p[o + 1] = (byte)(v >> 16); p[o + 2] = (byte)(v >> 8); p[o + 3] = (byte)v; }
  public static ushort U16(byte[] p, int o) { return (ushort)((p[o] << 8) | p[o + 1]); }
  public static void PutU16(byte[] p, int o, ushort v) { p[o] = (byte)(v >> 8); p[o + 1] = (byte)v; }
  public static uint U32(byte[] p, int o) { return ((uint)p[o] << 24) | ((uint)p[o + 1] << 16) | ((uint)p[o + 2] << 8) | p[o + 3]; }
  public static void PutU32(byte[] p, int o, uint v) { p[o] = (byte)(v >> 24); p[o + 1] = (byte)(v >> 16); p[o + 2] = (byte)(v >> 8); p[o + 3] = (byte)v; }

  // Returns false for anything that is not a whole IPv4 TCP segment (IPv6, fragments,
  // short or malformed headers) - the caller puts those back untouched.
  public static bool TryParse(byte[] p, int len, out Pkt k) {
    k = null;
    if (len < 40) return false;
    if ((p[0] >> 4) != 4) return false;
    int ihl = (p[0] & 0x0f) * 4;
    if (ihl < 20 || len < ihl + 20) return false;
    if (p[9] != 6) return false;
    int total = U16(p, 2);
    if (total < ihl + 20 || total > len) return false;
    if ((p[6] & 0x20) != 0) return false;                 // MF set: fragmented
    if ((U16(p, 6) & 0x1fff) != 0) return false;          // fragment offset not zero
    int dataOff = (p[ihl + 12] >> 4) * 4;
    if (dataOff < 20 || ihl + dataOff > total) return false;

    var q = new Pkt();
    q.IpLen = total;
    q.TcpOff = ihl;
    q.SrcIp = Ip4(p, 12);
    q.DstIp = Ip4(p, 16);
    q.SrcPort = U16(p, ihl);
    q.DstPort = U16(p, ihl + 2);
    q.Seq = U32(p, ihl + 4);
    q.Ack = U32(p, ihl + 8);
    q.Flags = p[ihl + 13];
    q.PayloadOff = ihl + dataOff;
    q.PayloadLen = total - q.PayloadOff;
    k = q;
    return true;
  }

  public byte[] Payload(byte[] p) {
    var b = new byte[PayloadLen];
    if (PayloadLen > 0) Array.Copy(p, PayloadOff, b, 0, PayloadLen);
    return b;
  }

  // Only the four address fields move. Sequence and acknowledgement numbers stay exactly as
  // the sender wrote them, which is what keeps the two stacks in the same sequence space.
  public void Rewrite(byte[] p, uint srcIp, ushort srcPort, uint dstIp, ushort dstPort) {
    PutIp4(p, 12, srcIp);
    PutIp4(p, 16, dstIp);
    PutU16(p, TcpOff, srcPort);
    PutU16(p, TcpOff + 2, dstPort);
    SrcIp = srcIp; DstIp = dstIp; SrcPort = srcPort; DstPort = dstPort;
    FixChecksums(p);
  }

  public void FixChecksums(byte[] p) {
    int ihl = TcpOff;
    p[10] = 0; p[11] = 0;
    PutU16(p, 10, Fold(Sum(p, 0, ihl, 0)));
    int tcpLen = IpLen - ihl;
    p[ihl + 16] = 0; p[ihl + 17] = 0;
    uint seed = ((SrcIp >> 16) & 0xffff) + (SrcIp & 0xffff) + ((DstIp >> 16) & 0xffff) + (DstIp & 0xffff) + 6 + (uint)tcpLen;
    PutU16(p, ihl + 16, Fold(Sum(p, ihl, tcpLen, seed)));
  }

  public static uint Sum(byte[] p, int off, int len, uint seed) {
    uint s = seed;
    int i = off, end = off + len;
    for (; i + 1 < end; i += 2) s += (uint)((p[i] << 8) | p[i + 1]);
    if (i < end) s += (uint)(p[i] << 8);
    return s;
  }

  public static ushort Fold(uint s) {
    while ((s >> 16) != 0) s = (s & 0xffff) + (s >> 16);
    return (ushort)(~s & 0xffff);
  }

  public static bool ChecksumsOk(byte[] p, int len) {
    Pkt k;
    if (!TryParse(p, len, out k)) return false;
    if (Fold(Sum(p, 0, k.TcpOff, 0)) != 0) return false;
    uint seed = ((k.SrcIp >> 16) & 0xffff) + (k.SrcIp & 0xffff) + ((k.DstIp >> 16) & 0xffff) + (k.DstIp & 0xffff) + 6 + (uint)(k.IpLen - k.TcpOff);
    return Fold(Sum(p, k.TcpOff, k.IpLen - k.TcpOff, seed)) == 0;
  }

  public string Describe() {
    return "tcp " + IpText(SrcIp) + ":" + SrcPort + " -> " + IpText(DstIp) + ":" + DstPort +
      " seq " + Seq + " ack " + Ack + " flags 0x" + Flags.ToString("x2") + " payload " + PayloadLen;
  }

  public static string IpText(uint v) {
    return ((v >> 24) & 0xff) + "." + ((v >> 16) & 0xff) + "." + ((v >> 8) & 0xff) + "." + (v & 0xff);
  }

  public static uint IpNum(string s) {
    var parts = s.Split('.');
    if (parts.Length != 4) throw new ArgumentException("not an IPv4 address: " + s);
    uint v = 0;
    for (int i = 0; i < 4; i++) v = (v << 8) | (uint)(byte.Parse(parts[i]));
    return v;
  }
}

public class EsroRedirect {
  // WINDIVERT_ADDRESS in 2.2 is 80 bytes: 8 timestamp, 4 flag bytes, 4 reserved, then the
  // 64-byte union. Only a few fields are read here and they are read by offset, so the
  // struct does not have to be reproduced exactly.
  const int ALayer = 8, AEvent = 9, ABits = 10, AIfIdx = 16, ASubIfIdx = 20;
  const int AProcId = 32, ALocalAddr = 36, ARemoteAddr = 52, ALocalPort = 68, ARemotePort = 70;
  const byte BOutbound = 0x02, BLoopback = 0x04, BIPv6 = 0x10;

  const int LayerNetwork = 0, LayerFlow = 1;
  const ulong FlagSniff = 0x0001;
  const int ShutdownRecv = 1;

  [DllImport("kernel32", SetLastError = true, CharSet = CharSet.Unicode)]
  static extern IntPtr LoadLibrary(string path);
  [DllImport("WinDivert.dll", CallingConvention = CallingConvention.Cdecl, SetLastError = true)]
  static extern IntPtr WinDivertOpen([MarshalAs(UnmanagedType.LPStr)] string filter, int layer, short priority, ulong flags);
  [DllImport("WinDivert.dll", CallingConvention = CallingConvention.Cdecl, SetLastError = true)]
  static extern bool WinDivertRecv(IntPtr handle, byte[] packet, uint packetLen, out uint recvLen, byte[] addr);
  [DllImport("WinDivert.dll", CallingConvention = CallingConvention.Cdecl, SetLastError = true)]
  static extern bool WinDivertSend(IntPtr handle, byte[] packet, uint packetLen, out uint sendLen, byte[] addr);
  [DllImport("WinDivert.dll", CallingConvention = CallingConvention.Cdecl, SetLastError = true)]
  static extern bool WinDivertShutdown(IntPtr handle, int how);
  [DllImport("WinDivert.dll", CallingConvention = CallingConvention.Cdecl, SetLastError = true)]
  static extern bool WinDivertClose(IntPtr handle);

  class Flow {
    public int ClientPort; public uint ClientIp, IfIdx, SubIfIdx;
    public uint NextUp, NextDown; public bool UpStarted, DownStarted;
    public long Up, Down; public string Started;
  }

  object gate = new object();
  Dictionary<int, Flow> flows = new Dictionary<int, Flow>();
  IntPtr hOut, hLoop, hFlow;
  Thread tOut, tLoop, tFlow;
  volatile bool running;
  public string Error = "", Mode = "off", FilterOut = "", FilterLoop = "";
  public long SeenOut, SeenLoop, Rewritten, Reinjected, Dropped, UpBytes, DownBytes, Gaps, FlowEvents, RstSeen;
  public uint ServerIp; public int ServerPort, ListenPort, RelayPort;
  public List<string> Events = new List<string>();

  public bool Running { get { return running; } }
  public long Flows { get { lock (gate) { return flows.Count; } } }

  public static string LoadDll(string path) {
    IntPtr h = LoadLibrary(path);
    if (h == IntPtr.Zero) return "LoadLibrary failed for " + path + " (" + Marshal.GetLastWin32Error() + ")";
    return "";
  }

  void Note(string s) {
    lock (gate) {
      if (Events.Count > 400) Events.RemoveRange(0, 200);
      Events.Add(DateTime.Now.ToString("HH:mm:ss") + "  " + s);
    }
  }

  public string[] DrainEvents() {
    lock (gate) {
      var a = Events.ToArray();
      Events.Clear();
      return a;
    }
  }

  // Opens the driver with a filter that matches nothing and closes it again. This is the
  // cheapest possible proof that the driver loads on this machine.
  public static string Probe() {
    IntPtr h = WinDivertOpen("tcp and tcp.DstPort == 1 and tcp.SrcPort == 1", LayerNetwork, 0, 0);
    if (h == new IntPtr(-1)) {
      int e = Marshal.GetLastWin32Error();
      return "WinDivert could not open (" + e + ": " + Why(e) + ")";
    }
    WinDivertClose(h);
    return "";
  }

  public static string Why(int e) {
    switch (e) {
      case 2: return "driver files not found";
      case 5: return "not running as administrator";
      case 87: return "the filter expression was rejected";
      case 577: return "the driver is not validly signed";
      case 654: return "a different WinDivert version is already loaded";
      case 1060: return "the driver is not installed";
      case 1275: return "blocked by security software or an unsupported environment";
      case 1753: return "the Base Filtering Engine service is disabled";
      default: return "unexpected error";
    }
  }

  public void StartSniff(string serverIpText, int serverPort, bool watchFlows) {
    ServerIp = Pkt.IpNum(serverIpText);
    ServerPort = serverPort;
    Mode = "sniff";
    string s = Pkt.IpText(ServerIp);
    FilterOut = "tcp and ((ip.DstAddr == " + s + " and tcp.DstPort == " + serverPort + ") or (ip.SrcAddr == " + s + " and tcp.SrcPort == " + serverPort + "))";
    hOut = WinDivertOpen(FilterOut, LayerNetwork, 0, FlagSniff);
    if (hOut == new IntPtr(-1)) { Error = "open (sniff): " + Why(Marshal.GetLastWin32Error()); return; }
    running = true;
    tOut = new Thread(LoopSniff); tOut.IsBackground = true; tOut.Start();
    if (watchFlows) {
      hFlow = WinDivertOpen("tcp", LayerFlow, 0, 0);
      if (hFlow == new IntPtr(-1)) Note("flow watch could not open: " + Why(Marshal.GetLastWin32Error()));
      else { tFlow = new Thread(LoopFlow); tFlow.IsBackground = true; tFlow.Start(); }
    }
    Note("sniffing " + s + ":" + serverPort + " (packets are copied, nothing is changed)");
  }

  public void StartRedirect(string serverIpText, int serverPort, int listenPort, int relayPort, bool watchFlows) {
    ServerIp = Pkt.IpNum(serverIpText);
    ServerPort = serverPort; ListenPort = listenPort; RelayPort = relayPort;
    Mode = "redirect";
    string s = Pkt.IpText(ServerIp);
    // The relay's own connection to the server must not be caught by this filter, or it
    // would be redirected into itself. It is pinned to RelayPort so it can be excluded.
    FilterOut = "outbound and tcp and ip.DstAddr == " + s + " and tcp.DstPort == " + serverPort +
      " and tcp.SrcPort != " + relayPort;
    FilterLoop = "loopback and tcp and ip.SrcAddr == 127.0.0.1 and tcp.SrcPort == " + listenPort;
    hOut = WinDivertOpen(FilterOut, LayerNetwork, 0, 0);
    if (hOut == new IntPtr(-1)) { Error = "open (outbound): " + Why(Marshal.GetLastWin32Error()); return; }
    hLoop = WinDivertOpen(FilterLoop, LayerNetwork, 0, 0);
    if (hLoop == new IntPtr(-1)) {
      Error = "open (loopback): " + Why(Marshal.GetLastWin32Error());
      WinDivertClose(hOut); hOut = IntPtr.Zero; return;
    }
    running = true;
    tOut = new Thread(LoopOutbound); tOut.IsBackground = true; tOut.Start();
    tLoop = new Thread(LoopLoopback); tLoop.IsBackground = true; tLoop.Start();
    if (watchFlows) {
      hFlow = WinDivertOpen("tcp", LayerFlow, 0, 0);
      if (hFlow == new IntPtr(-1)) Note("flow watch could not open: " + Why(Marshal.GetLastWin32Error()));
      else { tFlow = new Thread(LoopFlow); tFlow.IsBackground = true; tFlow.Start(); }
    }
    Note("redirecting " + s + ":" + serverPort + " through 127.0.0.1:" + listenPort + " (relay dials out from port " + relayPort + ")");
  }

  public void Stop() {
    running = false;
    try { if (hOut != IntPtr.Zero) WinDivertShutdown(hOut, ShutdownRecv); } catch { }
    try { if (hLoop != IntPtr.Zero) WinDivertShutdown(hLoop, ShutdownRecv); } catch { }
    try { if (hFlow != IntPtr.Zero) WinDivertShutdown(hFlow, ShutdownRecv); } catch { }
    Thread.Sleep(60);
    try { if (hOut != IntPtr.Zero) WinDivertClose(hOut); } catch { }
    try { if (hLoop != IntPtr.Zero) WinDivertClose(hLoop); } catch { }
    try { if (hFlow != IntPtr.Zero) WinDivertClose(hFlow); } catch { }
    hOut = hLoop = hFlow = IntPtr.Zero;
  }

  static bool Outbound(byte[] a) { return (a[ABits] & BOutbound) != 0; }
  static void SetOutbound(byte[] a, bool v) { if (v) a[ABits] |= BOutbound; else a[ABits] = (byte)(a[ABits] & ~BOutbound); }
  static void SetLoopback(byte[] a, bool v) { if (v) a[ABits] |= BLoopback; else a[ABits] = (byte)(a[ABits] & ~BLoopback); }
  static uint IfIdx(byte[] a) { return Pkt.U32(a, AIfIdx); }
  static void SetIfIdx(byte[] a, uint v) { Pkt.PutU32(a, AIfIdx, v); }
  static void SetSubIfIdx(byte[] a, uint v) { Pkt.PutU32(a, ASubIfIdx, v); }

  Flow FlowFor(Pkt k, byte[] addr) {
    lock (gate) {
      Flow f;
      if (flows.TryGetValue(k.SrcPort, out f)) return f;
      f = new Flow();
      f.ClientPort = k.SrcPort; f.ClientIp = k.SrcIp;
      f.IfIdx = IfIdx(addr); f.SubIfIdx = Pkt.U32(addr, ASubIfIdx);
      f.Started = DateTime.Now.ToString("HH:mm:ss");
      flows[k.SrcPort] = f;
      Note("new flow " + Pkt.IpText(k.SrcIp) + ":" + k.SrcPort + " -> " + Pkt.IpText(ServerIp) + ":" + ServerPort);
      return f;
    }
  }

  // Hands payload bytes to the same parser the capture path uses, in order, once each.
  void Feed(Pkt k, byte[] pkt, bool fromClient) {
    if (k.PayloadLen <= 0) return;
    Flow f;
    lock (gate) { if (!flows.TryGetValue(fromClient ? k.SrcPort : k.DstPort, out f)) return; }
    uint expect;
    bool started;
    lock (gate) { expect = fromClient ? f.NextUp : f.NextDown; started = fromClient ? f.UpStarted : f.DownStarted; }
    int skip = 0;
    if (!started) {
      expect = k.Seq; skip = 0;
      lock (gate) { if (fromClient) f.UpStarted = true; else f.DownStarted = true; }
    } else if (k.Seq != expect) {
      if (k.Seq < expect) {
        skip = (int)(expect - k.Seq);
        if (skip >= k.PayloadLen) return;                 // pure retransmission
      } else {
        Gaps++;
        skip = 0;
        Note("gap of " + (k.Seq - expect) + " bytes on " + (fromClient ? "the client's" : "the server's") + " stream");
      }
    }
    int n = k.PayloadLen - skip;
    var data = new byte[n];
    Array.Copy(pkt, k.PayloadOff + skip, data, 0, n);
    EsroNet.FeedRelay(data, n, fromClient);
    lock (gate) {
      if (fromClient) { f.NextUp = k.Seq + (uint)k.PayloadLen; f.Up += n; UpBytes += n; }
      else { f.NextDown = k.Seq + (uint)k.PayloadLen; f.Down += n; DownBytes += n; }
    }
  }

  void LoopSniff() {
    var pkt = new byte[65535]; var addr = new byte[80]; uint n;
    while (running) {
      if (!WinDivertRecv(hOut, pkt, (uint)pkt.Length, out n, addr)) {
        if (!running) break;
        int e = Marshal.GetLastWin32Error();
        if (e == 995) break;
        Error = "recv: " + Why(e); Thread.Sleep(20); continue;
      }
      SeenOut++;
      Pkt k;
      if (!Pkt.TryParse(pkt, (int)n, out k)) continue;
      Feed(k, pkt, Outbound(addr));
    }
  }

  void LoopOutbound() {
    var pkt = new byte[65535]; var addr = new byte[80]; uint n, sent;
    var toLoop = new byte[80];
    while (running) {
      if (!WinDivertRecv(hOut, pkt, (uint)pkt.Length, out n, addr)) {
        if (!running) break;
        int e = Marshal.GetLastWin32Error();
        if (e == 995) break;
        Error = "recv out: " + Why(e); Thread.Sleep(20); continue;
      }
      SeenOut++;
      Pkt k;
      if (!Pkt.TryParse(pkt, (int)n, out k)) { WinDivertSend(hOut, pkt, n, out sent, addr); continue; }
      Flow f = FlowFor(k, addr);
      if ((k.Flags & 0x04) != 0) RstSeen++;                // RST from the client
      Feed(k, pkt, true);
      k.Rewrite(pkt, 0x7f000001, k.SrcPort, 0x7f000001, (ushort)ListenPort);
      Array.Copy(addr, toLoop, 80);
      SetLoopback(toLoop, true);
      SetOutbound(toLoop, true);
      SetIfIdx(toLoop, 1); SetSubIfIdx(toLoop, 0);
      if (WinDivertSend(hOut, pkt, n, out sent, toLoop)) { Rewritten++; Reinjected++; }
      else { Dropped++; Note("reinject failed: " + Why(Marshal.GetLastWin32Error())); }
    }
  }

  void LoopLoopback() {
    var pkt = new byte[65535]; var addr = new byte[80]; uint n, sent;
    var toClient = new byte[80];
    while (running) {
      if (!WinDivertRecv(hLoop, pkt, (uint)pkt.Length, out n, addr)) {
        if (!running) break;
        int e = Marshal.GetLastWin32Error();
        if (e == 995) break;
        Error = "recv loop: " + Why(e); Thread.Sleep(20); continue;
      }
      SeenLoop++;
      Pkt k;
      if (!Pkt.TryParse(pkt, (int)n, out k)) { WinDivertSend(hLoop, pkt, n, out sent, addr); continue; }
      Flow f;
      lock (gate) { flows.TryGetValue(k.DstPort, out f); }
      if (f == null) { Dropped++; continue; }
      if ((k.Flags & 0x04) != 0) RstSeen++;
      Feed(k, pkt, false);
      k.Rewrite(pkt, ServerIp, (ushort)ServerPort, f.ClientIp, (ushort)f.ClientPort);
      Array.Copy(addr, toClient, 80);
      SetLoopback(toClient, false);
      SetOutbound(toClient, false);
      SetIfIdx(toClient, f.IfIdx); SetSubIfIdx(toClient, f.SubIfIdx);
      if (WinDivertSend(hLoop, pkt, n, out sent, toClient)) Reinjected++;
      else { Dropped++; Note("deliver failed: " + Why(Marshal.GetLastWin32Error())); }
    }
  }

  void LoopFlow() {
    var pkt = new byte[65535]; var addr = new byte[80]; uint n;
    while (running) {
      if (!WinDivertRecv(hFlow, pkt, (uint)pkt.Length, out n, addr)) {
        if (!running) break;
        if (Marshal.GetLastWin32Error() == 995) break;
        Thread.Sleep(20); continue;
      }
      if (addr[AEvent] != 1) continue;                     // FLOW_ESTABLISHED
      if ((addr[ABits] & BIPv6) != 0) continue;
      FlowEvents++;
      uint pid = Pkt.U32(addr, AProcId);
      string local = Pkt.IpText(Pkt.Ip4(addr, ALocalAddr)) + ":" + Pkt.U16(addr, ALocalPort);
      string remote = Pkt.IpText(Pkt.Ip4(addr, ARemoteAddr)) + ":" + Pkt.U16(addr, ARemotePort);
      Note("flow pid " + pid + "  " + local + " -> " + remote);
    }
  }

  public string Status() {
    if (Mode == "off") return "redirect off";
    if (Error.Length > 0) return "redirect " + Mode + " failed: " + Error;
    if (Mode == "sniff")
      return "sniffing " + Pkt.IpText(ServerIp) + ":" + ServerPort + ": " + SeenOut + " packet(s), " +
        UpBytes + " bytes from the client, " + DownBytes + " bytes from the server" +
        (FlowEvents > 0 ? ", " + FlowEvents + " flow(s) seen" : "") + (Gaps > 0 ? ", " + Gaps + " gap(s)" : "");
    return "redirecting " + Pkt.IpText(ServerIp) + ":" + ServerPort + " via 127.0.0.1:" + ListenPort + ": " +
      Flows + " flow(s), " + Rewritten + " packet(s) rewritten, " + Reinjected + " delivered, " +
      UpBytes + " bytes up, " + DownBytes + " bytes down" +
      (Dropped > 0 ? ", " + Dropped + " dropped" : "") + (RstSeen > 0 ? ", " + RstSeen + " reset(s)" : "") +
      (Gaps > 0 ? ", " + Gaps + " gap(s)" : "");
  }
}
'@

function Get-EsroRedirectDir {
  Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'EsroBot\windivert'
}

# The two driver files travel inside the exe. They are unpacked next to each other, because
# WinDivert looks for its .sys beside its .dll, and the .dll is then loaded by full path so
# nothing else on the machine can be picked up instead.
function Initialize-EsroRedirect {
  param([string]$Hint)
  $dir = Get-EsroRedirectDir
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $asm = [System.Reflection.Assembly]::GetEntryAssembly()
  if (-not $asm) { $asm = [System.Reflection.Assembly]::GetExecutingAssembly() }
  foreach ($n in @('WinDivert.dll', 'WinDivert64.sys', 'windivertctl.exe')) {
    $dest = Join-Path $dir $n
    $stream = $null
    try { $stream = $asm.GetManifestResourceStream('EsroBot.' + $n) } catch { }
    if ($stream) {
      $need = (-not (Test-Path $dest)) -or ((Get-Item $dest).Length -ne $stream.Length)
      if ($need) {
        $fs = [System.IO.File]::Create($dest)
        $stream.CopyTo($fs)
        $fs.Close()
      }
      $stream.Close()
    } elseif (-not (Test-Path $dest)) {
      foreach ($cand in @((Join-Path $Hint $n), (Join-Path $PSScriptRoot ('driver\' + $n)), (Join-Path (Split-Path $PSScriptRoot) ('driver\' + $n)))) {
        if ($cand -and (Test-Path $cand)) { Copy-Item $cand $dest -Force; break }
      }
    }
  }
  $dll = Join-Path $dir 'WinDivert.dll'
  if (-not (Test-Path $dll)) { throw 'WinDivert.dll is not available next to the bot and is not inside it' }
  return $dir
}

function Start-EsroRedirect {
  param(
    [ValidateSet('sniff', 'redirect')][string]$Mode = 'sniff',
    [string]$ServerHost,
    [int]$ServerPort = 18017,
    [int]$ListenPort = 18017,
    [int]$RelayPort = 18019,
    [switch]$WatchFlows,
    [string]$Hint
  )
  if (-not $script:Redirect) {
    if (-not ('EsroNet' -as [type])) { Initialize-EsroNet }
    $dir = Initialize-EsroRedirect -Hint $Hint
    $loadError = [EsroRedirect]::LoadDll((Join-Path $dir 'WinDivert.dll'))
    if ($loadError) { return 'the packet filter library would not load: ' + $loadError }
    $script:Redirect = New-Object EsroRedirect
  }
  $ip = $ServerHost
  if ($ip -notmatch '^\d+\.\d+\.\d+\.\d+$') {
    $resolved = [System.Net.Dns]::GetHostAddresses($ServerHost) | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | Select-Object -First 1
    if (-not $resolved) { return ('the server name ' + $ServerHost + ' did not resolve to an IPv4 address') }
    $ip = $resolved.ToString()
  }
  if ($Mode -eq 'sniff') { $script:Redirect.StartSniff($ip, $ServerPort, [bool]$WatchFlows) }
  else { $script:Redirect.StartRedirect($ip, $ServerPort, $ListenPort, $RelayPort, [bool]$WatchFlows) }
  return $script:Redirect.Status()
}

function Stop-EsroRedirect {
  if ($script:Redirect) {
    $status = $script:Redirect.Status()
    $script:Redirect.Stop()
    return $status
  }
  return ''
}

function Get-EsroRedirectEvents {
  if ($script:Redirect) { return $script:Redirect.DrainEvents() }
  return @()
}

function Get-EsroRedirectStatus {
  if ($script:Redirect) { return $script:Redirect.Status() }
  return 'redirect off'
}
