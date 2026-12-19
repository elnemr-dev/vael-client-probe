# esro-net.ps1 - reading the game's own network traffic.
#
# What this is: the client holds one TCP connection to the server. A raw socket in the bot
# process (it runs elevated) sees a copy of every packet on that connection, in both
# directions, without opening the game's process, without a driver, and without touching the
# game's memory. From those bytes we rebuild the frame stream and read:
#
#   0x7021  client -> server, the move request the client sends: region, x, y
#   0xb021  server -> client, an entity standing somewhere: id, kind, region, x, y
#
# Our own character is the entity the server echoes back at the coordinates we just asked
# for. That is the attribution, and the log prints the two numbers side by side with the
# millisecond gap between them so a mismatch is visible instead of hidden.
#
# Frame layout, measured on the captures in docs/ and confirmed by frames that sit next to
# each other in one TCP segment (a 0x30bf followed by a clean 0xb021):
#   [u16 length][u16 opcode][2 bytes, 00 00 in every frame seen][payload of length bytes]
# so a frame is (length + 6) bytes on the wire, and the body after the opcode is length + 2.
#
# Nothing here writes to the game, the account, or the server. It reads.

$script:EsroNetSource = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public class EsroNet {
  class Ent {
    public uint Id; public byte Kind; public ushort Region; public short X; public short Y;
    public DateTime Seen; public int Updates;
  }

  object gate = new object();
  Dictionary<uint, Ent> ents = new Dictionary<uint, Ent>();
  List<string> events = new List<string>();

  Socket sock;
  Thread th;
  volatile bool run;
  string localIp; int localPort; string remoteIp; int remotePort;

  public long Packets, Bytes, Frames, OutPkts, InPkts, Unknown, Desync, Resync;
  public long WorldFrames;   // frames that only exist once a character is in the world
  public long AttacksSeen;
  public uint LastAttackTarget;
  public uint LastAttackSkill;
  public int LastAttackSeq;
  public string Error = "";
  public bool Started;

  public uint OwnId;
  public ushort OwnRegion;
  public short OwnX, OwnY;
  public bool OwnKnown;

  bool pend; ushort pReg; short pX, pY; DateTime pAt; long pendOk, pendMiss, superseded;
  DateTime lastPkt = DateTime.MinValue;
  DateTime lastNear = DateTime.MinValue;
  int nearEveryMs = 2000;
  long expired;
  bool warnedQuiet;

  List<byte> up = new List<byte>(); uint upNext; bool upInit;
  List<byte> down = new List<byte>(); uint downNext; bool downInit;

  public long OwnOk { get { return pendOk; } }
  public long OwnMiss { get { return pendMiss; } }
  public long Expired { get { return expired; } }
  public long Superseded { get { return superseded; } }
  public int EntityCount { get { lock (gate) { return ents.Count; } } }

  public void Start(string lip, int lport, string rip, int rport) {
    localIp = lip; localPort = lport; remoteIp = rip; remotePort = rport;
    sock = new Socket(AddressFamily.InterNetwork, SocketType.Raw, ProtocolType.IP);
    sock.Bind(new IPEndPoint(IPAddress.Parse(localIp), 0));
    sock.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.HeaderIncluded, true);
    byte[] inVal = BitConverter.GetBytes(1);
    byte[] outVal = new byte[4];
    sock.IOControl(unchecked((int)0x98000001), inVal, outVal);
    sock.ReceiveBufferSize = 1 << 20;
    run = true;
    th = new Thread(Loop);
    th.IsBackground = true;
    th.Start();
    Started = true;
    Event("raw socket open on " + localIp + ", reading only " + localIp + ":" + localPort + " <-> " + remoteIp + ":" + remotePort);
  }

  static EsroNet activeNet;

  // The ETW reader lives in its own class and hands finished packets in here.
  // The relay owns the byte stream, so it hands whole chunks in here; there are no sequence
  // numbers to repair and no gaps, which is why this path has no resyncs.
  public static void FeedRelay(byte[] data, int length, bool fromClient) {
    EsroNet x = activeNet;
    if (x == null) return;
    x.RelayChunk(data, length, fromClient);
  }

  void RelayChunk(byte[] data, int length, bool fromClient) {
    if (fromClient) {
      for (int i = 0; i < length; i++) up.Add(data[i]);
      ParseFrames(up, true);
    } else {
      for (int i = 0; i < length; i++) down.Add(data[i]);
      ParseFrames(down, false);
    }
  }

  public static void FeedEtwPacket(byte[] packet, int length) {
    EsroNet x = activeNet;
    if (x != null) x.Parse(packet, length);
  }

  public void StartPassive(string lip, int lport, string rip, int rport) {
    activeNet = this;
    localIp = lip; localPort = lport; remoteIp = rip; remotePort = rport;
    Started = true;
    Event("reading the client's own connection " + localIp + ":" + localPort + " <-> " + remoteIp + ":" + remotePort);
  }

  public void Stop() {
    run = false;
    try { if (sock != null) sock.Close(); } catch { }
    Started = false;
  }

  void Event(string s) {
    lock (gate) { events.Add(DateTime.Now.ToString("HH:mm:ss.fff") + "  " + s); }
  }

  public string[] Drain() {
    lock (gate) {
      string[] a = events.ToArray();
      events.Clear();
      return a;
    }
  }

  void Loop() {
    byte[] buf = new byte[65575];
    while (run) {
      try {
        int n = sock.Receive(buf);
        if (n > 0) Parse(buf, n);
      } catch (Exception e) {
        if (!run) break;
        Error = e.Message;
        Thread.Sleep(10);
      }
    }
  }

  // ---- connection watch ------------------------------------------------------------
  // The client reads its gateway address from inside its own data files, so the only way to
  // learn where it connects is to watch the machine. In watch mode every TCP connection
  // attempt and every DNS lookup is written down, together with the first bytes of each new
  // flow, which is where the gateway's answer carries the address of the game server.
  public bool Watch;
  List<string> watchLines = new List<string>();
  public class WatchFlow {
    public string Remote = "", LocalPort = "", FirstUp = "", FirstDown = "";
    public long Up, Down;
  }
  Dictionary<string, WatchFlow> watchFlows = new Dictionary<string, WatchFlow>();

  void WatchNote(string s) { lock (gate) { if (watchLines.Count < 800) watchLines.Add(s); } }

  public string[] DrainWatch() {
    lock (gate) { string[] a = watchLines.ToArray(); watchLines.Clear(); return a; }
  }

  public string WatchSummary() {
    lock (gate) { return watchFlows.Count + " flow(s) seen"; }
  }

  // One line per flow, so a failed watch still says what was on the wire: where it went, how
  // much went each way, and the first bytes of each direction.
  public string[] WatchFlowReport() {
    lock (gate) {
      var lines = new List<string>();
      foreach (var kv in watchFlows) {
        var f = kv.Value;
        lines.Add("flow " + f.Remote + "   from local port " + f.LocalPort + ": " +
          f.Up + " bytes out, " + f.Down + " bytes in" +
          (f.FirstUp.Length > 0 ? "; first out " + f.FirstUp : "") +
          (f.FirstDown.Length > 0 ? "; first in " + f.FirstDown : ""));
      }
      if (lines.Count == 0) lines.Add("no TCP flow was seen at all, which means the capture held no packets");
      return lines.ToArray();
    }
  }

  static string Hex(byte[] b, int off, int len) {
    if (len <= 0 || off < 0 || off >= b.Length) return "";
    if (off + len > b.Length) len = b.Length - off;
    var sb = new System.Text.StringBuilder();
    for (int i = 0; i < len; i++) {
      if (i > 0 && (i % 16) == 0) sb.Append(" ");
      sb.Append(b[off + i].ToString("x2"));
    }
    return sb.ToString();
  }

  void WatchDns(byte[] b, int off, int len, bool query, string sip, string dip) {
    if (len < 12) return;
    int p = off + 12;
    var name = new System.Text.StringBuilder();
    while (p < off + len) {
      int l = b[p];
      if (l == 0) { p++; break; }
      if ((l & 0xc0) != 0) break;
      p++;
      if (p + l > off + len) break;
      if (name.Length > 0) name.Append('.');
      for (int i = 0; i < l; i++) name.Append((char)b[p + i]);
      p += l;
    }
    if (name.Length == 0) return;
    if (query) { WatchNote("DNS query  " + name + "   asked of " + dip); return; }
    // answers: skip the question, then read the A records
    int q = p + 4;
    var ips = new List<string>();
    while (q + 12 <= off + len && ips.Count < 8) {
      if ((b[q] & 0xc0) == 0xc0) q += 2;
      else { while (q < off + len && b[q] != 0) q += b[q] + 1; q++; }
      if (q + 10 > off + len) break;
      int type = (b[q] << 8) | b[q + 1];
      int rdlen = (b[q + 8] << 8) | b[q + 9];
      q += 10;
      if (type == 1 && rdlen == 4 && q + 4 <= off + len) ips.Add(b[q] + "." + b[q + 1] + "." + b[q + 2] + "." + b[q + 3]);
      q += rdlen;
    }
    WatchNote("DNS answer " + name + " -> " + (ips.Count > 0 ? string.Join(", ", ips.ToArray()) : "no address"));
  }

  void WatchPacket(byte[] b, int n) {
    if (n < 20 || (b[0] >> 4) != 4) return;
    int ihl = (b[0] & 0x0f) * 4;
    if (ihl < 20 || n < ihl + 8) return;
    string sip = b[12] + "." + b[13] + "." + b[14] + "." + b[15];
    string dip = b[16] + "." + b[17] + "." + b[18] + "." + b[19];
    if (b[9] == 17) {
      int usp = (b[ihl] << 8) | b[ihl + 1];
      int udp = (b[ihl + 2] << 8) | b[ihl + 3];
      int ulen = (b[ihl + 4] << 8) | b[ihl + 5];
      if (ulen < 8) ulen = n - ihl;
      if (udp == 53) WatchDns(b, ihl + 8, Math.Min(ulen - 8, n - ihl - 8), true, sip, dip);
      else if (usp == 53) WatchDns(b, ihl + 8, Math.Min(ulen - 8, n - ihl - 8), false, sip, dip);
      return;
    }
    if (b[9] != 6 || n < ihl + 20) return;
    int sp = (b[ihl] << 8) | b[ihl + 1];
    int dp = (b[ihl + 2] << 8) | b[ihl + 3];
    byte flags = b[ihl + 13];
    bool syn = (flags & 0x02) != 0, ack = (flags & 0x10) != 0;
    int total = (b[2] << 8) | b[3];
    int dataOff = (b[ihl + 12] >> 4) * 4;
    if (dataOff < 20 || ihl + dataOff > total) dataOff = 20;
    int payload = total - ihl - dataOff;
    if (payload < 0) payload = 0;
    string remote = dip + ":" + dp;
    if (syn && !ack) {
      lock (gate) {
        if (!watchFlows.ContainsKey(remote)) {
          var f = new WatchFlow();
          f.Remote = remote; f.LocalPort = sp.ToString();
          watchFlows[remote] = f;
        }
      }
      WatchNote("CONNECT " + remote + "   (from " + sip + ":" + sp + ")");
    }
    // bytes are counted against whichever end of the flow this packet belongs to
    WatchFlow up = null, down = null;
    lock (gate) {
      watchFlows.TryGetValue(remote, out up);
      watchFlows.TryGetValue(sip + ":" + sp, out down);
    }
    if (up != null) {
      up.Up += payload;
      if (payload > 0 && up.FirstUp.Length == 0) {
        up.FirstUp = Hex(b, ihl + dataOff, Math.Min(payload, 64));
        WatchNote("  " + remote + " out flags " + flags.ToString("x2") + " " + payload + " byte(s)  " + up.FirstUp);
      }
    }
    if (down != null) {
      down.Down += payload;
      if (payload > 0 && down.FirstDown.Length == 0) {
        down.FirstDown = Hex(b, ihl + dataOff, Math.Min(payload, 64));
        WatchNote("  " + sip + ":" + sp + " in flags " + flags.ToString("x2") + " " + payload + " byte(s)  " + down.FirstDown);
      }
    }
  }

  void Parse(byte[] b, int n) {
    if (Watch) { try { WatchPacket(b, n); } catch { } }
    if (n < 20) return;
    int ihl = (b[0] & 0x0f) * 4;
    if (ihl < 20 || n < ihl + 20) return;
    if (b[9] != 6) return;                       // TCP only
    string src = b[12] + "." + b[13] + "." + b[14] + "." + b[15];
    string dst = b[16] + "." + b[17] + "." + b[18] + "." + b[19];
    int sport = (b[ihl] << 8) | b[ihl + 1];
    int dport = (b[ihl + 2] << 8) | b[ihl + 3];
    bool outbound = src == localIp && dst == remoteIp && sport == localPort && dport == remotePort;
    bool inbound = dst == localIp && src == remoteIp && dport == localPort && sport == remotePort;
    if (!outbound && !inbound) return;

    Packets++;
    if (outbound) OutPkts++; else InPkts++;
    lastPkt = DateTime.UtcNow;

    int doff = (b[ihl + 12] >> 4) * 4;
    int poff = ihl + doff;
    int plen = n - poff;
    if (plen <= 0) return;

    uint seq = (uint)((b[ihl + 4] << 24) | (b[ihl + 5] << 16) | (b[ihl + 6] << 8) | b[ihl + 7]);
    byte[] payload = new byte[plen];
    Buffer.BlockCopy(b, poff, payload, 0, plen);
    Bytes += plen;

    if (outbound) Feed(payload, seq, true); else Feed(payload, seq, false);
  }

  void Feed(byte[] payload, uint seq, bool upDir) {
    if (upDir) {
      if (!upInit) { upInit = true; upNext = seq; }
      if (seq != upNext) {
        if (seq < upNext) {
          int overlap = (int)(upNext - seq);
          if (overlap >= payload.Length) return;
          byte[] t = new byte[payload.Length - overlap];
          Buffer.BlockCopy(payload, overlap, t, 0, t.Length);
          payload = t; seq = upNext;
        } else {
          Resync++; upNext = seq; up.Clear();
        }
      }
      upNext = seq + (uint)payload.Length;
      up.AddRange(payload);
      ParseFrames(up, true);
    } else {
      if (!downInit) { downInit = true; downNext = seq; }
      if (seq != downNext) {
        if (seq < downNext) {
          int overlap = (int)(downNext - seq);
          if (overlap >= payload.Length) return;
          byte[] t = new byte[payload.Length - overlap];
          Buffer.BlockCopy(payload, overlap, t, 0, t.Length);
          payload = t; seq = downNext;
        } else {
          Resync++; downNext = seq; down.Clear();
        }
      }
      downNext = seq + (uint)payload.Length;
      down.AddRange(payload);
      ParseFrames(down, false);
    }
  }

  void ParseFrames(List<byte> buf, bool upDir) {
    int pos = 0;
    while (buf.Count - pos >= 6) {
      int len = buf[pos] | (buf[pos + 1] << 8);
      if (len > 60000) { Desync++; pos++; continue; }
      if (buf.Count - pos < 6 + len) break;
      int op = buf[pos + 2] | (buf[pos + 3] << 8);
      HandleFrame(op, buf, pos + 4, len + 2, upDir);
      pos += 6 + len;
    }
    if (pos > 0) buf.RemoveRange(0, pos);
  }

  void HandleFrame(int op, List<byte> buf, int off, int len, bool upDir) {
    Frames++;
    if (upDir && op == 0x7021 && len >= 9) {
      ushort reg = (ushort)(buf[off + 3] | (buf[off + 4] << 8));
      short x = (short)(buf[off + 5] | (buf[off + 6] << 8));
      short y = (short)(buf[off + 7] | (buf[off + 8] << 8));
      // A newer request replaces an older one that has not been answered yet. That is not a
      // dropped request, so it is counted separately instead of being called a miss.
      if (pend) superseded++;
      pend = true; pReg = reg; pX = x; pY = y; pAt = DateTime.UtcNow;
      WorldFrames++;
      return;
    }
    if (upDir && op == 0x7074 && len >= 13) {
      // use skill on entity: [u16 counter][01][04][u32 skill][01][u32 target]
      uint skill = (uint)(buf[off + 4] | (buf[off + 5] << 8) | (buf[off + 6] << 16) | (buf[off + 7] << 24));
      uint target = (uint)(buf[off + 9] | (buf[off + 10] << 8) | (buf[off + 11] << 16) | (buf[off + 12] << 24));
      if (target != 0) {
        AttacksSeen++;
        LastAttackSkill = skill;
        LastAttackTarget = target;
        LastAttackSeq++;
        Event("attack: the client used skill " + skill + " on entity " + target);
      }
      return;
    }
    if (!upDir && op == 0xb021 && len >= 13) {
      uint id = (uint)(buf[off + 2] | (buf[off + 3] << 8) | (buf[off + 4] << 16) | (buf[off + 5] << 24));
      byte kind = buf[off + 6];
      ushort reg = (ushort)(buf[off + 7] | (buf[off + 8] << 8));
      short x = (short)(buf[off + 9] | (buf[off + 10] << 8));
      short y = (short)(buf[off + 11] | (buf[off + 12] << 8));
      WorldFrames++;
      Entity(id, kind, reg, x, y);
      return;
    }
    Unknown++;
  }

  void Entity(uint id, byte kind, ushort reg, short x, short y) {
    int gapMs = -1;
    if (pend && reg == pReg && x == pX && y == pY) {
      gapMs = (int)(DateTime.UtcNow - pAt).TotalMilliseconds;
      if (gapMs >= 0 && gapMs <= 2000) {
        pend = false;
        pendOk++;
        bool first = !OwnKnown;
        OwnId = id; OwnRegion = reg; OwnX = x; OwnY = y; OwnKnown = true;
        Event("move: asked (" + x + "," + y + ") region " + reg + "  ->  server said (" + x + "," + y + ") region " + reg +
              " after " + gapMs + " ms  [match]  our id " + id + (first ? "  (first time, this is our character)" : ""));
      }
    }
    lock (gate) {
      Ent e;
      if (!ents.TryGetValue(id, out e)) {
        e = new Ent(); e.Id = id; ents[id] = e;
      }
      e.Kind = kind; e.Region = reg; e.X = x; e.Y = y; e.Seen = DateTime.UtcNow; e.Updates++;
    }
  }

  public void Tick() {
    DateTime now = DateTime.UtcNow;
    if (pend && (now - pAt).TotalMilliseconds > 2000) {
      pendMiss++;
      Event("move: asked (" + pX + "," + pY + ") region " + pReg + "  ->  no broadcast matched it within 2000 ms  [MISMATCH]");
      pend = false;
    }
    if (lastPkt != DateTime.MinValue && !warnedQuiet && (now - lastPkt).TotalSeconds > 8) {
      warnedQuiet = true;
      Event("no packets on the client's connection for 8 s (seen so far " + Packets + "); if the character is moving, the capture is not seeing it. " + (Error.Length > 0 ? "socket error: " + Error : ""));
    }
    if ((now - lastNear).TotalMilliseconds >= nearEveryMs) {
      lastNear = now;
      Event(NearLine());
    }
  }

  // Where an entity stands, in the same units the near list uses, or empty if it is not known.
  public string EntityInfo(uint id) {
    lock (gate) {
      Ent e;
      if (!ents.TryGetValue(id, out e)) return "";
      return e.Region + "," + e.X + "," + e.Y + "," + Dist(e) + "," + (int)(DateTime.UtcNow - e.Seen).TotalMilliseconds;
    }
  }

  public string NearLine() {
    if (!OwnKnown) {
      int c;
      lock (gate) { c = ents.Count; }
      return c + " entities seen, but our own position is not known yet, so distances are not available; it arrives with the first move request the client sends";
    }
    List<Ent> list = new List<Ent>();
    lock (gate) {
      foreach (Ent e in ents.Values) if (e.Id != OwnId) list.Add(e);
      List<Ent> live = new List<Ent>();
      foreach (Ent e in list) if ((DateTime.UtcNow - e.Seen).TotalSeconds <= 30) live.Add(e);
      live.Sort(delegate (Ent a, Ent b) { return Dist(a).CompareTo(Dist(b)); });
      if (live.Count == 0) return "0 entities within the last 30 s, our id " + OwnId + " at (" + OwnX + "," + OwnY + ") region " + OwnRegion;
      StringBuilder sb = new StringBuilder();
      sb.Append(live.Count).Append(" entities, our id ").Append(OwnId)
        .Append(" at (").Append(OwnX).Append(",").Append(OwnY).Append(") region ").Append(OwnRegion).Append("; nearest:");
      int top = live.Count < 5 ? live.Count : 5;
      for (int i = 0; i < top; i++) {
        Ent e = live[i];
        sb.Append(" id ").Append(e.Id).Append(" ").Append(Dist(e)).Append("u");
      }
      return sb.ToString();
    }
  }

  int Dist(Ent e) {
    if (!OwnKnown) return 0;
    if (e.Region != OwnRegion) return 99999;
    double dx = e.X - OwnX; double dy = e.Y - OwnY;
    return (int)Math.Sqrt(dx * dx + dy * dy);
  }

  public void Expire(int seconds) {
    DateTime now = DateTime.UtcNow;
    lock (gate) {
      List<uint> gone = new List<uint>();
      foreach (Ent e in ents.Values) if ((now - e.Seen).TotalSeconds > seconds) gone.Add(e.Id);
      foreach (uint id in gone) { ents.Remove(id); expired++; }
    }
  }

  // The raw socket on Windows delivers only what the machine sends; packets coming back
  // from the server never reach it. So the server's side is read from short captures:
  // pktmon writes an ETL, we convert it to pcap and read every packet out of it here.
  public int FeedPcap(string path) {
    byte[] all;
    try { all = System.IO.File.ReadAllBytes(path); } catch (Exception e) { Error = "pcap read: " + e.Message; return 0; }
    if (all.Length < 24) { Error = "capture file too short: " + all.Length + " bytes"; return 0; }
    uint magic = BitConverter.ToUInt32(all, 0);
    if (magic == 0x0a0d0d0a) return FeedPcapNg(all);
    if (magic != 0xa1b2c3d4 && magic != 0xa1b23c4d) {
      Error = "unknown capture format, magic " + magic.ToString("x8");
      return 0;
    }
    int link = BitConverter.ToInt32(all, 20);
    int pos = 24, count = 0;
    while (pos + 16 <= all.Length) {
      int incl = BitConverter.ToInt32(all, pos + 8);
      pos += 16;
      if (incl <= 0 || pos + incl > all.Length) break;
      Packet(all, pos, incl, link);
      pos += incl; count++;
    }
    return count;
  }

  // pktmon writes pcapng: a section header, one interface description, then enhanced packet
  // blocks. Reading it as classic pcap is what made a capture full of traffic look empty.
  int FeedPcapNg(byte[] all) {
    int pos = 0, count = 0, link = 1;
    while (pos + 12 <= all.Length) {
      uint type = BitConverter.ToUInt32(all, pos);
      int len = BitConverter.ToInt32(all, pos + 4);
      if (len < 12 || pos + len > all.Length) break;
      int body = pos + 8;
      int bodyLen = len - 12;
      if (type == 0x00000001 && bodyLen >= 8) {
        link = BitConverter.ToUInt16(all, body);
      } else if (type == 0x00000006 && bodyLen >= 20) {
        int caplen = BitConverter.ToInt32(all, body + 12);
        if (caplen > 0 && 20 + caplen <= bodyLen) { Packet(all, body + 20, caplen, link); count++; }
      } else if (type == 0x00000003 && bodyLen >= 4) {
        int orig = BitConverter.ToInt32(all, body);
        int cap = bodyLen - 4;
        if (cap > orig) cap = orig;
        if (cap > 0) { Packet(all, body + 4, cap, link); count++; }
      }
      pos += len;
    }
    return count;
  }

  void Packet(byte[] all, int off, int len, int link) {
    int ipOff = 0;
    if (link == 1) ipOff = 14;
    else if (link == 113) ipOff = 16;
    int n = len - ipOff;
    if (n < 20 || off + ipOff + 20 > all.Length) return;
    byte[] slice = new byte[n];
    Buffer.BlockCopy(all, off + ipOff, slice, 0, n);
    if ((slice[0] >> 4) == 4) Parse(slice, n);
  }

  public string Status() {
    return Packets + " packets (" + OutPkts + " out, " + InPkts + " in), " + Frames + " frames, " +
      EntityCount + " entities, own id " + (OwnKnown ? OwnId.ToString() : "unknown") +
      ", moves matched " + pendOk + " missed " + pendMiss + (superseded > 0 ? " superseded " + superseded : "") +
      (Resync > 0 ? ", stream resyncs " + Resync : "") + (Desync > 0 ? ", bad frames " + Desync : "") +
      (Error.Length > 0 ? ", socket error " + Error : "");
  }
}
'@

