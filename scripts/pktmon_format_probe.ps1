# Temporary: can a raw socket (SIO_RCVALL, admin, no driver) give us live TCP payloads
# in BOTH directions? pktmon real-time only prints one-line summaries with no payload,
# so this decides the transport for the bot's packet reader.
$ErrorActionPreference = 'Continue'

$cs = @'
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

public class RawSniff {
  Socket s; Thread t; volatile bool run;
  public IPAddress local;
  public int outPkts, inPkts, tcpPkts;
  public List<string> outPayloads = new List<string>();
  public List<string> inPayloads = new List<string>();
  public string err = "";

  public void Start(string localIp) {
    local = IPAddress.Parse(localIp);
    s = new Socket(AddressFamily.InterNetwork, SocketType.Raw, ProtocolType.IP);
    s.Bind(new IPEndPoint(local, 0));
    s.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.HeaderIncluded, true);
    byte[] inVal = BitConverter.GetBytes(1);
    byte[] outVal = new byte[4];
    s.IOControl(unchecked((int)0x98000001), inVal, outVal);
    run = true;
    t = new Thread(Loop); t.IsBackground = true; t.Start();
  }
  public void Stop() {
    run = false;
    try { if (s != null) s.Close(); } catch { }
  }
  void Loop() {
    byte[] buf = new byte[65575];
    while (run) {
      try {
        int n = s.Receive(buf);
        Parse(buf, n);
      } catch (Exception e) {
        if (!run) break;
        err = e.Message;
        Thread.Sleep(10);
      }
    }
  }
  void Parse(byte[] b, int n) {
    if (n < 20) return;
    int ihl = (b[0] & 0x0f) * 4;
    if (ihl < 20 || n < ihl + 20) return;
    if (b[9] != 6) return;
    tcpPkts++;
    string src = b[12] + "." + b[13] + "." + b[14] + "." + b[15];
    string dst = b[16] + "." + b[17] + "." + b[18] + "." + b[19];
    int sport = (b[ihl] << 8) | b[ihl + 1];
    int dport = (b[ihl + 2] << 8) | b[ihl + 3];
    int doff = (b[ihl + 12] >> 4) * 4;
    int poff = ihl + doff;
    int plen = n - poff;
    bool outbound = src == local.ToString();
    if (outbound) outPkts++; else inPkts++;
    if (plen <= 0) return;
    string text = Encoding.ASCII.GetString(b, poff, Math.Min(plen, 200));
    if (outbound) { if (outPayloads.Count < 20) outPayloads.Add(sport + ">" + dport + " " + text.Replace("\r", " ").Replace("\n", " ")); }
    else { if (inPayloads.Count < 20) inPayloads.Add(sport + ">" + dport + " " + text.Replace("\r", " ").Replace("\n", " ")); }
  }
}
'@
Add-Type -TypeDefinition $cs

# primary IPv4 address, the one with the default route
$ip = (Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -ne $null } | Select-Object -First 1).IPv4Address.IPAddress
Write-Output ("local ip: " + $ip)

$sn = New-Object RawSniff
try {
  $sn.Start($ip)
  Write-Output 'raw socket open'
} catch {
  Write-Output ('raw socket failed: ' + $_.Exception.Message)
  exit 0
}
Start-Sleep -Milliseconds 300

$marker = 'RAWSOCKMARKER12345'
try {
  $c = New-Object System.Net.Sockets.TcpClient
  $c.Connect('example.com', 80)
  $st = $c.GetStream()
  $msg = [Text.Encoding]::ASCII.GetBytes("GET /$marker HTTP/1.0`r`nHost: example.com`r`n`r`n")
  $st.Write($msg, 0, $msg.Length); $st.Flush()
  $buf = New-Object byte[] 1024
  $read = $st.Read($buf, 0, $buf.Length)
  Write-Output ('read ' + $read + ' bytes back: ' + [Text.Encoding]::ASCII.GetString($buf, 0, [Math]::Min(40, $read)).Replace("`r", " ").Replace("`n", " "))
  $c.Close()
} catch { Write-Output ('tcp test failed: ' + $_.Exception.Message) }

Start-Sleep -Milliseconds 800
$sn.Stop()
Start-Sleep -Milliseconds 200

Write-Output ('tcp packets seen: ' + $sn.tcpPkts + ', outbound ' + $sn.outPkts + ', inbound ' + $sn.inPkts)
Write-Output ('socket error: ' + $sn.err)
Write-Output '--- outbound payloads (first 10)'
$sn.outPayloads | Select-Object -First 10 | ForEach-Object { Write-Output ('  ' + $_) }
Write-Output '--- inbound payloads (first 10)'
$sn.inPayloads | Select-Object -First 10 | ForEach-Object { Write-Output ('  ' + $_) }
Write-Output ('marker found outbound: ' + [bool]($sn.outPayloads | Where-Object { $_ -like "*$marker*" }))
Write-Output ('http answer found inbound: ' + [bool]($sn.inPayloads | Where-Object { $_ -like '*HTTP/1*' }))
