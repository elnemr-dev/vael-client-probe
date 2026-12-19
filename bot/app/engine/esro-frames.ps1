# esro-frames.ps1 - the captured connection, written out as frames a person can read.
#
# A file transfer is not something this project can rely on, so the capture is turned into
# text inside the bot and printed: the gateway hop frame by frame, then the first frames of
# the game hop for reference. Each frame is its index, its direction, its length field, its
# opcode, the payload as hex, and the payload as text where that is printable.
#
# Any frame whose payload holds a length-prefixed dotted-quad is marked, with the length
# prefix, the string and the port read both ways - that is the shape of the answer that tells
# the client where the game server is, and it is the one frame that matters.

$script:EsroFramesSource = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

public class EsroFrames {
  class Seg { public uint Seq; public byte[] Data; }
  // One connection, both directions. The key is the two endpoints in a fixed order, because
  // a directional key would split a connection into two flows and lose half of it.
  class Flow {
    public string EpA, EpB;
    public int ListenPort;          // the port that was dialled: the server side
    public List<Seg> Up = new List<Seg>(), Down = new List<Seg>();
    public long UpBytes, DownBytes;
    public string Key { get { return Sort(EpA, EpB); } }
    public string Client { get { return ClientEp(EpA, EpB, ListenPort); } }
    public string Server { get { return ServerEp(EpA, EpB, ListenPort); } }
  }

  static string Sort(string a, string b) { return string.CompareOrdinal(a, b) <= 0 ? a + "|" + b : b + "|" + a; }

  static bool IsServer(string ep, int port) {
    int i = ep.LastIndexOf(':');
    if (i < 0) return false;
    int p;
    return int.TryParse(ep.Substring(i + 1), out p) && p == port;
  }

  static string ClientEp(string a, string b, int port) { return IsServer(a, port) ? b : a; }
  static string ServerEp(string a, string b, int port) { return IsServer(a, port) ? a : b; }

  public static string Dump(string path, int gwPort, int agentPort, int gwLimit, int agentLimit) {
    var sb = new StringBuilder();
    if (!File.Exists(path)) { sb.AppendLine("the capture file is not there: " + path); return sb.ToString(); }
    byte[] all;
    try { all = File.ReadAllBytes(path); }
    catch (Exception e) { sb.AppendLine("the capture could not be read: " + e.Message); return sb.ToString(); }
    var flows = new Dictionary<string, Flow>();
    int packets = 0, parsed = 0;
    foreach (var pkt in Packets(all, sb)) {
      packets++;
      var t = Tcp(pkt.Data);
      if (t == null) continue;
      parsed++;
      string from = t[0] + ":" + t[1];
      string to = t[2] + ":" + t[3];
      int sport = (int)t[1], dport = (int)t[3];
      int listen = sport == gwPort || sport == agentPort ? sport : (dport == gwPort || dport == agentPort ? dport : 0);
      string key = Sort(from, to);
      Flow slot;
      if (!flows.TryGetValue(key, out slot)) {
        slot = new Flow();
        slot.EpA = from; slot.EpB = to; slot.ListenPort = listen;
        flows[key] = slot;
      }
      var seg = new Seg();
      seg.Seq = (uint)t[4];
      seg.Data = (byte[])t[5];
      if (sport == slot.ListenPort) { slot.Down.Add(seg); slot.DownBytes += seg.Data.Length; }
      else { slot.Up.Add(seg); slot.UpBytes += seg.Data.Length; }
    }
    sb.AppendLine("capture: " + Path.GetFileName(path) + ", " + all.Length + " bytes, " + packets + " packet(s), " + parsed + " TCP packet(s), " + flows.Count + " flow(s)");

    var gw = Pick(flows, gwPort);
    var agent = Pick(flows, agentPort);
    if (gw == null) {
      sb.AppendLine();
      sb.AppendLine("NO FLOW ON PORT " + gwPort + " IS IN THIS CAPTURE. That is the gateway hop, and without it there is nothing to read.");
      sb.AppendLine("The flows that were in it:");
      foreach (var kv in flows) sb.AppendLine("   client " + kv.Value.Client + " -> server " + kv.Value.Server + "   " + kv.Value.UpBytes + " bytes out, " + kv.Value.DownBytes + " bytes in");
      return sb.ToString();
    }
    sb.AppendLine();
    sb.AppendLine("=== the gateway hop: client " + gw.Client + " <-> server " + gw.Server);
    DumpFlow(sb, gw, gwLimit, gwPort);
    if (agent != null) {
      sb.AppendLine();
      sb.AppendLine("=== the game hop, for reference: client " + agent.Client + " <-> server " + agent.Server);
      DumpFlow(sb, agent, agentLimit, agentPort);
    } else {
      sb.AppendLine();
      sb.AppendLine("no flow on port " + agentPort + " in this capture");
    }
    return sb.ToString();
  }