function Initialize-EsroNet {
  if ('EsroNet' -as [type]) { return }
  # the ETW reader is compiled together with the parser, because it hands packets straight in
  $source = $script:EsroNetSource
  if ($script:EsroEtwSource) {
    # one compilation unit, so the ETW reader can hand packets straight to the parser
    $etw = $script:EsroEtwSource -replace '(?m)^using [^;]+;\s*$', ''
    $source = $source + "`n" + $etw
  }
  if ($script:EsroGatewaySource) {
    $gw = $script:EsroGatewaySource -replace '(?m)^using [^;]+;\s*$', ''
    $source = $source + "`n" + $gw
  }
  if ($script:EsroRedirectSource) {
    $redir = $script:EsroRedirectSource -replace '(?m)^using [^;]+;\s*$', ''
    $source = $source + "`n" + $redir
  }
  if ($script:EsroRelaySource) {
    # and the relay, which owns the byte stream when the client is pointed at it
    $relay = $script:EsroRelaySource -replace '(?m)^using [^;]+;\s*$', ''
    $source = $source + "`n" + $relay
  }
  Add-Type -TypeDefinition $source -Language CSharp
}

# Start-EsroNet takes the client's process id, finds its one established connection to the
# server, and starts reading a copy of it. Returns a status line, or a refusal.
function Start-EsroNet([int]$clientPid) {
  try {
    return (Start-EsroNetInner $clientPid)
  } catch {
    Write-Detail ('net start error: ' + $_.Exception.Message + ' at ' + $_.ScriptStackTrace)
    return ('the reader could not start: ' + $_.Exception.Message + '. The rest of the run carries on without it.')
  }
}

