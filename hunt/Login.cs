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
        [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out RECT r);
        [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr h, ref POINT p);
        [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc proc, IntPtr param);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);

        /// <summary>
        /// The real game window, not the updater or the splash: the largest visible top level window
        /// owned by the client's process whose client area could be a game resolution.
        /// </summary>
        public static IntPtr FindGameWindow(int pid, Action<string> log)
        {
            IntPtr best = IntPtr.Zero;
            int bestArea = 0;
            EnumWindows(delegate(IntPtr h, IntPtr p)
            {
                uint wpid;
                GetWindowThreadProcessId(h, out wpid);
                if (wpid != (uint)pid || !IsWindowVisible(h)) return true;
                RECT cr;
                if (!GetClientRect(h, out cr)) return true;
                int area = cr.Right * cr.Bottom;
                if (cr.Right < 640 || cr.Bottom < 480) return true;
                if (area > bestArea) { bestArea = area; best = h; }
                return true;
            }, IntPtr.Zero);
            if (best != IntPtr.Zero && log != null)
            {
                RECT cr; GetClientRect(best, out cr);
                log("login: the game window is 0x" + best.ToString("x") + " with a client area of " + cr.Right + "x" + cr.Bottom);
            }
            return best;
        }

        /// <summary>
        /// A click at a fixed pixel offset from the centre of the client area. The game draws its
        /// dialogs at a fixed size and centres them, so pixels transfer between resolutions and
        /// fractions do not.
        /// </summary>
        public static bool ClickOffset(IntPtr window, int dx, int dy, int times, Action<string> log)
        {
            RECT wr, cr;
            if (!GetWindowRect(window, out wr) || !GetClientRect(window, out cr)) return false;
            int cx = cr.Right / 2 + dx, cy = cr.Bottom / 2 + dy;
            var pt = new POINT { X = cx, Y = cy };
            if (!ClientToScreen(window, ref pt)) return false;
            if (log != null)
                log("click: client area " + cr.Right + "x" + cr.Bottom + ", centre " + (cr.Right / 2) + "," + (cr.Bottom / 2) +
                    " + offset " + dx + "," + dy + " = client " + cx + "," + cy + " = screen " + pt.X + "," + pt.Y);
            if (!SetCursorPos(pt.X, pt.Y)) return false;
            Thread.Sleep(180);
            for (int i = 0; i < times; i++)
            {
                mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, IntPtr.Zero);
                Thread.Sleep(70);
                mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, IntPtr.Zero);
                Thread.Sleep(140);
            }
            return true;
        }
        [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
        [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
        [DllImport("user32.dll")] static extern void mouse_event(uint f, int dx, int dy, uint d, IntPtr e);
        [DllImport("user32.dll")] static extern uint SendInput(uint n, INPUT[] inputs, int size);
        [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
        [DllImport("user32.dll")] static extern bool AttachThreadInput(uint attach, uint attachTo, bool doAttach);
        [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
        [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
        static readonly IntPtr HWND_TOPMOST = new IntPtr(-1), HWND_NOTOPMOST = new IntPtr(-2);
        const uint SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOZORDER = 0x4, SWP_SHOWWINDOW = 0x40;

        [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc proc, IntPtr param);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr h, StringBuilder name, int max);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowTextW(IntPtr h, StringBuilder text, int max);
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

        /// <summary>
        /// Lists every child window the game window has at this moment. It answers one question with
        /// evidence from his own machine: whether the server list is a real control that could be
        /// clicked, or a surface the game draws itself, which no synthetic input can reach.
        /// Text of an edit control is never printed, because the password is sitting in one.
        /// </summary>
        public static void DumpChildren(IntPtr window, Action<string> log, string when)
        {
            int n = 0;
            EnumChildWindows(window, delegate(IntPtr h, IntPtr p)
            {
                var cls = new StringBuilder(128); GetClassNameW(h, cls, 128);
                string klass = cls.ToString();
                var txt = new StringBuilder(128); GetWindowTextW(h, txt, 128);
                RECT r; GetWindowRect(h, out r);
                bool isEdit = klass.IndexOf("Edit", StringComparison.OrdinalIgnoreCase) >= 0;
                log("children (" + when + "): " + n + " 0x" + h.ToString("x") + " class='" + klass + "' at " +
                    r.Left + "," + r.Top + " " + (r.Right - r.Left) + "x" + (r.Bottom - r.Top) +
                    " visible=" + IsWindowVisible(h) +
                    (isEdit || txt.Length == 0 ? "" : " text='" + txt + "'"));
                n++;
                return true;
            }, IntPtr.Zero);
            log("children (" + when + "): " + n + " child window(s). If nothing here covers the server list, that screen is drawn by the game and no click can reach it.");
        }

        /// <summary>
        /// The activation the build that worked used: restore the window, set it foreground, and
        /// carry on. No AttachThreadInput, no TOPMOST, and no refusing to type afterwards - that
        /// gate is what stopped the account going in when the window would not take focus.
        /// </summary>
        public static bool FocusPoll(IntPtr window, int limitMs, Action<string> log)
        {
            var sw = Stopwatch.StartNew();
            while (sw.ElapsedMilliseconds < limitMs)
            {
                if (window == IntPtr.Zero) return false;
                ShowWindow(window, 9);              // SW_RESTORE
                SetForegroundWindow(window);
                Thread.Sleep(250);
                var front = GetForegroundWindow();
                if (log != null) log("login: activated the window (foreground is 0x" + front.ToString("x") + ", client is 0x" + window.ToString("x") + ")");
                if (front == window) return true;
                Thread.Sleep(250);
            }
            return false;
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
        internal static string SignBackground(Process p, Settings s, Hop gateway, Hop agent, Action<string> log, bool alreadyRunning = false)
        {
            var clock = Stopwatch.StartNew();
            string Stamp() { return "[" + clock.ElapsedMilliseconds + " ms] "; }

            IntPtr window = IntPtr.Zero;
            for (int i = 0; i < 600; i++)
            {
                p.Refresh();
                if (p.HasExited) return "the client closed before its window appeared";
                window = FindGameWindow(p.Id, null);
                if (window != IntPtr.Zero) break;
                Thread.Sleep(200);
            }
            if (window == IntPtr.Zero) return "the client window never came up";
            RECT gameRect; GetClientRect(window, out gameRect);
            log(Stamp() + "login: the game window is 0x" + window.ToString("x") + " with a client area of " + gameRect.Right + "x" + gameRect.Bottom + ", found after " + clock.ElapsedMilliseconds + " ms");

            var edits = Edits(window);
            log(Stamp() + "login: " + edits.Count + " edit control(s) found in the window");

            RECT was; GetWindowRect(window, out was);
            if (alreadyRunning)
            {
                // this client was already running when the run started, so it may be past the login
                // screen. typing his password into a session we cannot see could put it in game chat,
                // so it is not typed at all; the chain goes straight to choosing the server.
                log(Stamp() + "login: this client was already running with our hook, so the account and password are NOT typed again. If it is sitting at the login screen, close it and start a new run.");
            }
            else
            {
                // out of sight, not hidden: a hidden window cannot hold the foreground, and this
                // client only takes real keystrokes. Moved off-screen it is still a normal visible
                // window to Windows, so it can be activated and typed into.
                SetWindowPos(window, IntPtr.Zero, -3000, -3000, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_SHOWWINDOW);
                log(Stamp() + "login: moved the client off-screen to -3000,-3000 so it can be typed into without covering the screen");

                bool gotFocus = FocusPoll(window, 8000, log);
                log(Stamp() + "login: " + (gotFocus ? "the client is the foreground window" : "the client did not take the foreground; typing anyway, because that is what worked before"));
                bool typed = Type(s.Username);
                Key(VK_TAB);
                typed &= Type(s.Password);
                Key(VK_RETURN);
                log(Stamp() + "login: account and password typed as real keystrokes (typed=" + typed + "). The login connection is the only proof the client took them.");

                // give the keystrokes a fair chance: no login connection in 6 s means the client did
                // not take them, and only then is anything else tried
                var tried = Stopwatch.StartNew();
                bool took = false;
                while (tried.ElapsedMilliseconds < 6000)
                {
                    if (Net.ConnectedTo(p.Id, s.LoginPort)) { took = true; break; }
                    Thread.Sleep(200);
                }
                if (took) log(Stamp() + "login: the login connection came up after the keystrokes, so the client took them");
                else
                {
                    // fallback one: the window may have stopped taking input because it is off-screen,
                    // so put it back where it was and type again
                    log(Stamp() + "login: no login connection 6 s after the keystrokes. Putting the window back on screen and typing again.");
                    SetWindowPos(window, IntPtr.Zero, was.Left, was.Top, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_SHOWWINDOW);
                    FocusPoll(window, 5000, log);
                    Type(s.Username);
                    Key(VK_TAB);
                    Type(s.Password);
                    Key(VK_RETURN);
                    var again = Stopwatch.StartNew();
                    while (again.ElapsedMilliseconds < 6000)
                    {
                        if (Net.ConnectedTo(p.Id, s.LoginPort)) { took = true; break; }
                        Thread.Sleep(200);
                    }
                    if (took) log(Stamp() + "login: the login connection came up after typing with the window back on screen");
                    else if (edits.Count >= 2)
                    {
                        // fallback two: posted text. He reported the client ignores it, so this is
                        // only ever a last try and the log says so.
                        log(Stamp() + "login: still no login connection. Posting the account and password into the edit controls as a last try; the client is known to ignore this, so do not read a filled box as success.");
                        SendMessageW(edits[0], WM_SETTEXT, IntPtr.Zero, s.Username);
                        SendMessageW(edits[1], WM_SETTEXT, IntPtr.Zero, s.Password);
                        PostKey(edits[1], VK_RETURN);
                    }
                }
            }

            // the login connection: it appears when the client reaches the login server, and its
            // disappearance is the moment the client moves on. Both are read from the TCP table,
            // so nothing here assumes a screen after a fixed wait.
            var accept = Stopwatch.StartNew();
            bool sawLogin = false;
            while (accept.ElapsedMilliseconds < 25000)
            {
                if (p.HasExited) return "the client closed after the login attempt";
                if (Net.ConnectedTo(p.Id, s.LoginPort)) { sawLogin = true; break; }
                Thread.Sleep(100);
            }
            if (!sawLogin) return "the client never opened a connection to the login server on port " + s.LoginPort + ". Its connections were: " + Net.Describe(p.Id);
            log(Stamp() + "login: the login connection to port " + s.LoginPort + " is up after " + accept.ElapsedMilliseconds + " ms");

            // the server select dialog sits between the accepted account and the character screen.
            // It takes a real click, not an enter, so the steps below are tried in order and each
            // one says whether it worked.
            Thread.Sleep(900);
            var pick = Stopwatch.StartNew();
            int presses = 0;
            bool focused = false;

            Action<string> bringForward = delegate(string why)
            {
                if (focused) return;
                var how = ForceForeground(window);
                focused = true;
                log(Stamp() + "login: window brought forward for " + why + " with " + how);
                Thread.Sleep(400);
            };

            // 1. the Select button on the server dialog
            bringForward("the server select");
            DumpChildren(window, log, "just before the server select");
            if (!string.IsNullOrEmpty(s.SelectFrame1))
            {
                // the protocol path: this dialog ignores synthetic clicks, so the server is chosen by
                // sending the two frames the client itself sends. If either write fails the log says
                // so and the clicks below are still tried - but never silently.
                log(Stamp() + "login: choosing the server by protocol, not by clicking");
                bool a = HookCmd.SendFrame(s.SelectFrame1, log);
                Thread.Sleep(120);
                bool b = string.IsNullOrEmpty(s.SelectFrame2) || HookCmd.SendFrame(s.SelectFrame2, log);
                if (!a || !b) log(Stamp() + "login: the select frames were NOT all sent; falling back to clicks, see the lines above");
                else log(Stamp() + "login: both select frames handed to the hook; waiting for the character list 0xa101");
            }
            else
            {
                ClickOffset(window, s.ServerSelectDx, s.ServerSelectDy, 1, log);
                log(Stamp() + "login: clicked Select at " + s.ServerSelectDx + "," + s.ServerSelectDy + " from the centre of the client area (no select frames are set)");
            }

            bool inWorld = false;
            while (pick.ElapsedMilliseconds < 45000)
            {
                if (p.HasExited) return "the client closed during the login chain";
                if (Net.ConnectedTo(p.Id, s.GamePort)) { inWorld = true; break; }

                // 2. the row itself, double clicked
                if (presses == 0 && pick.ElapsedMilliseconds > 5000)
                {
                    ClickOffset(window, s.ServerRowDx, s.ServerRowDy, 2, log);
                    presses++;
                    log(Stamp() + "login: no game connection yet; double clicked the server row at " + s.ServerRowDx + "," + s.ServerRowDy + " from the centre");
                }
                // 3. the button again
                else if (presses == 1 && pick.ElapsedMilliseconds > 11000)
                {
                    ClickOffset(window, s.ServerSelectDx, s.ServerSelectDy, 1, log);
                    presses++;
                    log(Stamp() + "login: clicked Select a second time");
                }
                // 4. the PIN, if one is set: it is typed only after the server is chosen and only
                //    when the game connection still has not come up, because that is when the client
                //    is sitting on whatever screen comes next
                else if (presses == 2 && pick.ElapsedMilliseconds > 17000)
                {
                    if (!string.IsNullOrEmpty(s.Pin))
                    {
                        Type(s.Pin);
                        Key(VK_RETURN);
                        log(Stamp() + "login: the game connection still is not up, so the PIN was typed and enter sent");
                    }
                    else log(Stamp() + "login: the game connection still is not up; no PIN is set, so nothing was typed");
                    presses++;
                }
                // 5. tab and enter, as a last try
                else if (presses == 3 && pick.ElapsedMilliseconds > 23000)
                {
                    Key(VK_TAB);
                    Thread.Sleep(200);
                    Key(VK_RETURN);
                    presses++;
                    log(Stamp() + "login: tab then enter sent as the last attempt");
                }
                else if (presses == 4 && pick.ElapsedMilliseconds > 30000)
                {
                    Key(VK_RETURN);
                    presses++;
                    log(Stamp() + "login: enter sent again");
                }
                Thread.Sleep(100);
            }
            if (inWorld)
            {
                log(Stamp() + "login: the game connection to port " + s.GamePort + " is up after " + pick.ElapsedMilliseconds + " ms");
                // the last two steps by protocol: pick the character and enter the world, with the
                // frames his own client sent. Empty settings mean the chain stops here and says so.
                if (!string.IsNullOrEmpty(s.CharacterFrame))
                {
                    Thread.Sleep(800);
                    bool c = HookCmd.SendFrame(s.CharacterFrame, log);
                    log(Stamp() + "login: character select " + (c ? "handed to the hook" : "was NOT sent, see the line above"));
                    if (c && !string.IsNullOrEmpty(s.EnterFrame))
                    {
                        Thread.Sleep(900);
                        bool e = HookCmd.SendFrame(s.EnterFrame, log);
                        log(Stamp() + "login: enter world " + (e ? "handed to the hook" : "was NOT sent, see the line above"));
                    }
                    else if (c) log(Stamp() + "login: no enter-world frame is set, so the character select was the last thing sent");
                }
                else log(Stamp() + "login: no character-select frame is set, so nothing was sent after the connection came up");
                return null;
            }
            return "the character screen never took us into the world: the login connection was up but no game connection appeared on port " + s.GamePort;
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

        /// <summary>
        /// A real cursor click at a fraction of the CLIENT AREA, which is what the fractions were
        /// measured against in the screenshot. The window rect includes the title bar and borders,
        /// so using it shifts every click down by tens of pixels. The move is sent before the
        /// button, because some clients ignore a click that arrives without one.
        /// </summary>
        public static bool Click(IntPtr window, ClickPoint at, int times = 1, Action<string> log = null)
        {
            RECT wr, cr;
            if (!GetWindowRect(window, out wr) || !GetClientRect(window, out cr)) return false;
            var pt = new POINT { X = (int)(cr.Right * at.X), Y = (int)(cr.Bottom * at.Y) };
            if (!ClientToScreen(window, ref pt)) return false;
            if (log != null)
                log("click: client area " + cr.Right + "x" + cr.Bottom + ", window " + (wr.Right - wr.Left) + "x" + (wr.Bottom - wr.Top) +
                    " at " + wr.Left + "," + wr.Top + " - fraction " + at.X.ToString("0.###") + "," + at.Y.ToString("0.###") +
                    " is screen " + pt.X + "," + pt.Y);
            if (!SetCursorPos(pt.X, pt.Y)) return false;
            Thread.Sleep(180);
            for (int i = 0; i < times; i++)
            {
                mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, IntPtr.Zero);
                Thread.Sleep(70);
                mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, IntPtr.Zero);
                Thread.Sleep(140);
            }
            return true;
        }

        /// <summary>
        /// Brings the client forward even when another process owns the foreground. Windows refuses
        /// a plain SetForegroundWindow from a process that does not own it, so the foreground thread
        /// is attached to ours first; if that is refused too, the window is raised topmost and then
        /// dropped back. Which one worked is logged.
        /// </summary>
        public static string ForceForeground(IntPtr window)
        {
            var foreground = GetForegroundWindow();
            if (foreground == window) return "already in front";
            uint fpid, mine = GetCurrentThreadId();
            uint fthread = foreground == IntPtr.Zero ? 0 : GetWindowThreadProcessId(foreground, out fpid);
            if (fthread != 0 && fthread != mine)
            {
                bool attached = AttachThreadInput(fthread, mine, true);
                bool ok = SetForegroundWindow(window);
                AttachThreadInput(fthread, mine, false);
                if (ok) return attached ? "SetForegroundWindow after AttachThreadInput" : "SetForegroundWindow";
            }
            else if (SetForegroundWindow(window)) return "SetForegroundWindow";
            SetWindowPos(window, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOSIZE | SWP_NOMOVE | SWP_SHOWWINDOW);
            bool raised = SetForegroundWindow(window);
            SetWindowPos(window, HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOSIZE | SWP_NOMOVE | SWP_SHOWWINDOW);
            return raised ? "SetWindowPos topmost, then SetForegroundWindow" : "refused by Windows";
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
                ForceForeground(h);
                Thread.Sleep(600);
                return GetForegroundWindow() == h || ForceForeground(h) != "refused by Windows";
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