  static Flow Pick(Dictionary<string, Flow> flows, int port) {
    Flow best = null;
    foreach (var kv in flows) {
      var f = kv.Value;
      if (f.ListenPort != port) continue;
      if (best == null || (f.UpBytes + f.DownBytes) > (best.UpBytes + best.DownBytes)) best = f;
    }
    return best;
  }

  static void DumpFlow(StringBuilder sb, Flow f, int limit, int port) {
    sb.AppendLine("   " + f.UpBytes + " bytes out, " + f.DownBytes + " bytes in");
    var up = Assemble(f.Up);
    var down = Assemble(f.Down);
    sb.AppendLine("   stream out " + up.Length + " bytes, stream in " + down.Length + " bytes");
    if (up.Length > 0) sb.AppendLine("   first out: " + Hex(up, 0, Math.Min(48, up.Length)));
    if (down.Length > 0) sb.AppendLine("   first in : " + Hex(down, 0, Math.Min(48, down.Length)));
    sb.AppendLine("   frames out (client to server):");
    Frames(sb, up, "C>S", limit);
    sb.AppendLine("   frames in (server to client):");
    Frames(sb, down, "S>C", limit);
  }

  // In order, once each. pktmon writes the same packet at every component it captures at, so
  // the same sequence number arrives more than once; the overlap is dropped, not printed.
  static byte[] Assemble(List<Seg> segs) {
    var list = new List<Seg>();
    foreach (var s in segs) if (s.Data != null && s.Data.Length > 0) list.Add(s);
    if (list.Count == 0) return new byte[0];
    list.Sort(delegate (Seg a, Seg b) { return a.Seq.CompareTo(b.Seq); });
    var outBuf = new MemoryStream();
    long expect = -1;
    foreach (var s in list) {
      if (expect < 0) expect = s.Seq;
      int skip = 0;
      if (s.Seq < expect) {
        long overlap = expect - s.Seq;
        if (overlap >= s.Data.Length) continue;
        skip = (int)overlap;
      }
      outBuf.Write(s.Data, skip, s.Data.Length - skip);
      expect = (long)s.Seq + s.Data.Length;
    }
    return outBuf.ToArray();
  }

  static void Frames(StringBuilder sb, byte[] stream, string dir, int limit) {
    int pos = 0, index = 0, printed = 0, total = 0;
    while (pos + 6 <= stream.Length) {
      int len = stream[pos] | (stream[pos + 1] << 8);
      int op = stream[pos + 2] | (stream[pos + 3] << 8);
      if (len > 60000 || pos + 6 + len > stream.Length) {
        sb.AppendLine("      #" + index + " " + dir + "  at " + pos + ": a length of " + len + " does not fit what is left (" + (stream.Length - pos) + " bytes). The stream does not parse as frames from here.");
        break;
      }
      total++;
      if (printed < limit) {
        var payload = new byte[len];
        Array.Copy(stream, pos + 6, payload, 0, len);
        var line = new StringBuilder();
        line.Append("      #" + index + " " + dir + "  len " + len + "  op 0x" + op.ToString("x4") + "  ");
        line.Append(Hex(payload, 0, Math.Min(len, 96)));
        if (len > 96) line.Append(" ...");
        string text = Text(payload, Math.Min(len, 64));
        if (text.Length > 0) line.Append("   [" + text + "]");
        line.Append(Marks(payload));
        sb.AppendLine(line.ToString());
        printed++;
      }
      pos += 6 + len;
      index++;
    }
    if (total == 0) sb.AppendLine("      (no whole frame in this direction)");
    else if (printed < total) sb.AppendLine("      printed " + printed + " of " + total + " frame(s); the rest are the same kinds of frame and are left out to keep this pasteable");
    else sb.AppendLine("      printed all " + total + " frame(s)");
  }