# Which of the client's connections is the game. A client process owns more than one - this
# one had an HTTPS connection to Google open at the same time as the game connection - so the
# port and the address decide, never the order the connections happen to come back in.
function Select-EsroConnections($conns) {
  $gamePort = 18017
  $servicePorts = @(443, 80, 8080, 8443, 53, 5222, 5223)
  $ranked = @()
  foreach ($c in $conns) {
    $score = 0
    $why = @()
    if ([int]$c.RemotePort -eq $gamePort) { $score += 1000; $why += 'the game port' }
    if ($servicePorts -contains [int]$c.RemotePort) { $score -= 1000; $why += 'a well-known service port' }
    if ($c.RemoteAddress -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)') { $score -= 300; $why += 'a private address' }
    $ranked += [pscustomobject]@{ Conn = $c; Score = $score; Why = ($why -join ', ') }
  }
  return @($ranked | Sort-Object -Property Score -Descending)
}

function Start-EsroNetInner([int]$clientPid) {
  try { Initialize-EsroNet } catch { return ('the reader could not be built: ' + $_.Exception.Message) }
  # pktmon runs one capture at a time. The watch has to be closed and read before the reader
  # reconfigures the capture, or the watch's file is destroyed underneath it.
  if ($script:Watch) {
    $closed = ''
    try { $closed = Stop-EsroWatch } catch { $closed = ('the watch could not be closed: ' + $_.Exception.Message) }
    Write-Net $closed
  }
  $conns = @()
  try {
    $conns = @(Get-NetTCPConnection -OwningProcess $clientPid -State Established -ErrorAction Stop |
      Where-Object { $_.RemoteAddress -notmatch '^(127\.|::1|0\.0\.0\.0)' })
  } catch {
    return ('could not list the client''s connections: ' + $_.Exception.Message)
  }
  if ($conns.Count -eq 0) { return 'the client has no established connection to the server yet, so there is nothing to read' }

  # A client process owns more than the game connection. This one had an HTTPS connection to
  # Google open at the same time, and picking the first connection in the list picked that
  # one, so fifteen capture cycles saw 794 KB of the wrong traffic and not one game frame.
  # Nothing is picked by order any more: every connection is ranked, the best few are read at
  # the same time, and the one that actually carries frames wins after the first cycles.
  $ranked = @(Select-EsroConnections $conns)
  foreach ($r in $ranked) {
    Write-Net ('connection ' + $r.Conn.LocalAddress + ':' + $r.Conn.LocalPort + ' -> ' + $r.Conn.RemoteAddress + ':' + $r.Conn.RemotePort + '   rank ' + $r.Score + $(if ($r.Why) { ' (' + $r.Why + ')' } else { '' }))
  }
  $top = $ranked[0].Score
  $picks = @($ranked | Where-Object { $_.Score -eq $top } | Select-Object -First 3)
  if ($picks.Count -eq 0) { $picks = @($ranked[0]) }

  $script:NetCandidates = @()
  foreach ($p in $picks) {
    $n = New-Object EsroNet
    $n.StartPassive($p.Conn.LocalAddress.ToString(), [int]$p.Conn.LocalPort, $p.Conn.RemoteAddress.ToString(), [int]$p.Conn.RemotePort)
    $desc = $p.Conn.LocalAddress.ToString() + ':' + $p.Conn.LocalPort + ' -> ' + $p.Conn.RemoteAddress + ':' + $p.Conn.RemotePort
    $script:NetCandidates += [pscustomobject]@{ Net = $n; Desc = $desc; Score = $p.Score; Why = $p.Why }
  }
  $script:Net = $script:NetCandidates[0].Net
  $script:NetCycles = 0
  $script:NetLastCycle = [DateTime]::MinValue
  $ports = @($picks | ForEach-Object { [int]$_.Conn.RemotePort } | Select-Object -Unique)
  $filterProblem = Initialize-Pktmon $ports
  if ($filterProblem) { return ('not reading the traffic: ' + $filterProblem) }
  if ($script:NetCandidates.Count -gt 1) {
    return ('watching ' + $script:NetCandidates.Count + ' of the client''s connections until one of them shows game frames: ' + (($script:NetCandidates | ForEach-Object { $_.Desc }) -join '; ') + '. The game one is the one that parses.')
  }
  return ('reading the client''s own connection ' + $script:NetCandidates[0].Desc + ' from short pktmon captures (a copy of the traffic; the game process is not opened)')
}

