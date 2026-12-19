# Temporary: the raw socket saw outbound payloads but zero inbound. Before giving up on a
# live reader, look at what the inbound bytes actually look like - an Ethernet header where
# we expect an IP header would explain it, and that is a one-line fix.
$ErrorActionPreference = 'Continue'

$cs = @'
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

public class RawSniff2 {
  Socket s; Thread t; volatile bool run;
  public IPAddress local;
  public List<string> sample = new List<string>();
  public int total, tcp80, inbound, outbound, ipAtZero, ethAtZero;
  public string err = "";

  public void Start(string localIp) {
    local = IPAddress.Parse(localIp);
    s = new Socket(AddressFamily.InterNetwork, SocketType.Raw, ProtocolType.IP);
    s.Bind(new IPEndPoint(IPAddress.Any, 0));
    s.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.HeaderIncluded, true);
    byte[] inVal = BitConverter.GetBytes(1);
    byte[] outVal = new byte[4];
    s.IOControl(unchecked((int)0x98000001), inVal, outVal);
    run = true;
    t = new Thread(Loop); t.IsBackground = true; t.Start();
  }
  public void Stop() { run = false; try { if (s != null) s.Close(); } catch { } }

  void Loop() {
    byte[] buf = new byte[65575];
    while (run) {
      try {
        int n = s.Receive(buf);
        if (n > 0) One(buf, n);
      } catch (Exception e) { if (!run) break; err = e.Message; Thread.Sleep(10); }
    }
  }

  void One(byte[] b, int n) {
    total++;
    int off = -1;
    if (n > 20 && (b[0] >> 4) == 4) { off = 0; ipAtZero++; }
    else if (n > 34 && b[12] == 0x08 && b[13] == 0x00) { off = 14; ethAtZero++; }
    if (off < 0) {
      if (sample.Count < 30) sample.Add("no ip header: " + Hex(b, n, 20));
      return;
    }
    int ihl = (b[off] & 0x0f) * 4;
    if (b[off + 9] != 6) return;
    tcp80++;
    int ih = off + ihl;
    int sport = (b[ih] << 8) | b[ih + 1];
    int dport = (b[ih + 2] << 8) | b[ih + 3];
    string src = b[off + 12] + "." + b[off + 13] + "." + b[off + 14] + "." + b[off + 15];
    string dst = b[off + 16] + "." + b[off + 17] + "." + b[off + 18] + "." + b[off + 19];
    bool outb = src == local.ToString();
    if (outb) outbound++; else inbound++;
    if ((sport == 80 || dport == 80) && sample.Count < 30) {
      int doff = (b[ih + 12] >> 4) * 4;
      int plen = n - ih - doff;
      string payload = plen > 0 ? Encoding.ASCII.GetString(b, ih + doff, Math.Min(plen, 60)).Replace("\r", " ").Replace("\n", " ") : "";
      sample.Add((outb ? "OUT " : "IN  ") + "ipOff=" + off + " " + src + ":" + sport + ">" + dst + ":" + dport + " plen=" + plen + " " + payload);
    }
  }

  string Hex(byte[] b, int n, int max) {
    StringBuilder sb = new StringBuilder();
    int k = n < max ? n : max;
    for (int i = 0; i < k; i++) sb.Append(b[i].ToString("x2"));
    return sb.ToString();
  }
}
'@
Add-Type -TypeDefinition $cs

$ip = (Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -ne $null } | Select-Object -First 1).IPv4Address.IPAddress
Write-Output ("local ip: " + $ip)
$sn = New-Object RawSniff2
$sn.Start($ip)
Start-Sleep -Milliseconds 300
try {
  $c = New-Object System.Net.Sockets.TcpClient
  $c.Connect('example.com', 80)
  $st = $c.GetStream()
  $msg = [Text.Encoding]::ASCII.GetBytes("GET /SECONDTEST HTTP/1.0`r`nHost: example.com`r`n`r`n")
  $st.Write($msg, 0, $msg.Length); $st.Flush()
  $buf = New-Object byte[] 2048
  $read = $st.Read($buf, 0, $buf.Length)
  Write-Output ('read back ' + $read + ' bytes')
  $c.Close()
} catch { Write-Output ('tcp failed: ' + $_.Exception.Message) }
Start-Sleep -Milliseconds 800
$sn.Stop()
Write-Output ('total ' + $sn.total + ' ipAtZero ' + $sn.ipAtZero + ' ethAtZero ' + $sn.ethAtZero + ' tcp ' + $sn.tcp80 + ' outbound ' + $sn.outbound + ' inbound ' + $sn.inbound + ' err ' + $sn.err)
Write-Output '--- samples'
$sn.sample | ForEach-Object { Write-Output ('  ' + $_) }
