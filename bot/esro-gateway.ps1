# esro-gateway.ps1 - the gateway hop, and the one field in it that matters.
#
# The client asks its gateway where the game server is. The gateway answers with opcode
# 0xA102: a result byte, a uint32 agent token, a ushort length and the agent's address as a
# string, then the agent's port. The client then opens a second connection to that address.
#
# So the gateway hop is the whole game. If the answer is rewritten to point at our own
# listener, the client walks into the relay by itself and we own the connection it makes -
# nothing has to be patched, no file in the game folder changes, and the game hop never has
# to be touched at the network layer at all.
#
# Everything else on this hop is passed through byte for byte, including the captcha
# challenge the gateway may send (0x2322 / 0x6323): terminating that would break the login.
#
# The layout of A102 is taken from the packet reference for this protocol, not yet from this
# server's own bytes, so every A102 that passes is written to the log as hex before and after
# the rewrite. The first real login through here tells us whether the guess was right.

$script:EsroGatewaySource = @'
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

public class EsroGateway {
  TcpListener listener;
  Thread acceptThread;
  volatile bool running;
  public string Error = "";
  public string ListenOn = "", Target = "";
  public long Connections, BytesUp, BytesDown, Rewritten, Refused;
  public string NewIp = "127.0.0.1";
  public int NewPort;
  // The agent port this server actually uses, known from the captures. It settles the byte
  // order of the port field: whichever reading equals it is the one the client uses.
  public int KnownPort = 18017;
  public List<string> Events = new List<string>();

  void Note(string s) {
    lock (Events) {
      if (Events.Count > 300) Events.RemoveRange(0, 150);
      Events.Add(DateTime.Now.ToString("HH:mm:ss.fff") + "  " + s);
    }
  }

  public string[] Drain() {
    lock (Events) { string[] a = Events.ToArray(); Events.Clear(); return a; }
  }

  public void Start(int listenPort, string host, int port, int newPort) {
    NewPort = newPort;
    listener = new TcpListener(IPAddress.Loopback, listenPort);
    listener.Start();
    ListenOn = "127.0.0.1:" + listenPort;
    Target = host + ":" + port + " -> agent " + NewIp + ":" + newPort;
    running = true;
    acceptThread = new Thread(delegate () { AcceptLoop(host, port); });
    acceptThread.IsBackground = true;
    acceptThread.Start();
    Note("gateway relay listening on " + ListenOn + ", forwarding to " + host + ":" + port + ", and pointing the client at " + NewIp + ":" + newPort);
  }

  void AcceptLoop(string host, int port) {
    while (running) {
      TcpClient client = null;
      try { client = listener.AcceptTcpClient(); }
      catch (Exception e) { if (!running) break; Error = e.Message; Thread.Sleep(50); continue; }
      try {
        var server = new TcpClient();
        server.Connect(host, port);
        Connections++;
        client.NoDelay = true; server.NoDelay = true;
        var up = client.GetStream();
        var down = server.GetStream();
        Pump(up, down, true);
        PumpGateway(down, up);
      } catch (Exception e) {
        Error = "connect to the gateway failed: " + e.Message;
        Note(Error);
        try { client.Close(); } catch { }
      }
    }
  }

  void Pump(NetworkStream from, NetworkStream to, bool fromClient) {
    var t = new Thread(delegate () {
      var buf = new byte[8192];
      try {
        while (running) {
          int n = from.Read(buf, 0, buf.Length);
          if (n <= 0) break;
          BytesUp += n;
          EsroNet.FeedRelay(buf, n, fromClient);
          to.Write(buf, 0, n);
          to.Flush();
        }
      } catch { }
      try { to.Close(); } catch { }
    });
    t.IsBackground = true;
    t.Start();
  }

  // The gateway's answers. A frame can be split across reads, so what arrives is held until
  // a whole frame is there; anything that does not parse as a frame is passed on untouched.
  void PumpGateway(NetworkStream from, NetworkStream to) {
    var t = new Thread(delegate () {
      var buf = new byte[8192];
      var held = new List<byte>();
      try {
        while (running) {
          int n = from.Read(buf, 0, buf.Length);
          if (n <= 0) break;
          BytesDown += n;
          held.AddRange(Slice(buf, n));
          // C# 5 out parameters: the engine is compiled by the PowerShell on his machine.
          int consumed = 0;
          string note = null;
          byte[] pass = Rewrite(held, out consumed, out note);
          if (note != null) Note(note);
          if (consumed > 0) held.RemoveRange(0, consumed);
          if (pass != null && pass.Length > 0) {
            EsroNet.FeedRelay(pass, pass.Length, false);
            to.Write(pass, 0, pass.Length);
            to.Flush();
          }
        }
      } catch { }
      try { to.Close(); } catch { }
    });
    t.IsBackground = true;
    t.Start();
  }

  static byte[] Slice(byte[] b, int n) {
    var r = new byte[n];
    Array.Copy(b, 0, r, 0, n);
    return r;
  }

  // Walks the held bytes as frames. A frame is [u16 length][u16 opcode][00 00][length bytes].
  // A whole frame is written out at once, rewritten if it is an A102. Bytes that cannot be a
  // whole frame yet stay held; a header that cannot be a frame at all is released as-is so a
  // wrong guess here can delay the login but cannot corrupt it.
  public byte[] Rewrite(List<byte> held, out int consumed, out string note) {
    consumed = 0; note = null;
    if (held.Count < 6) return null;
    int len = held[0] | (held[1] << 8);
    if (len <= 0 || len > 65535 - 6 || held.Count < len + 6) {
      if (len > 65535 - 6) { consumed = 1; note = "the stream did not look like frames at this point; one byte was released unchanged"; return Slice(held.ToArray(), 1); }
      return null;                                  // wait for the rest of the frame
    }
    var frame = new byte[len + 6];
    held.CopyTo(0, frame, 0, len + 6);
    consumed = len + 6;
    int opcode = frame[2] | (frame[3] << 8);
    if (opcode != 0xA102) return frame;
    return RewriteA102(frame, out note);
  }

