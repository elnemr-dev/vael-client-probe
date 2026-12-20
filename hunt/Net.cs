using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace EsroHunt
{
    /// <summary>
    /// The client's own TCP connections, read from the system table. MIB_TCPROW_OWNER_PID is
    /// state, local address, local port, remote address, remote port, owning pid - the remote port
    /// is the fourth dword, not the third, and both ports are stored in network byte order in the
    /// low sixteen bits.
    /// </summary>
    static class Net
    {
        [DllImport("iphlpapi.dll", SetLastError = true)]
        static extern uint GetExtendedTcpTable(IntPtr table, ref int size, bool order, int af, int tableClass, uint reserved);

        const int AF_INET = 2, TCP_TABLE_OWNER_PID_ALL = 5;

        public class Conn
        {
            public uint State;
            public string Local;
            public string Remote;
            public int RemotePort;
        }

        public static List<Conn> Connections(int pid)
        {
            var list = new List<Conn>();
            int size = 0;
            GetExtendedTcpTable(IntPtr.Zero, ref size, false, AF_INET, TCP_TABLE_OWNER_PID_ALL, 0);
            if (size <= 0) return list;
            IntPtr buf = Marshal.AllocHGlobal(size);
            try
            {
                if (GetExtendedTcpTable(buf, ref size, false, AF_INET, TCP_TABLE_OWNER_PID_ALL, 0) != 0) return list;
                int count = Marshal.ReadInt32(buf);
                IntPtr row = buf + 4;
                for (int i = 0; i < count; i++, row += 24)
                {
                    int owner = Marshal.ReadInt32(row, 20);
                    if (owner != pid) continue;
                    var c = new Conn { State = (uint)Marshal.ReadInt32(row, 0) };
                    c.Local = Addr(Marshal.ReadInt32(row, 4)) + ":" + Port(Marshal.ReadInt32(row, 8));
                    c.Remote = Addr(Marshal.ReadInt32(row, 12));
                    c.RemotePort = Port(Marshal.ReadInt32(row, 16));
                    list.Add(c);
                }
            }
            catch { }
            finally { Marshal.FreeHGlobal(buf); }
            return list;
        }

        static string Addr(int raw)
        {
            var b = BitConverter.GetBytes(raw);
            return b[0] + "." + b[1] + "." + b[2] + "." + b[3];
        }

        static int Port(int raw)
        {
            return ((raw & 0xFF) << 8) | ((raw >> 8) & 0xFF);
        }

        public static bool ConnectedTo(int pid, int remotePort)
        {
            foreach (var c in Connections(pid)) if (c.RemotePort == remotePort && (c.State == 5 || c.State == 3 || c.State == 4)) return true;   // established or on its way
            return false;
        }

        public static string Describe(int pid)
        {
            var list = Connections(pid);
            if (list.Count == 0) return "the client owns no TCP connections at all";
            var parts = new List<string>();
            foreach (var c in list) parts.Add(c.Local + " -> " + c.Remote + ":" + c.RemotePort + " state " + c.State);
            return string.Join("; ", parts.ToArray());
        }
    }
}
