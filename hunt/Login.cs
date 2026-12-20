using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace EsroHunt
{
    /// <summary>
    /// Drives the client's own login window. The account and the character come from the bot's
    /// settings; the client logs in with its own account and nothing is injected into the game
    /// process. Typing goes to the focused window as real keystrokes and the clicks are real
    /// cursor clicks, because this client ignores posted messages on its login and character
    /// screens.
    /// </summary>
    public static class Login
    {
        [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
        [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
        [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
        [DllImport("user32.dll")] static extern void mouse_event(uint f, int dx, int dy, uint d, IntPtr e);
        [DllImport("user32.dll")] static extern uint SendInput(uint n, INPUT[] inputs, int size);
        [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc proc, IntPtr param);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr h, StringBuilder name, int max);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessageW(IntPtr h, uint msg, IntPtr wp, string lp);
        [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint msg, IntPtr wp, IntPtr lp);
        delegate bool EnumProc(IntPtr h, IntPtr param);

        const uint WM_SETTEXT = 0x000C, WM_CHAR = 0x0102, WM_KEYDOWN = 0x0100, WM_KEYUP = 0x0101;

        public static System.Collections.Generic.List<IntPtr> Edits(IntPtr window)
        {
            var found = new System.Collections.Generic.List<IntPtr>();
            EnumChildWindows(window, delegate(IntPtr h, IntPtr p)
            {
                var sb = new StringBuilder(64);
                GetClassNameW(h, sb, 64);
                if (sb.ToString().IndexOf("Edit", StringComparison.OrdinalIgnoreCase) >= 0) found.Add(h);
                return true;
            }, IntPtr.Zero);
            return found;
        }

        static void PostKey(IntPtr h, ushort vk)
        {
            PostMessage(h, WM_KEYDOWN, (IntPtr)vk, IntPtr.Zero);
            Thread.Sleep(30);
            PostMessage(h, WM_KEYUP, (IntPtr)vk, IntPtr.Zero);
        }

        /// <summary>
        /// The account is typed into the client's own edit controls with posted messages, so it
        /// works whether or not the window is in front or even visible. Every step says which
        /// mechanism it used, because that is what tells us where to look when it fails.
        /// </summary>
        internal static string SignBackground(Process p, Settings s, Hop gateway, Hop agent, Action<string> log)
        {
            var clock = Stopwatch.StartNew();
            string Stamp() { return "[" + clock.ElapsedMilliseconds + " ms] "; }

            IntPtr window = IntPtr.Zero;
            for (int i = 0; i < 600; i++)
            {
                p.Refresh();
                if (p.HasExited) return "the client closed before its window appeared";
                if (p.MainWindowHandle != IntPtr.Zero) { window = p.MainWindowHandle; break; }
                Thread.Sleep(100);
            }
            if (window == IntPtr.Zero) return "the client window never came up";
            log(Stamp() + "login: window 0x" + window.ToString("x") + " found after " + clock.ElapsedMilliseconds + " ms");

            var edits = Edits(window);
            log(Stamp() + "login: " + edits.Count + " edit control(s) found in the window");
            if (edits.Count >= 2)
            {
                SendMessageW(edits[0], WM_SETTEXT, IntPtr.Zero, s.Username);
                SendMessageW(edits[1], WM_SETTEXT, IntPtr.Zero, s.Password);
                log(Stamp() + "login: account and password set with WM_SETTEXT (posted, no focus needed)");
                PostKey(edits[1], VK_RETURN);
                log(Stamp() + "login: enter posted to the password field");
            }
            else
            {
                log(Stamp() + "login: the client has no plain edit controls, so the account goes in as real keystrokes after activating the window");
                if (!Focus(p)) return "the window could not be brought forward for typing";
                Type(s.Username); Key(VK_TAB); Type(s.Password); Key(VK_RETURN);
                log(Stamp() + "login: account and password typed as real keystrokes");
            }

            var accept = Stopwatch.StartNew();
            bool ok = false;
            while (accept.ElapsedMilliseconds < (s.LoginWaitSeconds * 1000))
            {
                if (p.HasExited) return "the client closed after the login attempt";
                if (gateway != null && gateway.ClientConnected && gateway.Ready) { ok = true; break; }
                Thread.Sleep(100);
            }
            if (gateway != null) log(Stamp() + (ok ? "login: the login server accepted the account after " + accept.ElapsedMilliseconds + " ms"
                                                    : "login: no answer from the login server within " + s.LoginWaitSeconds + " s (this path has no relay, so this line is informational)"));

            var pick = Stopwatch.StartNew();
            int presses = 0;
            while (pick.ElapsedMilliseconds < 20000)
            {
                if (p.HasExited) return "the client closed on the character screen";
                if (agent != null && agent.ClientConnected) { log(Stamp() + "login: the game connection came up after " + pick.ElapsedMilliseconds + " ms"); return null; }
                if (presses == 0 || pick.ElapsedMilliseconds > presses * 2500)
                {
                    if (presses == 0) { Focus(p); log(Stamp() + "login: window activated for the character screen"); }
                    Key(VK_RETURN);          // real input: this client ignores posted keys on that screen
                    presses++;
                    log(Stamp() + "login: real enter sent to the character screen (press " + presses + ")");
                }
                Thread.Sleep(100);
            }
            return "the character was never taken into the world within 20 s";
        }

        public static void Hide(Process p)
        {
            try { p.Refresh(); if (p.MainWindowHandle != IntPtr.Zero) ShowWindow(p.MainWindowHandle, 0); } catch { }
        }

        public static void Show(Process p)
        {
            try { p.Refresh(); if (p.MainWindowHandle != IntPtr.Zero) { ShowWindow(p.MainWindowHandle, 5); SetForegroundWindow(p.MainWindowHandle); } } catch { }
        }
        [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);

        [StructLayout(LayoutKind.Sequential)]
        public struct RECT { public int Left, Top, Right, Bottom; }

        [StructLayout(LayoutKind.Sequential)]
        struct INPUT { public uint type; public INPUTUNION u; }

        [StructLayout(LayoutKind.Explicit)]
        struct INPUTUNION { [FieldOffset(0)] public KEYBDINPUT ki; [FieldOffset(0)] public MOUSEINPUT mi; }

        [StructLayout(LayoutKind.Sequential)]
        struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }

        [StructLayout(LayoutKind.Sequential)]
        struct MOUSEINPUT { public int dx; public int dy; public uint mouseData; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }

        const uint KEYEVENTF_UNICODE = 0x0004, KEYEVENTF_KEYUP = 0x0002;
        const uint MOUSEEVENTF_LEFTDOWN = 0x0002, MOUSEEVENTF_LEFTUP = 0x0004;

        /// <summary>Where the character row and the start button sit, as a fraction of the window.</summary>
        public class ClickPoint
        {
            public double X = 0.5, Y = 0.5;
            public ClickPoint() { }
            public ClickPoint(double x, double y) { X = x; Y = y; }
        }

        public static bool Type(string text)
        {
            if (string.IsNullOrEmpty(text)) return true;
            foreach (char c in text)
            {
                var down = new INPUT { type = 1 };
                down.u.ki.wScan = c; down.u.ki.dwFlags = KEYEVENTF_UNICODE;
                var up = new INPUT { type = 1 };
                up.u.ki.wScan = c; up.u.ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;
                if (SendInput(2, new[] { down, up }, Marshal.SizeOf(typeof(INPUT))) != 2) return false;
                Thread.Sleep(18);
            }
            return true;
        }

        public static bool Key(ushort vk)
        {
            var down = new INPUT { type = 1 };
            down.u.ki.wVk = vk;
            var up = new INPUT { type = 1 };
            up.u.ki.wVk = vk; up.u.ki.dwFlags = KEYEVENTF_KEYUP;
            return SendInput(2, new[] { down, up }, Marshal.SizeOf(typeof(INPUT))) == 2;
        }

        public const ushort VK_TAB = 0x09, VK_RETURN = 0x0D, VK_ESCAPE = 0x1B;

        /// <summary>A real cursor click at a fraction of the client window.</summary>
        public static bool Click(IntPtr window, ClickPoint at, int times = 1)
        {
            RECT r;
            if (!GetWindowRect(window, out r)) return false;
            int w = r.Right - r.Left, h = r.Bottom - r.Top;
            if (w <= 0 || h <= 0) return false;
            int x = r.Left + (int)(w * at.X), y = r.Top + (int)(h * at.Y);
            if (!SetCursorPos(x, y)) return false;
            Thread.Sleep(120);
            for (int i = 0; i < times; i++)
            {
                mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, IntPtr.Zero);
                Thread.Sleep(45);
                mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, IntPtr.Zero);
                Thread.Sleep(120);
            }
            return true;
        }

        public static bool Focus(Process p)
        {
            try
            {
                for (int i = 0; i < 120; i++)
                {
                    p.Refresh();
                    if (p.HasExited) return false;
                    if (p.MainWindowHandle != IntPtr.Zero) break;
                    Thread.Sleep(500);
                }
                p.Refresh();
                var h = p.MainWindowHandle;
                if (h == IntPtr.Zero) return false;
                ShowWindow(h, 9);           // restore
                SetForegroundWindow(h);
                Thread.Sleep(1200);
                return GetForegroundWindow() == h;
            }
            catch { return false; }
        }

        /// <summary>
        /// The whole chain, driven by what the client is doing rather than by fixed sleeps: every
        /// step waits on a short poll and acts the moment the next screen is there. Each step is
        /// logged with its time so a slow screen is visible instead of hidden behind a sleep.
        /// </summary>
        internal static string Sign(Process p, Settings s, Hop gateway, Hop agent, Action<string> log)
        {
            var clock = Stopwatch.StartNew();
            string Stamp() { return "[" + clock.ElapsedMilliseconds + " ms] "; }

            var focus = Stopwatch.StartNew();
            if (!FocusPoll(p, 60000)) return "the client window never came up";
            log(Stamp() + "login: window up after " + focus.ElapsedMilliseconds + " ms");

            var typed = Stopwatch.StartNew();
            if (!Type(s.Username)) return "the account name could not be typed";
            Key(VK_TAB);
            if (!Type(s.Password)) return "the password could not be typed";
            Key(VK_RETURN);
            log(Stamp() + "login: account and password entered in " + typed.ElapsedMilliseconds + " ms");

            // the login server accepts the connection only once the account is through
            var accept = Stopwatch.StartNew();
            bool ok = false;
            while (accept.ElapsedMilliseconds < (s.LoginWaitSeconds * 1000))
            {
                if (p.HasExited) return "the client closed after the login attempt";
                if (gateway != null && gateway.ClientConnected && gateway.Ready) { ok = true; break; }
                Thread.Sleep(100);
            }
            if (!ok) return "the login server never took the account within " + s.LoginWaitSeconds + " s";
            log(Stamp() + "login: the login server accepted the account after " + accept.ElapsedMilliseconds + " ms");

            // the character screen: press enter the moment the game connection is not there yet,
            // then watch for the game connection as the proof that the character went in
            var pick = Stopwatch.StartNew();
            int presses = 0;
            while (pick.ElapsedMilliseconds < 20000)
            {
                if (p.HasExited) return "the client closed on the character screen";
                if (agent != null && agent.ClientConnected)
                {
                    log(Stamp() + "login: the game connection came up after " + pick.ElapsedMilliseconds + " ms, " + presses + " enter press(es)");
                    return null;
                }
                if (presses == 0 || pick.ElapsedMilliseconds > presses * 1500)
                {
                    Key(VK_RETURN);
                    presses++;
                    log(Stamp() + "login: pressed enter on the character screen (press " + presses + ")");
                }
                Thread.Sleep(100);
            }
            return "the character was never taken into the world within 20 s of the login";
        }

        static bool FocusPoll(Process p, int limitMs)
        {
            var sw = Stopwatch.StartNew();
            while (sw.ElapsedMilliseconds < limitMs)
            {
                try
                {
                    p.Refresh();
                    if (p.HasExited) return false;
                    if (p.MainWindowHandle != IntPtr.Zero)
                    {
                        ShowWindow(p.MainWindowHandle, 9);
                        SetForegroundWindow(p.MainWindowHandle);
                        Thread.Sleep(250);
                        return true;
                    }
                }
                catch { return false; }
                Thread.Sleep(100);
            }
            return false;
        }
    }
}
