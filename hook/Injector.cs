using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace EsroHuntInjector
{
    /// <summary>
    /// Starts the game client and puts Hook.dll inside it before the client runs a single line of
    /// its own. The DLL only rewrites where the client's connect() goes; nothing is read from the
    /// client and nothing in it is patched beyond loading a module.
    ///
    /// Usage: EsroHuntInjector.exe <client exe> <hook dll> [seconds to watch] [client args...]
    /// </summary>
    static class Program
    {
        [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
        [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr VirtualAllocEx(IntPtr h, IntPtr addr, int size, uint type, uint protect);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool WriteProcessMemory(IntPtr h, IntPtr addr, byte[] buf, int size, out IntPtr written);
        [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateRemoteThread(IntPtr h, IntPtr attr, int stack, IntPtr start, IntPtr param, uint flags, out int tid);
        [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr h, uint ms);
        [DllImport("kernel32.dll")] static extern bool GetExitCodeThread(IntPtr h, out IntPtr code);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);
        [DllImport("kernel32.dll", CharSet = CharSet.Ansi)] static extern IntPtr GetProcAddress(IntPtr mod, string name);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool CloseHandle(IntPtr h);

        const uint PROCESS_ALL = 0x1F0FFF;

        static int Main(string[] args)
        {
            if (args.Length < 2)
            {
                Console.WriteLine("usage: EsroHuntInjector.exe <client exe> <hook dll> [watch seconds] [client args...]");
                return 2;
            }
            var exe = Path.GetFullPath(args[0]);
            var dll = Path.GetFullPath(args[1]);
            int watch = 0;
            int firstArg = 2;
            if (args.Length > 2)
            {
                int w;
                if (int.TryParse(args[2], out w)) { watch = w; firstArg = 3; }
            }
            if (!File.Exists(exe)) { Console.WriteLine("the client exe is not there: " + exe); return 3; }
            if (!File.Exists(dll)) { Console.WriteLine("the hook dll is not there: " + dll); return 3; }

            var si = new STARTUPINFO();
            si.cb = Marshal.SizeOf(si);
            var sb = new StringBuilder("\"" + exe + "\"");
            for (int i = firstArg; i < args.Length; i++) sb.Append(' ').Append(args[i]);
            PROCESS_INFORMATION pi;
            const uint CREATE_SUSPENDED = 0x00000004;
            if (!CreateProcess(exe, sb, IntPtr.Zero, IntPtr.Zero, false, CREATE_SUSPENDED, IntPtr.Zero, Path.GetDirectoryName(exe), ref si, out pi))
            {
                Console.WriteLine("the client could not be started, win32 error " + Marshal.GetLastWin32Error());
                return 4;
            }

            var proc = Process.GetProcessById(pi.dwProcessId);
            bool loaded = false;
            try
            {
                IntPtr h = OpenProcess(PROCESS_ALL, false, pi.dwProcessId);
                if (h == IntPtr.Zero) { Console.WriteLine("the client process could not be opened for injection, win32 error " + Marshal.GetLastWin32Error()); }
                else
                {
                    var bytes = Encoding.Unicode.GetBytes(dll + "\0");
                    IntPtr mem = VirtualAllocEx(h, IntPtr.Zero, bytes.Length, 0x3000, 0x04);
                    IntPtr written;
                    if (mem == IntPtr.Zero || !WriteProcessMemory(h, mem, bytes, bytes.Length, out written))
                        Console.WriteLine("the hook path could not be written into the client, win32 error " + Marshal.GetLastWin32Error());
                    else
                    {
                        IntPtr load = GetProcAddress(GetModuleHandle("kernel32.dll"), "LoadLibraryW");
                        int tid;
                        IntPtr th = CreateRemoteThread(h, IntPtr.Zero, 0, load, mem, 0, out tid);
                        if (th == IntPtr.Zero)
                            Console.WriteLine("the client refused the hook thread, win32 error " + Marshal.GetLastWin32Error() + " - antivirus or the guard is blocking the injection");
                        else
                        {
                            WaitForSingleObject(th, 15000);
                            IntPtr code;
                            GetExitCodeThread(th, out code);
                            loaded = code != IntPtr.Zero;
                            Console.WriteLine(loaded ? "hook loaded into the client" : "the hook did not load inside the client");
                            CloseHandle(th);
                        }
                    }
                    CloseHandle(h);
                }
            }
            catch (Exception ex) { Console.WriteLine("injection failed: " + ex.Message); }

            ResumeThread(pi.hThread);
            Console.WriteLine("client running, pid " + pi.dwProcessId);

            if (watch > 0)
            {
                var sw = Stopwatch.StartNew();
                while (sw.Elapsed.TotalSeconds < watch)
                {
                    if (proc.HasExited)
                    {
                        Console.WriteLine("the client exited " + (int)sw.Elapsed.TotalMilliseconds + " ms after injection, code " + proc.ExitCode +
                                          " - that is the guard or antivirus noticing, not the game closing on its own");
                        return 6;
                    }
                    Thread.Sleep(250);
                }
                Console.WriteLine("the client was still alive after " + watch + " seconds");
            }
            return loaded ? 0 : 5;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct STARTUPINFO
        {
            public int cb; public string lpReserved, lpDesktop, lpTitle;
            public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
            public short wShowWindow, cbReserved2; public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool CreateProcess(string app, StringBuilder cmd, IntPtr pa, IntPtr ta, bool inherit,
            uint flags, IntPtr env, string dir, ref STARTUPINFO si, out PROCESS_INFORMATION pi);

        [DllImport("kernel32.dll")] static extern uint ResumeThread(IntPtr h);
    }
}
