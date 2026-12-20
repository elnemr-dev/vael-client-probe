using System;
using System.Net.Sockets;
using System.Threading;

// A stand-in for sBot, for testing the recorder only: it opens one connection, waits for the
// server's first packet, sends one frame of its own, and holds the connection open.
class Sbot
{
    static void Main(string[] args)
    {
        string host = args.Length > 0 ? args[0] : "51.254.3.210";
        int port = args.Length > 1 ? int.Parse(args[1]) : 11101;
        int hold = args.Length > 2 ? int.Parse(args[2]) : 15;
        Console.WriteLine("sbot stand-in: connecting to " + host + ":" + port);
        try
        {
            using (var c = new TcpClient())
            {
                c.Connect(host, port);
                var s = c.GetStream();
                Console.WriteLine("connected, local port " + ((System.Net.IPEndPoint)c.Client.LocalEndPoint).Port);
                var buf = new byte[4096];
                s.ReadTimeout = 5000;
                try { int n = s.Read(buf, 0, buf.Length); Console.WriteLine("read " + n + " bytes from the server"); }
                catch (Exception e) { Console.WriteLine("read: " + e.Message); }
                var frame = new byte[6];
                frame[0] = 0; frame[1] = 0;      // length 0
                frame[2] = 0x02; frame[3] = 0x20; // opcode 0x2002, a keepalive
                frame[4] = 0x11; frame[5] = 0x22; // count, crc
                s.Write(frame, 0, frame.Length);
                s.Flush();
                Console.WriteLine("sent one frame, holding the connection for " + hold + " s");
                Thread.Sleep(hold * 1000);
            }
        }
        catch (Exception e) { Console.WriteLine("sbot stand-in failed: " + e.Message); Thread.Sleep(hold * 1000); }
    }
}
