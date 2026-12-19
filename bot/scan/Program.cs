using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace EsroScan
{
    // A reader and nothing else: it looks at processes and windows, prints what it sees,
    // and never clicks, types, launches or closes anything.
    static class Program
    {
        [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
        [DllImport("user32.dll")] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
        [DllImport("user32.dll")] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out int pid);
        delegate bool EnumProc(IntPtr h, IntPtr l);
        [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }

        [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool CloseHandle(IntPtr h);
        [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr proc, uint access, out IntPtr token);
        [DllImport("advapi32.dll", SetLastError = true)] static extern bool GetTokenInformation(IntPtr token, int cls, IntPtr info, int len, out int ret);
        [DllImport("advapi32.dll")] static extern byte GetSidSubAuthorityCount(IntPtr sid);
        [DllImport("advapi32.dll")] static extern IntPtr GetSidSubAuthority(IntPtr sid, int index);

        static int Rid(int pid)
        {
            IntPtr p = OpenProcess(0x1000, false, pid);
            if (p == IntPtr.Zero) p = OpenProcess(0x0400, false, pid);
            if (p == IntPtr.Zero) return -1;
            IntPtr tok = IntPtr.Zero;
            try
            {
                if (!OpenProcessToken(p, 0x0008, out tok)) return -1;
                int len = 0;
                GetTokenInformation(tok, 25, IntPtr.Zero, 0, out len);
                if (len <= 0) return -1;
                IntPtr buf = Marshal.AllocHGlobal(len);
                try
                {
                    int ret = 0;
                    if (!GetTokenInformation(tok, 25, buf, len, out ret)) return -1;
                    IntPtr sid = Marshal.ReadIntPtr(buf);
                    if (sid == IntPtr.Zero) return -1;
                    byte count = GetSidSubAuthorityCount(sid);
                    if (count == 0) return -1;
                    IntPtr sub = GetSidSubAuthority(sid, count - 1);
                    if (sub == IntPtr.Zero) return -1;
                    return Marshal.ReadInt32(sub);
                }
                finally { Marshal.FreeHGlobal(buf); }
            }
            finally { if (tok != IntPtr.Zero) CloseHandle(tok); CloseHandle(p); }
        }

        static string Level(int pid)
        {
            int r = Rid(pid);
            if (r < 0) return "unreadable (runs higher than this program, most likely)";
            if (r >= 0x5000) return "protected (0x" + r.ToString("X") + ")";
            if (r >= 0x4000) return "system";
            if (r >= 0x3000) return "high (elevated)";
            if (r >= 0x2000) return "medium (normal)";
            if (r >= 0x1000) return "low";
            return "untrusted";
        }

        static readonly List<string> lines = new List<string>();

        static void W(string s)
        {
            Console.WriteLine(s);
            lines.Add(s);
        }

        static bool Interesting(string name)
        {
            if (string.IsNullOrEmpty(name)) return false;
            string n = name.ToLowerInvariant();
            return n.Contains("sro") || n.Contains("silk") || n.Contains("vtx") || n.Contains("macro");
        }

        class Win
        {
            public IntPtr H;
            public int Pid;
            public string Proc = "";
            public string Class = "";
            public string Title = "";
            public bool Visible;
            public int W, Hh;
        }

        static int Main(string[] args)
        {
            try { Console.OutputEncoding = new UTF8Encoding(false); } catch { }
            int me = Process.GetCurrentProcess().Id;

            W("EsroScan 1.0  " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"));
            W("windows " + Environment.OSVersion.VersionString + ", 64-bit process: " + Environment.Is64BitProcess);
            W("this program: pid " + me + ", integrity " + Level(me));
            W("it only reads: it does not click, type, launch or close anything.");
            W("");

            W("processes whose name contains sro, silk, vtx or macro:");
            int found = 0;
            Process[] all;
            try { all = Process.GetProcesses(); }
            catch (Exception ex) { W("  could not list processes: " + ex.Message); all = new Process[0]; }
            var mine = new List<string>();
            foreach (var p in all)
            {
                string name = "";
                try { name = p.ProcessName; } catch { continue; }
                if (!Interesting(name)) continue;
                found++;
                string started = "";
                try { started = p.StartTime.ToString("HH:mm:ss"); } catch { started = "?"; }
                string path = "";
                try { path = p.MainModule.FileName; } catch { path = "(not readable)"; }
                mine.Add("  pid " + p.Id + "  " + name + "  integrity " + Level(p.Id) + "  started " + started + "  " + path);
            }
            if (found == 0) W("  none");
            else foreach (var l in mine) W(l);
            W("");

            var wins = new List<Win>();
            EnumWindows(delegate (IntPtr h, IntPtr l)
            {
                var w = new Win { H = h };
                GetWindowThreadProcessId(h, out w.Pid);
                var cls = new StringBuilder(256);
                GetClassName(h, cls, 256);
                var ttl = new StringBuilder(256);
                GetWindowText(h, ttl, 256);
                RECT r;
                if (!GetWindowRect(h, out r)) return true;
                w.Class = cls.ToString();
                w.Title = ttl.ToString();
                w.Visible = IsWindowVisible(h);
                w.W = r.R - r.L;
                w.Hh = r.B - r.T;
                try { using (var p = Process.GetProcessById(w.Pid)) w.Proc = p.ProcessName; } catch { w.Proc = "?"; }
                wins.Add(w);
                return true;
            }, IntPtr.Zero);

            wins.Sort(delegate (Win a, Win b)
            {
                int c = string.Compare(a.Proc, b.Proc, StringComparison.OrdinalIgnoreCase);
                if (c != 0) return c;
                return a.Pid.CompareTo(b.Pid);
            });

            W("top-level windows (" + wins.Count + "):");
            foreach (var w in wins)
            {
                W("  hwnd 0x" + w.H.ToInt64().ToString("X8")
                    + "  pid " + w.Pid
                    + "  " + (w.Proc == "" ? "?" : w.Proc)
                    + "  class \"" + w.Class + "\""
                    + "  visible " + (w.Visible ? "yes" : "no")
                    + "  " + w.W + "x" + w.Hh
                    + "  integrity " + Level(w.Pid)
                    + "  title \"" + w.Title + "\"");
            }
            W("");
            W("windows whose class or process looks like the game:");
            int game = 0;
            foreach (var w in wins)
            {
                string c = w.Class.ToLowerInvariant();
                string pr = w.Proc.ToLowerInvariant();
                if (!(c.Contains("maxiguard") || pr.Contains("sro") || pr.Contains("vtx") || pr.Contains("silk") || pr.Contains("macro"))) continue;
                game++;
                W("  hwnd 0x" + w.H.ToInt64().ToString("X8") + "  pid " + w.Pid + "  " + w.Proc + "  class \"" + w.Class + "\"  " + w.W + "x" + w.Hh + "  visible " + (w.Visible ? "yes" : "no"));
            }
            if (game == 0) W("  none");

            string outPath = Path.Combine(Path.GetDirectoryName(Process.GetCurrentProcess().MainModule.FileName), "EsroScan.txt");
            try
            {
                File.WriteAllLines(outPath, lines.ToArray(), new UTF8Encoding(true));
                W("");
                W("saved to: " + outPath);
                W("send that file back.");
            }
            catch (Exception ex) { W("could not save the text file: " + ex.Message); }

            if (Environment.UserInteractive)
            {
                Console.WriteLine();
                Console.WriteLine("Press Enter to close.");
                try { Console.ReadLine(); } catch { }
            }
            return 0;
        }
    }
}