  // The frame that carries an address: a dotted quad, the length written before it, and the
  // port written after it, read both ways because the byte order is what we are checking.
  static string Marks(byte[] p) {
    var sb = new StringBuilder();
    for (int i = 0; i + 6 < p.Length; i++) {
      if (!IsDigit(p[i])) continue;
      if (i > 0 && IsDigit(p[i - 1])) continue;
      int j = i, dots = 0;
      while (j < p.Length && (IsDigit(p[j]) || p[j] == '.')) { if (p[j] == '.') dots++; j++; }
      if (dots != 3 || j - i < 7) continue;
      string s = Encoding.ASCII.GetString(p, i, j - i);
      if (!LooksLikeAddress(s)) continue;
      int prefix = -1;
      if (i >= 2) prefix = p[i - 2] | (p[i - 1] << 8);
      int tail = j;
      bool nul = tail < p.Length && p[tail] == 0;
      if (nul) tail++;
      int le = -1, be = -1;
      if (tail + 2 <= p.Length) { le = p[tail] | (p[tail + 1] << 8); be = (p[tail] << 8) | p[tail + 1]; }
      sb.Append("   <-- ADDRESS " + s + " at payload offset " + i +
        ", length written before it " + prefix + ", string is " + (j - i) + (nul ? " + null" : "") +
        ", port after it " + le + " little-endian / " + be + " big-endian");
    }
    return sb.ToString();
  }

  static bool LooksLikeAddress(string s) {
    var parts = s.Split('.');
    if (parts.Length != 4) return false;
    foreach (var part in parts) {
      if (part.Length == 0 || part.Length > 3) return false;
      int v;
      if (!int.TryParse(part, out v) || v < 0 || v > 255) return false;
    }
    return true;
  }

  static bool IsDigit(byte b) { return b >= (byte)'0' && b <= (byte)'9'; }

  static string Text(byte[] b, int len) {
    bool any = false;
    var sb = new StringBuilder();
    for (int i = 0; i < len; i++) {
      byte c = b[i];
      if (c >= 32 && c < 127) { sb.Append((char)c); any = true; }
      else sb.Append('.');
    }
    return any ? sb.ToString() : "";
  }

  static string Hex(byte[] b, int off, int len) {
    var sb = new StringBuilder();
    for (int i = 0; i < len && off + i < b.Length; i++) {
      if (i > 0) sb.Append(' ');
      sb.Append(b[off + i].ToString("x2"));
    }
    return sb.ToString();
  }

  // ---- reading the capture ---------------------------------------------------------
  class Pkt { public int LinkType; public byte[] Data; }

  static IEnumerable<Pkt> Packets(byte[] all, StringBuilder sb) {
    var list = new List<Pkt>();
    if (all.Length < 24) return list;
    if (all[0] == 0x0a && all[1] == 0x0d && all[2] == 0x0d && all[3] == 0x0a) {
      bool le = true;
      if (all.Length >= 12) le = all[8] == 0x4d && all[9] == 0x3c && all[10] == 0x2b && all[11] == 0x1a;
      var linkTypes = new List<int>();
      int off = 0;
      while (off + 12 <= all.Length) {
        uint type = U32(all, off, le);
        uint blen = U32(all, off + 4, le);
        if (type == 0x0A0D0D0A) {
          le = all[off + 8] == 0x4d && all[off + 9] == 0x3c && all[off + 10] == 0x2b && all[off + 11] == 0x1a;
          type = U32(all, off, le); blen = U32(all, off + 4, le);
        }
        if (blen < 12 || off + blen > all.Length) break;
        if (type == 1) {
          int lt = U16(all, off + 8, le);
          linkTypes.Add(lt);
        } else if (type == 6) {
          uint iface = U32(all, off + 8, le);
          uint caplen = U32(all, off + 20, le);
          int lt = linkTypes.Count > 0 ? linkTypes[(int)Math.Min(iface, (uint)(linkTypes.Count - 1))] : 1;
          var p = new Pkt();
          p.LinkType = lt;
          int start = off + 28;
          int n = (int)Math.Min(caplen, (uint)Math.Max(0, all.Length - start));
          p.Data = new byte[n];
          Array.Copy(all, start, p.Data, 0, n);
          list.Add(p);
        } else if (type == 3) {
          int start = off + 12;
          var p = new Pkt();
          p.LinkType = linkTypes.Count > 0 ? linkTypes[0] : 1;
          p.Data = new byte[Math.Max(0, all.Length - start)];
          Array.Copy(all, start, p.Data, 0, p.Data.Length);
          list.Add(p);
        }
        off += (int)blen;
      }
      return list;
    }
    // classic pcap
    if (all.Length >= 24) {
      uint magic = U32(all, 0, true);
      bool le = magic == 0xa1b2c3d4;
      uint link = U32(all, 20, le);
      int off = 24;
      while (off + 16 <= all.Length) {
        uint caplen = U32(all, off + 8, le);
        int start = off + 16;
        if (start + caplen > all.Length) break;
        var p = new Pkt();
        p.LinkType = (int)link;
        p.Data = new byte[caplen];
        Array.Copy(all, start, p.Data, 0, (int)caplen);
        list.Add(p);
        off = start + (int)caplen;
      }
    }
    return list;
  }