  // result(1) | token(4) | ip length(2) | ip string | port(2)
  public byte[] RewriteA102(byte[] frame, out string note) {
    note = null;
    int opcode = frame[2] | (frame[3] << 8);
    if (opcode != 0xA102) return frame;
    int len = frame[0] | (frame[1] << 8);
    int p = 6;
    if (len < 1 + 4 + 2 + 3 + 2) { Refused++; note = "an A102 arrived that was too short to hold an address (" + len + " bytes): " + Hex(frame, 6, len); return frame; }
    int result = frame[p];
    uint token = (uint)(frame[p + 1] | (frame[p + 2] << 8) | (frame[p + 3] << 16) | (frame[p + 4] << 24));
    int ipLen = frame[p + 5] | (frame[p + 6] << 8);
    int ipAt = p + 7;
    if (ipLen < 3 || ipAt + ipLen + 2 > frame.Length) { Refused++; note = "an A102 arrived whose address length (" + ipLen + ") did not fit: " + Hex(frame, 6, len); return frame; }
    bool nul = frame[ipAt + ipLen - 1] == 0;
    var sb = new StringBuilder();
    for (int i = 0; i < ipLen; i++) { byte c = frame[ipAt + i]; if (c == 0) break; sb.Append((char)c); }
    string oldIp = sb.ToString();
    int portAt = ipAt + ipLen;
    int portLe = frame[portAt] | (frame[portAt + 1] << 8);
    int portBe = (frame[portAt] << 8) | frame[portAt + 1];
    bool le = true;
    if (KnownPort > 0) {
      if (portLe == KnownPort) le = true;
      else if (portBe == KnownPort) le = false;
      else Note("the agent port in this A102 reads " + portLe + " little-endian and " + portBe + " big-endian, neither is the expected " + KnownPort + "; assuming little-endian");
    }
    int oldPort = le ? portLe : portBe;

    string newIp = NewIp + (nul ? "\0" : "");
    var ipBytes = Encoding.ASCII.GetBytes(newIp);
    int newLen = len + (ipBytes.Length - ipLen);
    var outFrame = new byte[newLen + 6];
    Array.Copy(frame, 0, outFrame, 0, ipAt);
    Array.Copy(ipBytes, 0, outFrame, ipAt, ipBytes.Length);
    int np = ipAt + ipBytes.Length;
    outFrame[np] = (byte)(le ? (NewPort & 0xff) : ((NewPort >> 8) & 0xff));
    outFrame[np + 1] = (byte)(le ? ((NewPort >> 8) & 0xff) : (NewPort & 0xff));
    int tailFrom = portAt + 2, tailTo = np + 2;
    Array.Copy(frame, tailFrom, outFrame, tailTo, frame.Length - tailFrom);
    outFrame[0] = (byte)(newLen & 0xff);
    outFrame[1] = (byte)((newLen >> 8) & 0xff);
    outFrame[p + 5] = (byte)(ipBytes.Length & 0xff);
    outFrame[p + 6] = (byte)((ipBytes.Length >> 8) & 0xff);

    Rewritten++;
    note = "A102 rewritten: result " + result + ", token " + token + ", agent " + oldIp + ":" + oldPort +
      " (" + (le ? "little" : "big") + "-endian port) -> " + NewIp + ":" + NewPort +
      "; before " + Hex(frame, 0, frame.Length) + "; after " + Hex(outFrame, 0, outFrame.Length);
    return outFrame;
  }

  static string Hex(byte[] b, int off, int len) {
    var sb = new StringBuilder();
    for (int i = 0; i < len && off + i < b.Length; i++) {
      if (i > 0 && (i % 16) == 0) sb.Append(' ');
      sb.Append(b[off + i].ToString("x2"));
    }
    return sb.ToString();
  }

  public void Stop() {
    running = false;
    try { if (listener != null) listener.Stop(); } catch { }
  }

  public string Status() {
    return "gateway relay " + ListenOn + " -> " + Target + ": " + Connections + " connection(s), " +
      BytesUp + " bytes up, " + BytesDown + " bytes down, " + Rewritten + " A102 rewritten" +
      (Refused > 0 ? ", " + Refused + " A102 refused" : "") + (Error.Length > 0 ? ", error " + Error : "");
  }
}
'@

function Start-EsroGateway {
  param(
    [string]$ServerHost,
    [int]$ServerPort,
    [int]$ListenPort,
    [int]$AgentPort
  )
  if (-not $script:Gateway) {
    if (-not ('EsroNet' -as [type])) { Initialize-EsroNet }
    $script:Gateway = New-Object EsroGateway
  }
  $script:Gateway.Start($ListenPort, $ServerHost, $ServerPort, $AgentPort)
  return $script:Gateway.Status()
}

function Stop-EsroGateway {
  if (-not $script:Gateway) { return '' }
  $status = $script:Gateway.Status()
  $script:Gateway.Stop()
  return $status
}

function Get-EsroGatewayEvents {
  if ($script:Gateway) { return $script:Gateway.Drain() }
  return @()
}