function Update-EsroNet {
  if (-not $script:Net) { return }
  try {
    if (((Get-Date) - $script:NetLastCycle).TotalMilliseconds -ge 1800) {
      $script:NetLastCycle = Get-Date
      Invoke-NetCycle 1200
    }
    if (-not $script:NetBeatAt) { $script:NetBeatAt = Get-Date }
    if (((Get-Date) - $script:NetBeatAt).TotalSeconds -ge 10) {
      $script:NetBeatAt = Get-Date
      Write-Net ('still reading: ' + $script:Net.Packets + ' packets, ' + $script:Net.Frames + ' frames, ' + $script:Net.WorldFrames + ' world frames so far; ' + $script:NetCycles + ' capture cycles, ' + $script:NetEtlBytes + ' bytes captured')
    }
    if ($script:Net.LastAttackSeq -ne $script:NetSeenAttack) {
      $script:NetSeenAttack = $script:Net.LastAttackSeq
      $info = $script:Net.EntityInfo($script:Net.LastAttackTarget)
      $cursor = ''
      try {
        $cp = [System.Windows.Forms.Cursor]::Position
        $cursor = '' + $cp.X + ',' + $cp.Y
      } catch { }
      Write-Net ('attack seen in the traffic: skill ' + $script:Net.LastAttackSkill + ' on entity ' + $script:Net.LastAttackTarget + '; the cursor was at ' + $cursor + '; that entity stands at ' + $(if ($info) { $info } else { 'a place the client has not been told about' }))
      # One line per attack, kept in the session folder: it is how the screen-to-world
      # mapping gets learned from his own clicks rather than guessed at.
      try {
        if ($script:SessionDir -and (Test-Path $script:SessionDir)) {
          $csv = Join-Path $script:SessionDir 'attacks.csv'
          if (-not (Test-Path $csv)) { Set-Content -Path $csv -Value 'time,skill,target,cursor_x,cursor_y,region,x,y,units,age_ms' -Encoding UTF8 }
          Add-Content -Path $csv -Value ((Get-Date).ToString('HH:mm:ss.fff') + ',' + $script:Net.LastAttackSkill + ',' + $script:Net.LastAttackTarget + ',' + $cursor + ',' + $info) -Encoding UTF8
        }
      } catch { Write-Detail ('could not write the attack sample: ' + $_.Exception.Message) }
    }
    $script:Net.Tick()
    $script:Net.Expire(60)
    foreach ($line in $script:Net.Drain()) { Write-Net $line }
  } catch { Write-Detail ('net tick error: ' + $_.Exception.Message) }
}