  static uint U32(byte[] b, int o, bool le) {
    if (o + 4 > b.Length) return 0;
    if (le) return (uint)(b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24));
    return (uint)((b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3]);
  }

  static int U16(byte[] b, int o, bool le) {
    if (o + 2 > b.Length) return 0;
    if (le) return b[o] | (b[o + 1] << 8);
    return (b[o] << 8) | b[o + 1];
  }

  // returns src, sport, dst, dport, seq, payload
  static object[] Tcp(byte[] frame) {
    byte[] p = frame;
    if (p == null || p.Length < 20) return null;
    if ((p[0] >> 4) != 4) {
      // ethernet: skip the header and try again
      if (p.Length > 34) {
        int off = 14;
        if (p.Length > 16 && ((p[12] << 8) | p[13]) == 0x8100) off = 18;
        if (((p[off - 2] << 8) | p[off - 1]) != 0x0800) return null;
        var inner = new byte[p.Length - off];
        Array.Copy(p, off, inner, 0, inner.Length);
        return Tcp(inner);
      }
      return null;
    }
    int ihl = (p[0] & 0x0f) * 4;
    if (p.Length < ihl + 20 || p[9] != 6) return null;
    int total = (p[2] << 8) | p[3];
    if (total > p.Length) total = p.Length;
    if ((p[6] & 0x20) != 0) return null;
    int sport = (p[ihl] << 8) | p[ihl + 1];
    int dport = (p[ihl + 2] << 8) | p[ihl + 3];
    uint seq = (uint)((p[ihl + 4] << 24) | (p[ihl + 5] << 16) | (p[ihl + 6] << 8) | p[ihl + 7]);
    int dataOff = (p[ihl + 12] >> 4) * 4;
    if (dataOff < 20 || ihl + dataOff > total) return null;
    int plen = total - ihl - dataOff;
    var payload = new byte[Math.Max(0, plen)];
    if (plen > 0) Array.Copy(p, ihl + dataOff, payload, 0, plen);
    return new object[] {
      p[12] + "." + p[13] + "." + p[14] + "." + p[15], sport,
      p[16] + "." + p[17] + "." + p[18] + "." + p[19], dport,
      seq, payload
    };
  }
}
'@

# Turns the watch capture into text: printed into the run's log, and written to a file the
# user can open instead if he prefers. Nothing here needs a driver, a hosts change, or a
# file transfer - it is the same capture the watch already takes, read in the same process.
function Write-EsroGatewayFrames {
  param(
    [string]$CapturePath,
    [int]$GatewayPort = 11101,
    [int]$AgentPort = 18017,
    [int]$GatewayLimit = 120,
    [int]$AgentLimit = 20
  )
  if (-not ('EsroFrames' -as [type])) { Initialize-EsroNet }
  $text = [EsroFrames]::Dump($CapturePath, $GatewayPort, $AgentPort, $GatewayLimit, $AgentLimit)
  $written = @()
  # next to the exe, because that is where he can find it
  try {
    $exe = [System.Reflection.Assembly]::GetEntryAssembly()
    if ($exe) {
      $dir = [System.IO.Path]::GetDirectoryName($exe.Location)
      if ($dir) {
        $target = Join-Path $dir 'gateway-frames.txt'
        Set-Content -Path $target -Value $text -Encoding UTF8
        $written += $target
      }
    }
  } catch { Write-Detail ('could not write the frames next to the exe: ' + $_.Exception.Message) }
  try {
    if ($script:SessionDir -and (Test-Path $script:SessionDir)) {
      $target2 = Join-Path $script:SessionDir 'gateway-frames.txt'
      Set-Content -Path $target2 -Value $text -Encoding UTF8
      $written += $target2
    }
  } catch { Write-Detail ('could not write the frames into the session folder: ' + $_.Exception.Message) }
  if ($written.Count -gt 0) { Write-Action 'frames' ('the same text is in ' + ($written -join ' and ')) }
  return $text
}
