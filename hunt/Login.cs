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
        /// The whole chain: wait for the window, type the account, enter, then pick the character
        /// and start. Every step is logged so a run that stops half way says where.
        /// </summary>
        public static string Sign(Process p, Settings s, Action<string> log)
        {
            if (!Focus(p)) return "the client window never came up";

            log("login: window is up, typing the account");
            if (!Type(s.Username)) return "the account name could not be typed";
            Thread.Sleep(250);
            Key(VK_TAB);
            Thread.Sleep(200);
            if (!Type(s.Password)) return "the password could not be typed";
            Thread.Sleep(250);
            Key(VK_RETURN);

            log("login: account entered, waiting for the character screen");
            Thread.Sleep(Math.Max(3000, s.LoginWaitSeconds * 1000));

            p.Refresh();
            if (p.HasExited) return "the client closed after the login attempt";
            var window = p.MainWindowHandle;
            if (window == IntPtr.Zero) return "the client window went away after the login attempt";

            SetForegroundWindow(window);
            Thread.Sleep(600);

            // the character screen takes the keyboard: the first character is already highlighted
            // and enter starts the game with it, so nothing has to be clicked
            if (s.ClickCharacter)
            {
                log("login: clicking the character row and start (fallback path)");
                Click(window, s.CharacterRow, 2);
                Thread.Sleep(1200);
                Click(window, s.StartButton, 1);
                Thread.Sleep(800);
            }
            else
            {
                log("login: pressing enter on the character screen");
                SetForegroundWindow(window);
                Thread.Sleep(600);
                Key(VK_RETURN);
                Thread.Sleep(1500);
                Key(VK_RETURN);
            }
            log("login: done typing and pressing; whether we are in the world is read from the traffic");

            return null;
        }
    }
}
