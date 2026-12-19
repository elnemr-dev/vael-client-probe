# esro-relay.ps1 - a pass-through relay between the client and the server.
#
# The bot listens on a local port, the client connects to it instead of to the server, and the
# relay opens the real connection and copies bytes both ways unchanged. Because the relay owns
# both sockets, it can also read every byte (the same parser the capture path uses) and, later,
# write a frame to the server on the client's behalf - which is the only way to send a packet
# without touching the game's process.
#
# Nothing here changes the game's files or its memory. The client is pointed at the relay by
# whatever configuration file it reads its server address from; if there is no such file, this
# cannot be used at all.

$script:EsroRelaySource = @'
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Sockets;
using System.Threading;

public class EsroRelay {
  TcpListener listener;
  Thread acceptThread;
  volatile bool running;
  public string Error = "";
  public long Connections, BytesUp, BytesDown, Injected;
  public string ListenOn = "";
  public string Target = "";

  public int LocalPort;

  public void Start(int listenPort, string serverHost, int serverPort) {
    Start(listenPort, serverHost, serverPort, 0);
  }

  public void Start(int listenPort, string serverHost, int serverPort, int localPort) {
    LocalPort = localPort;
    listener = new TcpListener(IPAddress.Loopback, listenPort);
    listener.Start();
    ListenOn = "127.0.0.1:" + listenPort;
    Target = serverHost + ":" + serverPort + (localPort > 0 ? " (from local port " + localPort + ")" : "");
    running = true;
    acceptThread = new Thread(delegate () { AcceptLoop(serverHost, serverPort); });
    acceptThread.IsBackground = true;
    acceptThread.Start();
  }

  void AcceptLoop(string host, int port) {
    while (running) {
      TcpClient client = null;
      try { client = listener.AcceptTcpClient(); }
      catch (Exception e) { if (!running) break; Error = e.Message; Thread.Sleep(50); continue; }
      try {
        // Pinned when the redirect is in use: the filter that catches the client's packets
        // has to be able to tell the relay's own connection to the server apart from it.
        var server = LocalPort > 0 ? new TcpClient(new IPEndPoint(IPAddress.Any, LocalPort)) : new TcpClient();
        server.Connect(host, port);
        Connections++;
        client.NoDelay = true; server.NoDelay = true;
        var up = client.GetStream();
        var down = server.GetStream();
        Pump(up, down, true);
        Pump(down, up, false);
      } catch (Exception e) {
        Error = "connect to the server failed: " + e.Message;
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
          if (fromClient) BytesUp += n; else BytesDown += n;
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

  public void Stop() {
    running = false;
    try { if (listener != null) listener.Stop(); } catch { }
  }

  public string Status() {
    return "relay " + ListenOn + " -> " + Target + ": " + Connections + " connection(s), " +
      BytesUp + " bytes from the client, " + BytesDown + " bytes from the server" +
      (Injected > 0 ? ", " + Injected + " frames injected" : "") +
      (Error.Length > 0 ? ", error " + Error : "");
  }
}
'@
