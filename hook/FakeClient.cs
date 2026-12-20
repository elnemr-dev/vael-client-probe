using System;
using System.Net;
using System.Net.Sockets;

namespace FakeClient
{
    /// <summary>A stand-in for the game client: it opens one outbound connection and says where it
    /// ended up. Used only to prove the hook rewrites the destination.</summary>
    static class Program
    {
        static int Main(string[] args)
        {
            var ip = IPAddress.Parse(args[0]);
            var port = int.Parse(args[1]);
            var s = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
            s.Blocking = false;
            try
            {
                s.Connect(new IPEndPoint(ip, port));
            }
            catch (SocketException ex)
            {
                if (ex.SocketErrorCode != SocketError.WouldBlock && ex.SocketErrorCode != SocketError.InProgress)
                {
                    Console.WriteLine("connect failed at once: " + ex.SocketErrorCode);
                    return 1;
                }
            }
            if (!s.Poll(3000000, SelectMode.SelectWrite))
            {
                Console.WriteLine("connect did not complete within 3 seconds");
                return 2;
            }
            var remote = (IPEndPoint)s.RemoteEndPoint;
            Console.WriteLine("connected to " + remote.Address + ":" + remote.Port);
            s.Close();
            return 0;
        }
    }
}
