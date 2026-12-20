using System;
using System.Collections.Generic;
using System.Net;
using System.Runtime.InteropServices;

namespace EsroHunt
{
    /// <summary>
    /// Which ports the client has connections to, read from the system's own TCP table. That is how
    /// we tell the login connection from the game connection without a relay in the path: the login
    /// port comes up when the account is accepted, and the game port comes up when the character is
    /// taken into the world.
    /// </summary>
    static class Net
    {
        [DllImport("iphlpapi.dll", SetLastError = true)]
        static extern uint GetExtendedTcpTable(IntPtr table, ref int size, bool order, int af, int tableClass, uint reserved);

        const int AF_INET = 2, TCP_TABLE_OWNER_PID_ALL = 5, MIB_TCP_STATE_ESTAB = 5;

        public static HashSet<int> RemotePorts(int pid)
        {
            var ports = new HashSet<int>();
            int size = 0;
            GetExtendedTcpTable(IntPtr.Zero, ref size, false, AF_INET, TCP_TABLE_OWNER_PID_ALL, 0);
            if (size <= 0) return ports;
            IntPtr buf = Marshal.AllocHGlobal(size);
            try
            {
                if (GetExtendedTcpTable(buf, ref size, false, AF_INET, TCP_TABLE_OWNER_PID_ALL, 0) != 0) return ports;
                int count = Marshal.ReadInt32(buf);
                IntPtr row = buf + 4;
                for (int i = 0; i < count; i++, row += 24)
                {
                    uint state = (uint)Marshal.ReadInt32(row, 0);
                    if (state != MIB_TCP_STATE_ESTAB) continue;
                    int remotePort = ((Marshal.ReadInt32(row, 12) & 0xFF) << 8) | ((Marshal.ReadInt32(row, 12) >> 8) & 0xFF);
                    int owner = Marshal.ReadInt32(row, 20);
                    if (owner == pid) ports.Add(remotePort);
                }
            }
            catch { }
            finally { Marshal.FreeHGlobal(buf); }
            return ports;
        }

        public static bool ConnectedTo(int pid, int port)
        {
            return RemotePorts(pid).Contains(port);
        }
    }
}