function Write-Net([string]$text) { Write-Action 'net' $text }

# pktmon is the in-box Windows capture tool. It runs elevated, like the bot, and it is the
# same tool that produced the captures in docs/, so what it writes is already understood.
function Initialize-Pktmon($ports) {
  # One port, several ports (the client can own more than one connection and we may not know
  # which is the game yet), or none at all for the watch, which takes every TCP and UDP
  # packet on the machine for one login.
  $portList = @()
  if ($ports) { $portList = @($ports | ForEach-Object { [int]$_ } | Where-Object { $_ -gt 0 } | Select-Object -Unique) }
  $work = $env:TEMP
  if (-not $work) { $work = $env:USERPROFILE }
  if (-not $work) { $work = (Get-Location).Path }
  if (-not $work) { return 'there is no folder to write a capture into, so the capture was not started' }
  $script:NetEtl = Join-Path $work ('esro-' + $PID + '.etl')
  $script:NetPcap = Join-Path $work ('esro-' + $PID + '.pcap')
  $script:NetCycles = 0
  $script:NetEtlBytes = 0
  $script:NetPcapFiles = 0
  $script:NetProblems = New-Object System.Collections.ArrayList

  $elevated = $false
  try { $elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch { }
  Write-Net ('this app runs elevated: ' + $elevated + ' (a capture needs it; if this says False, that alone explains an empty capture)')
  Write-Net ('pktmon is at ' + ((Get-Command pktmon -ErrorAction SilentlyContinue).Source))
  # a session left behind by a bot that was killed hard blocks every later capture
  $stale = & pktmon stop 2>&1
  Write-Detail ('pktmon stop before starting (clearing a stale session): ' + ($stale -join ' | '))
  $rm = & pktmon filter remove 2>&1
  Write-Detail ('pktmon filter remove: ' + ($rm -join ' | '))
  if ($portList.Count -gt 0) {
    foreach ($pt in $portList) {
      $add = & pktmon filter add -p $pt -t tcp 2>&1
      Write-Net ('capture filter: pktmon said "' + ($add -join ' ') + '" for TCP port ' + $pt)
    }
  } else {
    # The watch does not know the port it is looking for, so it takes every TCP and UDP
    # packet on the machine. It runs for one login, not for a session.
    $a1 = & pktmon filter add -t tcp 2>&1
    $a2 = & pktmon filter add -t udp 2>&1
    Write-Net ('watch capture filter: pktmon said "' + ($a1 -join ' ') + '" and "' + ($a2 -join ' ') + '" for all TCP and UDP')
  }
  $list = (& pktmon filter list 2>&1) -join ' | '
  Write-Detail ('pktmon filter list: ' + $list)
  if ($list -match 'None') {
    [void]$script:NetProblems.Add('the capture filter did not take, so every packet on the machine would be written; the capture was not started')
    return ('the capture filter did not take, so the capture was not started: pktmon said "' + ($list -join ' ') + '"')
  }

  # Which adapters are on this machine, so the log shows what a capture could bind to.
  try {
    $nics = @(Get-NetAdapter -ErrorAction Stop | ForEach-Object { $_.Name + ' (' + $_.InterfaceDescription + ') ' + $_.Status + ' ' + $_.LinkSpeed })
    Write-Net ('adapters: ' + ($nics -join '; '))
  } catch { Write-Net ('adapters: could not be listed: ' + $_.Exception.Message) }

  $script:NetComp = 'all'
  if ($script:RelayActive) { return '' }
  if ($script:SessionDir) {
    Write-Net ('the raw captures from this run are kept in ' + (Join-Path $script:SessionDir 'captures') + ' so the traffic can be read again afterwards; up to 80 cycles are kept')
  }
  return ''
}

# The connection watch: one long capture that starts before the client is launched and
# stops once a character is in the world. It answers two questions the captures so far could
# not: which address the client's gateway lives at, and what the gateway answers with.
function Start-EsroWatch {
  try { Initialize-EsroNet } catch { return ('the watch could not be built: ' + $_.Exception.Message) }
  # The watch gets its own files. The reader uses esro-<pid>.etl and deletes it at the start of
  # every cycle, which is how the first watch ended up reading a file the reader had already
  # emptied.
  $work = $env:TEMP
  if (-not $work) { $work = $env:USERPROFILE }
  if (-not $work) { $work = (Get-Location).Path }
  $script:WatchEtl = Join-Path $work ('esro-watch-' + $PID + '.etl')
  $script:WatchPcap = Join-Path $work ('esro-watch-' + $PID + '.pcapng')
  $problem = Initialize-Pktmon @()
  if ($problem) { return ('the watch did not start: ' + $problem) }
  $script:Watch = New-Object EsroNet
  $script:Watch.StartPassive('0.0.0.0', 0, '', '')
  $script:Watch.Watch = $true
  Remove-Item $script:WatchEtl, $script:WatchPcap -Force -ErrorAction SilentlyContinue
  $start = & pktmon start --capture --pkt-size 0 --comp $script:NetComp --file $script:WatchEtl 2>&1
  $text = ($start -join ' ')
  $size = 0
  try { $size = (Get-Item $script:WatchEtl -ErrorAction Stop).Length } catch { }
  if ($LASTEXITCODE -ne 0 -or $text -match '(?i)error|fail|denied|cannot') {
    return ('the watch capture did not start (exit ' + $LASTEXITCODE + '): ' + $text)
  }
  $script:WatchStarted = Get-Date
  return ('watching every connection this machine opens, from now until a character is in the world; capture file ' + $script:WatchEtl + ' (' + $size + ' bytes at the start), filters: ' + ((& pktmon filter list 2>&1) -join ' '))
}

function Stop-EsroWatch {
  if (-not $script:Watch) { return '' }
  try { & pktmon stop 2>&1 | Out-Null } catch { }
  $etlSize = 0
  try { $etlSize = (Get-Item $script:WatchEtl -ErrorAction Stop).Length } catch { }
  $count = 0
  $lines = @()
  if ($etlSize -eq 0) {
    $lines += ('the watch capture wrote nothing at all: ' + $script:WatchEtl + ' is empty. That is the capture, not the filter.')
  } else {
    $conv = & pktmon etl2pcap $script:WatchEtl -o $script:WatchPcap 2>&1
    if (Test-Path $script:WatchPcap) {
      try { $count = $script:Watch.FeedPcap($script:WatchPcap) } catch { $lines += ('the watch capture could not be read: ' + $_.Exception.Message) }
      try {
        if ($script:SessionDir -and (Test-Path $script:SessionDir)) {
          Copy-Item $script:WatchPcap (Join-Path $script:SessionDir 'gateway-watch.pcapng') -Force -ErrorAction SilentlyContinue
        }
      } catch { }
    } else {
      $lines += ('the watch produced no pcap: etl ' + $etlSize + ' bytes, conversion said ' + ($conv -join ' '))
    }
  }
  $lines += ('watch finished: ' + $count + ' packet(s) read from ' + $etlSize + ' bytes of capture, ' + $script:Watch.WatchSummary())
  foreach ($l in $script:Watch.DrainWatch()) { $lines += $l }
  foreach ($l in $script:Watch.WatchFlowReport()) { $lines += $l }
  # The capture is turned into text here and now: no file has to leave the machine for the
  # gateway connection to be readable.
  try {
    $frameText = Write-EsroGatewayFrames -CapturePath $script:WatchPcap -GatewayPort 11101 -AgentPort 18017 -GatewayLimit 120 -AgentLimit 20
    foreach ($l in ($frameText -split "`r?`n")) { $lines += ('  | ' + $l) }
  } catch {
    $lines += ('the frames could not be written out: ' + $_.Exception.Message)
  }
  try { & pktmon filter remove 2>&1 | Out-Null } catch { }
  foreach ($l in $lines) { Write-Action 'watch' $l }
  $script:Watch = $null
  return ('watch closed: ' + $etlSize + ' bytes of capture, ' + $count + ' packet(s)')
}

function Invoke-NetCycle([int]$milliseconds = 1200) {
  if (-not $script:Net -or -not $script:NetEtl) { return }
  try {
    if (-not $script:NetEtl -or -not $script:NetPcap) { return }
    Remove-Item $script:NetEtl, $script:NetPcap -Force -ErrorAction SilentlyContinue
    $start = & pktmon start --capture --pkt-size 0 --comp $script:NetComp --file $script:NetEtl 2>&1
    $startText = ($start -join ' ')
    if ($startText -match '(?i)error|fail|denied|cannot') {
      Write-Net ('pktmon start said: ' + $startText)
      [void]$script:NetProblems.Add('pktmon start: ' + $startText)
    }
    if ($LASTEXITCODE -ne 0) {
      $msg = ($start -join ' ')
      Write-Net ('the capture did not start (exit ' + $LASTEXITCODE + '): ' + $msg)
      [void]$script:NetProblems.Add('pktmon start failed: ' + $msg)
      Start-Sleep -Milliseconds 400
      return
    }
    Start-Sleep -Milliseconds $milliseconds
    & pktmon stop 2>&1 | Out-Null
    # Every stop/start gap is lost data, and each gap shows up later as a stream resync.
    # Nothing can be captured while the file is being converted, so the next capture is
    # started before the conversion, not after it.

    $etlSize = 0
    try { $etlSize = (Get-Item $script:NetEtl -ErrorAction Stop).Length } catch { $etlSize = 0 }
    $script:NetEtlBytes = $script:NetEtlBytes + $etlSize
    $conv = & pktmon etl2pcap $script:NetEtl -o $script:NetPcap 2>&1
    if (Test-Path $script:NetPcap) {
      $script:NetPcapFiles = $script:NetPcapFiles + 1
      $feeds = @($script:NetCandidates)
      if ($feeds.Count -eq 0) { $feeds = @([pscustomobject]@{ Net = $script:Net; Desc = '' }) }
      foreach ($cand in $feeds) {
        try { [void]$cand.Net.FeedPcap($script:NetPcap) } catch { Write-Detail ('feeding a candidate failed: ' + $_.Exception.Message) }
      }
      $script:NetCycles = $script:NetCycles + 1
      if ($script:NetCandidates.Count -gt 1) {
        $best = $script:NetCandidates | Sort-Object -Property @{ Expression = { $_.Net.Frames } }, @{ Expression = { $_.Net.Packets } } -Descending | Select-Object -First 1
        if ($script:NetCycles -le 3) {
          foreach ($cand in $script:NetCandidates) { Write-Net ('  candidate ' + $cand.Desc + ': ' + $cand.Net.Packets + ' packet(s), ' + $cand.Net.Frames + ' frame(s)') }
        }
        if ($best.Net -ne $script:Net -and $best.Net.Frames -gt $script:Net.Frames) {
          Write-Net ('switching to the connection that actually carries game frames: ' + $best.Desc)
          $script:Net = $best.Net
        }
      }
      # Keep the raw capture. It is the only evidence of what the server actually sent, and a
      # combat run is exactly the capture we need to read an attack out of later.
      try {
        if ($script:SessionDir -and (Test-Path $script:SessionDir)) {
          $keep = Join-Path $script:SessionDir 'captures'
          if (-not (Test-Path $keep)) { New-Item -ItemType Directory -Force $keep | Out-Null }
          if (@(Get-ChildItem $keep -Filter '*.pcapng' -ErrorAction SilentlyContinue).Count -lt 80) {
            Copy-Item $script:NetPcap (Join-Path $keep ('cycle-' + $script:NetCycles.ToString('0000') + '.pcapng')) -Force -ErrorAction SilentlyContinue
          }
        }
      } catch { Write-Detail ('could not keep a capture: ' + $_.Exception.Message) }
    } else {
      Write-Detail ('the capture produced no pcap this cycle; etl ' + $etlSize + ' bytes, conversion said ' + ($conv -join ' '))
      if ($etlSize -eq 0) { [void]$script:NetProblems.Add('pktmon wrote an empty capture') }
    }
  } catch {
    Write-Net ('the capture cycle failed: ' + $_.Exception.Message)
    [void]$script:NetProblems.Add('cycle: ' + $_.Exception.Message)
  }
}

function Stop-PktmonCapture {
  try { & pktmon stop 2>&1 | Out-Null } catch { }
  try { & pktmon filter remove 2>&1 | Out-Null } catch { }
  if ($script:NetEtl) { Remove-Item $script:NetEtl -Force -ErrorAction SilentlyContinue }
  if ($script:NetPcap) { Remove-Item $script:NetPcap -Force -ErrorAction SilentlyContinue }
}


function Stop-EsroNet {
  if (-not $script:Net) { return }
  try {
    Write-Net ('reading finished: ' + $script:Net.Status())
    Write-Net ('capture summary: ' + $script:NetCycles + ' cycles, ' + $script:NetEtlBytes + ' bytes of capture, ' + $script:NetPcapFiles + ' files converted, component set "' + $script:NetComp + '"')
    if ($script:NetProblems -and $script:NetProblems.Count -gt 0) {
      foreach ($p in $script:NetProblems) { Write-Net ('capture problem: ' + $p) }
    } elseif ($script:Net.Packets -eq 0) {
      Write-Net 'the capture ran and produced files, but not one packet matched the client''s connection. Either the client is not sending anything on that connection, or the capture is not seeing that adapter.'
    }
  } catch { }
  try { Stop-PktmonCapture } catch { }
  try { $script:Net.Stop() } catch { }
  $script:Net = $null
}
