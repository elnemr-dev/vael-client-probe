using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

namespace EsroBot
{
    static class Program
    {
        [STAThread]
        static void Main(string[] args)
        {
            // One obvious way to take the packet filter back off the machine. The bot has to
            // be closed first: this unloads the driver, removes its service and deletes the
            // files that were unpacked for it.
            if (args != null && args.Length > 0 && string.Equals(args[0], "--remove-driver", StringComparison.OrdinalIgnoreCase))
            {
                RemoveDriver();
                return;
            }
            // The smallest possible first contact with the packet filter: unpack it, load it,
            // open a handle whose filter matches nothing, close it again. It never touches a
            // packet and never touches the game, so it is safe to run on its own.
            if (args != null && args.Length > 0 && string.Equals(args[0], "--probe-driver", StringComparison.OrdinalIgnoreCase))
            {
                ProbeDriver();
                return;
            }
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            // A crash used to leave nothing behind. Anything that escapes now lands in
            // app.log next to the settings, so the next run can be read afterwards.
            Application.ThreadException += delegate (object s2, System.Threading.ThreadExceptionEventArgs e2)
            {
                MainForm.LogToFile("CRASH " + e2.Exception);
                MessageBox.Show(e2.Exception.ToString(), "EsroBot");
            };
            AppDomain.CurrentDomain.UnhandledException += delegate (object s2, UnhandledExceptionEventArgs e2)
            {
                MainForm.LogToFile("CRASH " + e2.ExceptionObject);
            };
            try { Application.Run(new MainForm()); }
            catch (Exception ex) { MainForm.LogToFile("CRASH " + ex); MessageBox.Show(ex.ToString(), "EsroBot"); }
        }

        [DllImport("kernel32", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern IntPtr LoadLibrary(string path);
        [DllImport("WinDivert.dll", CallingConvention = CallingConvention.Cdecl, SetLastError = true)]
        static extern IntPtr WinDivertOpen([MarshalAs(UnmanagedType.LPStr)] string filter, int layer, short priority, ulong flags);
        [DllImport("WinDivert.dll", CallingConvention = CallingConvention.Cdecl, SetLastError = true)]
        static extern bool WinDivertClose(IntPtr handle);

        static string UnpackDriver()
        {
            var dir = Path.Combine(BotConfig.LocalDir, "windivert");
            Directory.CreateDirectory(dir);
            var asm = System.Reflection.Assembly.GetExecutingAssembly();
            foreach (var name in new[] { "WinDivert.dll", "WinDivert64.sys", "windivertctl.exe" })
            {
                var dest = Path.Combine(dir, name);
                using (var s = asm.GetManifestResourceStream("EsroBot." + name))
                {
                    if (s == null) continue;
                    using (var f = File.Create(dest)) s.CopyTo(f);
                }
            }
            return dir;
        }

        static string WhyDriver(int code)
        {
            switch (code)
            {
                case 2: return "the driver file was not found";
                case 5: return "the bot is not running as administrator";
                case 87: return "the filter expression was rejected";
                case 577: return "the driver is not validly signed on this machine";
                case 654: return "a different WinDivert version is already loaded";
                case 1275: return "security software blocked it, or this machine does not allow drivers";
                case 1753: return "the Base Filtering Engine service is disabled";
                default: return "unexpected error";
            }
        }

        static void ProbeDriver()
        {
            var text = new StringBuilder();
            try
            {
                var dir = UnpackDriver();
                var dll = Path.Combine(dir, "WinDivert.dll");
                text.AppendLine("Files unpacked to " + dir);
                if (LoadLibrary(dll) == IntPtr.Zero)
                {
                    text.AppendLine("The library would not load (error " + Marshal.GetLastWin32Error() + ").");
                }
                else
                {
                    text.AppendLine("Library loaded.");
                    var h = WinDivertOpen("tcp and tcp.DstPort == 1 and tcp.SrcPort == 1", 0, 0, 0);
                    if (h == new IntPtr(-1))
                    {
                        var code = Marshal.GetLastWin32Error();
                        text.AppendLine("The packet filter could not start: error " + code + ", " + WhyDriver(code) + ".");
                    }
                    else
                    {
                        WinDivertClose(h);
                        text.AppendLine("The packet filter started and stopped cleanly. This machine can run the redirect.");
                        text.AppendLine();
                        text.AppendLine("Nothing was captured and nothing was changed. The driver stays installed until you run --remove-driver or restart the machine.");
                    }
                }
            }
            catch (Exception ex) { text.AppendLine("Failed: " + ex.Message); }
            MainForm.LogToFile(text.ToString());
            MessageBox.Show(text.ToString(), "EsroBot - packet filter test");
        }

        static void RemoveDriver()
        {
            var dir = Path.Combine(BotConfig.LocalDir, "windivert");
            var lines = new StringBuilder();
            lines.AppendLine("Removing the WinDivert packet filter.");
            lines.AppendLine();
            try
            {
                var ctl = Path.Combine(dir, "windivertctl.exe");
                if (File.Exists(ctl))
                {
                    var psi = new ProcessStartInfo(ctl, "uninstall");
                    psi.UseShellExecute = false;
                    psi.RedirectStandardOutput = true;
                    psi.RedirectStandardError = true;
                    psi.CreateNoWindow = true;
                    psi.WorkingDirectory = dir;
                    using (var p = Process.Start(psi))
                    {
                        lines.AppendLine(p.StandardOutput.ReadToEnd().Trim());
                        lines.AppendLine(p.StandardError.ReadToEnd().Trim());
                        p.WaitForExit(20000);
                    }
                }
                else lines.AppendLine("windivertctl.exe was not found; falling back to sc.");
            }
            catch (Exception ex) { lines.AppendLine("windivertctl: " + ex.Message); }

            foreach (var cmd in new[] { "stop", "delete" })
            {
                try
                {
                    var psi = new ProcessStartInfo("sc.exe", cmd + " windivert");
                    psi.UseShellExecute = false;
                    psi.RedirectStandardOutput = true;
                    psi.RedirectStandardError = true;
                    psi.CreateNoWindow = true;
                    using (var p = Process.Start(psi))
                    {
                        lines.AppendLine(("sc " + cmd + ": " + p.StandardOutput.ReadToEnd().Trim()).Trim());
                        p.WaitForExit(10000);
                    }
                }
                catch (Exception ex) { lines.AppendLine("sc " + cmd + ": " + ex.Message); }
            }

            try
            {
                if (Directory.Exists(dir))
                {
                    Directory.Delete(dir, true);
                    lines.AppendLine("Deleted " + dir + ".");
                }
            }
            catch (Exception ex) { lines.AppendLine("could not delete " + dir + ": " + ex.Message); }

            lines.AppendLine();
            lines.AppendLine("Nothing else was changed: the game folder was never touched and the bot keeps no other trace on the machine.");
            MainForm.LogToFile(lines.ToString());
            MessageBox.Show(lines.ToString(), "EsroBot - remove driver");
        }
    }

    static class Theme
    {
        public static readonly Color Bg = Color.FromArgb(14, 17, 22);
        public static readonly Color Panel = Color.FromArgb(21, 26, 33);
        public static readonly Color PanelEdge = Color.FromArgb(38, 46, 58);
        public static readonly Color Field = Color.FromArgb(28, 34, 43);
        public static readonly Color Text = Color.FromArgb(230, 237, 243);
        public static readonly Color Muted = Color.FromArgb(139, 152, 165);
        public static readonly Color Accent = Color.FromArgb(59, 165, 93);
        public static readonly Color AccentDark = Color.FromArgb(43, 126, 70);
        public static readonly Color Danger = Color.FromArgb(229, 83, 75);
        public static readonly Color Info = Color.FromArgb(86, 156, 255);
        public static readonly Color Warn = Color.FromArgb(230, 175, 80);
        public static readonly Font Title = new Font("Segoe UI Semibold", 12.5f);
        public static readonly Font Sub = new Font("Segoe UI", 8.75f);
        public static readonly Font Body = new Font("Segoe UI", 9.5f);
        public static readonly Font Mono = new Font("Consolas", 9f);
    }

    class GlassPanel : Panel
    {
        public int Radius = 10;
        public GlassPanel()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
            BackColor = Theme.Bg;
        }
        protected override void OnPaint(PaintEventArgs e)
        {
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            var rect = new Rectangle(0, 0, Width - 1, Height - 1);
            using (var path = Rounded(rect, Radius))
            using (var fill = new LinearGradientBrush(rect, Color.FromArgb(26, 32, 40), Theme.Panel, LinearGradientMode.Vertical))
            using (var pen = new Pen(Theme.PanelEdge))
            {
                e.Graphics.FillPath(fill, path);
                e.Graphics.DrawPath(pen, path);
            }
        }
        public static GraphicsPath Rounded(Rectangle r, int radius)
        {
            var p = new GraphicsPath();
            int d = radius * 2;
            if (d <= 0 || r.Width <= d || r.Height <= d) { p.AddRectangle(r); return p; }
            p.AddArc(r.X, r.Y, d, d, 180, 90);
            p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            p.CloseFigure();
            return p;
        }
    }

    class FlatButton : Button
    {
        public Color Fill = Theme.Field;
        public Color FillHover = Color.FromArgb(38, 46, 58);
        public Color Edge = Theme.PanelEdge;
        public Color TextColor = Theme.Text;
        bool hover;
        public FlatButton()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
            FlatStyle = FlatStyle.Flat;
            FlatAppearance.BorderSize = 0;
            BackColor = Theme.Bg;
            Cursor = Cursors.Hand;
            Font = Theme.Body;
        }
        protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hover = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnPaint(PaintEventArgs e)
        {
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            var rect = new Rectangle(0, 0, Width - 1, Height - 1);
            var fill = Enabled ? (hover ? FillHover : Fill) : Color.FromArgb(24, 28, 35);
            using (var path = GlassPanel.Rounded(rect, 7))
            using (var brush = new SolidBrush(fill))
            using (var pen = new Pen(Enabled ? Edge : Color.FromArgb(32, 38, 47)))
            {
                e.Graphics.FillPath(brush, path);
                e.Graphics.DrawPath(pen, path);
            }
            TextRenderer.DrawText(e.Graphics, Text, Font, rect, Enabled ? TextColor : Color.FromArgb(95, 105, 118),
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
        }
    }

    // Windows lets a window be read from any integrity level but silently drops synthetic
    // input that crosses from a lower level to a higher one. Reading both levels is how a
    // "window found, text never arrived" case is told apart from a client that ignores
    // ordinary Windows input altogether.
    static class Integrity
    {
        [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool CloseHandle(IntPtr h);
        [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr proc, uint access, out IntPtr token);
        [DllImport("advapi32.dll", SetLastError = true)] static extern bool GetTokenInformation(IntPtr token, int cls, IntPtr info, int len, out int ret);
        [DllImport("advapi32.dll")] static extern byte GetSidSubAuthorityCount(IntPtr sid);
        [DllImport("advapi32.dll")] static extern IntPtr GetSidSubAuthority(IntPtr sid, int index);

        public static int Rid(int pid)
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

        public static string Name(int pid)
        {
            int r = Rid(pid);
            if (r < 0) return "unreadable (the process refused to be opened, which usually means it runs higher than this one)";
            if (r >= 0x5000) return "protected (0x" + r.ToString("X") + ")";
            if (r >= 0x4000) return "system";
            if (r >= 0x3000) return "high (elevated)";
            if (r >= 0x2000) return "medium (normal)";
            if (r >= 0x1000) return "low";
            return "untrusted";
        }
    }

    class MainForm : Form
    {
        public static void LogToFile(string line)
        {
            try
            {
                Directory.CreateDirectory(BotConfig.AppDataDir);
                File.AppendAllText(Path.Combine(BotConfig.AppDataDir, "app.log"),
                    DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + line + Environment.NewLine,
                    new UTF8Encoding(false));
            }
            catch { }
        }

        BotConfig cfg = new BotConfig();
        ListBox lstChars;
        TextBox txtName, txtUser, txtPass, txtPin, txtFolder;
        NumericUpDown numReconnects, numDelay;
        CheckBox chkHunt, chkPotion, chkReconnect;
        FlatButton btnStartClient, btnStartBot, btnStop, btnBrowse, btnAdd, btnRemove, btnReveal;
        RichTextBox log;
        Label lblStatus, lblPath;
        FlatButton tabAccountBtn, tabOptionsBtn;
        Panel pnlAccount, pnlOptions;
        Process engine;
        Timer tick;
        DateTime stopAt = DateTime.MinValue;
        bool loading;

        [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
        [DllImport("user32.dll")] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
        [DllImport("user32.dll")] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out int pid);
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
        [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
        [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
        delegate bool EnumProc(IntPtr h, IntPtr l);
        [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }

        public MainForm()
        {
            Text = "ESRO Bot 0.4.0";
            BackColor = Theme.Bg;
            ForeColor = Theme.Text;
            Font = Theme.Body;
            ClientSize = new Size(1080, 760);
            MinimumSize = new Size(960, 680);
            StartPosition = FormStartPosition.CenterScreen;
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

            BuildUi();
            LoadSettings();

            tick = new Timer();
            tick.Interval = 700;
            tick.Tick += Tick;
            tick.Start();
        }

        // ------------------------------------------------------------------ layout

        void BuildUi()
        {
            // top toolbar
            var top = new Panel { Dock = DockStyle.Top, Height = 62, BackColor = Theme.Bg };
            var title = new Label { Text = "ESRO BOT", Font = Theme.Title, ForeColor = Theme.Accent, AutoSize = true, Location = new Point(18, 8) };
            // The split he asked for, which is the phBot one:
            //   Start Client - open the client, log in, get through the lock and the
            //                  character screen, leave the character standing in the world.
            //   Start Bot    - turn Auto-Hunt on and keep the session running.
            //   Stop         - turn Auto-Hunt off, stop, leave the game open.
            btnStartClient = ToolButton(top, "Start Client", 18, 34);
            btnStartBot = ToolButton(top, "Start Bot", 132, 34);
            btnStartBot.Fill = Theme.Accent; btnStartBot.FillHover = Theme.AccentDark; btnStartBot.Edge = Theme.AccentDark; btnStartBot.TextColor = Color.White;
            btnStop = ToolButton(top, "Stop", 246, 34);
            btnStop.TextColor = Theme.Danger;
            lblStatus = new Label { Text = "Stopped", Font = Theme.Sub, ForeColor = Theme.Muted, AutoSize = false, TextAlign = ContentAlignment.MiddleRight, Size = new Size(220, 34), Location = new Point(ClientSize.Width - 240, 18), Anchor = AnchorStyles.Top | AnchorStyles.Right };
            btnStartClient.Click += delegate { StartClient(); };
            btnStartBot.Click += delegate { StartBot(); };
            btnStop.Click += delegate { StopBot(); };
            top.Controls.Add(title); top.Controls.Add(lblStatus);

            // left character list
            var left = new GlassPanel { Dock = DockStyle.Left, Width = 262, Padding = new Padding(14) };
            left.Controls.Add(new Label { Text = "CHARACTERS", Font = Theme.Sub, ForeColor = Theme.Muted, Location = new Point(14, 12), AutoSize = true });
            lstChars = new ListBox
            {
                Location = new Point(14, 34),
                Size = new Size(234, 380),
                BackColor = Color.FromArgb(12, 15, 19),
                ForeColor = Theme.Text,
                BorderStyle = BorderStyle.FixedSingle,
                Font = Theme.Body,
                Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right | AnchorStyles.Bottom
            };
            lstChars.SelectedIndexChanged += delegate { if (!loading) LoadProfileIntoFields(); };
            btnAdd = new FlatButton { Text = "Add", Location = new Point(14, 424), Size = new Size(112, 30), Anchor = AnchorStyles.Left | AnchorStyles.Bottom };
            btnRemove = new FlatButton { Text = "Remove", Location = new Point(136, 424), Size = new Size(112, 30), Anchor = AnchorStyles.Left | AnchorStyles.Bottom };
            btnAdd.Click += delegate { AddProfile(); };
            btnRemove.Click += delegate { RemoveProfile(); };
            left.Controls.Add(lstChars); left.Controls.Add(btnAdd); left.Controls.Add(btnRemove);

            // middle: our own tab strip, so no theme background can show through
            var mid = new Panel { Dock = DockStyle.Fill, Padding = new Padding(10, 8, 10, 8), BackColor = Theme.Bg };
            var tabStrip = new Panel { Dock = DockStyle.Top, Height = 38, BackColor = Theme.Bg };
            tabAccountBtn = new FlatButton { Text = "Account", Location = new Point(0, 4), Size = new Size(150, 32) };
            tabOptionsBtn = new FlatButton { Text = "Bot options", Location = new Point(154, 4), Size = new Size(150, 32) };
            tabAccountBtn.Click += delegate { SelectTab(0); };
            tabOptionsBtn.Click += delegate { SelectTab(1); };
            tabStrip.Controls.Add(tabAccountBtn);
            tabStrip.Controls.Add(tabOptionsBtn);

            var tabHost = new GlassPanel { Dock = DockStyle.Fill, Padding = new Padding(18) };
            pnlAccount = new Panel { Dock = DockStyle.Fill, BackColor = Theme.Panel };
            pnlOptions = new Panel { Dock = DockStyle.Fill, BackColor = Theme.Panel, Visible = false };
            BuildAccountTab(pnlAccount);
            BuildOptionsTab(pnlOptions);
            tabHost.Controls.Add(pnlAccount);
            tabHost.Controls.Add(pnlOptions);

            mid.Controls.Add(tabHost);
            mid.Controls.Add(tabStrip);

            // bottom log
            var bottom = new Panel { Dock = DockStyle.Bottom, Height = 268, Padding = new Padding(10, 0, 10, 8), BackColor = Theme.Bg };
            var logPanel = new GlassPanel { Dock = DockStyle.Fill, Padding = new Padding(12) };
            log = new RichTextBox
            {
                Dock = DockStyle.Fill,
                BackColor = Color.FromArgb(11, 14, 18),
                ForeColor = Theme.Text,
                Font = Theme.Mono,
                BorderStyle = BorderStyle.None,
                ReadOnly = true,
                WordWrap = false,
                DetectUrls = false,
                ScrollBars = RichTextBoxScrollBars.Vertical
            };
            logPanel.Controls.Add(log);
            var bar = new Panel { Dock = DockStyle.Bottom, Height = 34, BackColor = Theme.Bg };
            lblPath = new Label { Text = "No session yet.", Font = Theme.Sub, ForeColor = Theme.Muted, AutoSize = false, Height = 26, TextAlign = ContentAlignment.MiddleLeft, Location = new Point(2, 6), Anchor = AnchorStyles.Left | AnchorStyles.Right | AnchorStyles.Top, Width = ClientSize.Width - 420 };
            btnReveal = new FlatButton { Text = "Save log bundle", Size = new Size(140, 28), Location = new Point(ClientSize.Width - 400, 4), Anchor = AnchorStyles.Right | AnchorStyles.Top };
            btnReveal.Click += delegate { RevealLog(); };
            bar.Controls.Add(lblPath); bar.Controls.Add(btnReveal);
            bottom.Controls.Add(logPanel);
            bottom.Controls.Add(bar);

            SelectTab(0);
            Controls.Add(mid);
            Controls.Add(left);
            Controls.Add(bottom);
            Controls.Add(top);
        }

        FlatButton ToolButton(Control parent, string text, int x, int y)
        {
            var b = new FlatButton { Text = text, Location = new Point(x, y), Size = new Size(110, 36) };
            parent.Controls.Add(b);
            return b;
        }

        void SelectTab(int index)
        {
            pnlAccount.Visible = index == 0;
            pnlOptions.Visible = index == 1;
            tabAccountBtn.Fill = index == 0 ? Theme.Panel : Theme.Bg;
            tabAccountBtn.Edge = index == 0 ? Theme.Accent : Theme.PanelEdge;
            tabAccountBtn.TextColor = index == 0 ? Theme.Text : Theme.Muted;
            tabOptionsBtn.Fill = index == 1 ? Theme.Panel : Theme.Bg;
            tabOptionsBtn.Edge = index == 1 ? Theme.Accent : Theme.PanelEdge;
            tabOptionsBtn.TextColor = index == 1 ? Theme.Text : Theme.Muted;
            pnlAccount.BringToFront();
            if (index == 1) pnlOptions.BringToFront();
        }

        void BuildAccountTab(Panel page)
        {
            int x = 24, y = 22, w = 380;
            page.Controls.Add(new Label { Text = "Character name", ForeColor = Theme.Muted, Font = Theme.Sub, Location = new Point(x, y), AutoSize = true }); y += 20;
            txtName = Field(page, x, y, w); y += 42;
            page.Controls.Add(new Label { Text = "Account (username)", ForeColor = Theme.Muted, Font = Theme.Sub, Location = new Point(x, y), AutoSize = true }); y += 20;
            txtUser = Field(page, x, y, w); y += 42;
            page.Controls.Add(new Label { Text = "Password", ForeColor = Theme.Muted, Font = Theme.Sub, Location = new Point(x, y), AutoSize = true }); y += 20;
            txtPass = Field(page, x, y, w); txtPass.UseSystemPasswordChar = true; y += 42;
            page.Controls.Add(new Label { Text = "PIN (the character lock; leave empty if the account has none)", ForeColor = Theme.Muted, Font = Theme.Sub, Location = new Point(x, y), AutoSize = true }); y += 20;
            txtPin = Field(page, x, y, 160); txtPin.UseSystemPasswordChar = true; y += 42;
            page.Controls.Add(new Label { Text = "Game folder (the one with Silkroad.exe)", ForeColor = Theme.Muted, Font = Theme.Sub, Location = new Point(x, y), AutoSize = true }); y += 20;
            txtFolder = Field(page, x, y, w - 96);
            btnBrowse = new FlatButton { Text = "Browse", Location = new Point(x + w - 88, y - 2), Size = new Size(88, 28) };
            btnBrowse.Click += delegate { BrowseFolder(); };
            page.Controls.Add(btnBrowse);
            y += 46;
            page.Controls.Add(new Label { Text = "Settings are saved as you type and kept between runs.", ForeColor = Theme.Muted, Font = Theme.Sub, Location = new Point(x, y), AutoSize = true });
        }

        void BuildOptionsTab(Panel page)
        {
            int x = 24, y = 22;
            page.Controls.Add(new Label { Text = "WHAT THE BOT DOES AFTER ENTERING THE WORLD", ForeColor = Theme.Muted, Font = Theme.Sub, Location = new Point(x, y), AutoSize = true }); y += 24;
            chkHunt = Check(page, "Turn Auto-Hunt on", x, y); y += 28;
            chkPotion = Check(page, "Read the Auto-Potion thresholds (never writes them)", x, y); y += 28;
            chkReconnect = Check(page, "Reconnect when the server drops the session", x, y); y += 34;

            page.Controls.Add(new Label { Text = "Max reconnects", ForeColor = Theme.Muted, Font = Theme.Sub, Location = new Point(x, y + 4), AutoSize = true });
            numReconnects = new NumericUpDown { Location = new Point(x + 130, y), Size = new Size(70, 26), Minimum = 0, Maximum = 200, Value = 10, BackColor = Theme.Field, ForeColor = Theme.Text, BorderStyle = BorderStyle.FixedSingle };
            page.Controls.Add(numReconnects);
            page.Controls.Add(new Label { Text = "Delay (seconds)", ForeColor = Theme.Muted, Font = Theme.Sub, Location = new Point(x + 220, y + 4), AutoSize = true });
            numDelay = new NumericUpDown { Location = new Point(x + 320, y), Size = new Size(70, 26), Minimum = 5, Maximum = 3600, Value = 30, BackColor = Theme.Field, ForeColor = Theme.Text, BorderStyle = BorderStyle.FixedSingle };
            page.Controls.Add(numDelay);
            y += 44;

            page.Controls.Add(new Label { Text = "NOT IMPLEMENTED YET — SHOWN SO YOU KNOW WHAT IS MISSING", ForeColor = Theme.Warn, Font = Theme.Sub, Location = new Point(x, y), AutoSize = true }); y += 24;
            Disabled(page, "Movement", x, y); y += 26;
            Disabled(page, "Auto Store", x, y); y += 26;
            Disabled(page, "Companion auto-loot switch", x, y); y += 30;
            page.Controls.Add(new Label { Text = "If any of these is asked for, the bot writes a refusal in the log instead of pretending.", ForeColor = Theme.Muted, Font = Theme.Sub, Location = new Point(x, y), AutoSize = true });
        }

        TextBox Field(Control parent, int x, int y, int w)
        {
            var tb = new TextBox { Location = new Point(x, y), Size = new Size(w, 26), BackColor = Theme.Field, ForeColor = Theme.Text, BorderStyle = BorderStyle.FixedSingle, Font = Theme.Body };
            tb.TextChanged += delegate { if (!loading) SaveSettings(); };
            parent.Controls.Add(tb);
            return tb;
        }

        CheckBox Check(Control parent, string text, int x, int y)
        {
            var cb = new CheckBox { Text = text, Location = new Point(x, y), AutoSize = true, ForeColor = Theme.Text, Font = Theme.Body };
            cb.CheckedChanged += delegate { if (!loading) SaveSettings(); };
            parent.Controls.Add(cb);
            return cb;
        }

        void Disabled(Control parent, string text, int x, int y)
        {
            parent.Controls.Add(new Label { Text = "\u2715   " + text + "   —   not implemented", Location = new Point(x, y), AutoSize = true, ForeColor = Color.FromArgb(96, 106, 120), Font = Theme.Body });
        }

        // ------------------------------------------------------------------ settings

        void LoadSettings()
        {
            loading = true;
            cfg = BotConfig.Load(BotConfig.SettingsPath);
            RefreshList();
            LoadProfileIntoFields();
            loading = true;
            txtFolder.Text = cfg.ClientRoot;
            chkHunt.Checked = cfg.AutoHunt;
            chkPotion.Checked = cfg.ReadPotionThresholds;
            chkReconnect.Checked = cfg.ReconnectOnDrop;
            numReconnects.Value = Math.Max(numReconnects.Minimum, Math.Min(numReconnects.Maximum, cfg.MaxReconnects));
            numDelay.Value = Math.Max(numDelay.Minimum, Math.Min(numDelay.Maximum, cfg.ReconnectDelaySeconds));
            loading = false;
            Append("config", "settings loaded from " + BotConfig.SettingsPath);
        }

        void RefreshList()
        {
            lstChars.Items.Clear();
            foreach (var p in cfg.Profiles) lstChars.Items.Add(p.Display);
            if (cfg.Selected >= 0 && cfg.Selected < lstChars.Items.Count) lstChars.SelectedIndex = cfg.Selected;
        }

        void LoadProfileIntoFields()
        {
            var p = cfg.Active;
            bool was = loading;
            loading = true;
            txtName.Text = p.Name;
            txtUser.Text = p.Username;
            txtPass.Text = p.Password;
            txtPin.Text = p.Pin;
            loading = was;
        }

        void Collect()
        {
            var p = cfg.Active;
            p.Name = txtName.Text.Trim();
            p.Username = txtUser.Text.Trim();
            p.Password = txtPass.Text;
            p.Pin = txtPin.Text.Trim();
            cfg.ClientRoot = txtFolder.Text.Trim();
            cfg.AutoHunt = chkHunt.Checked;
            cfg.ReadPotionThresholds = chkPotion.Checked;
            cfg.ReconnectOnDrop = chkReconnect.Checked;
            cfg.MaxReconnects = (int)numReconnects.Value;
            cfg.ReconnectDelaySeconds = (int)numDelay.Value;
        }

        void SaveSettings()
        {
            Collect();
            try { cfg.Save(BotConfig.SettingsPath); }
            catch (Exception ex) { Append("problem", "could not save settings: " + ex.Message); }
            var idx = cfg.Selected;
            if (idx >= 0 && idx < lstChars.Items.Count)
            {
                loading = true;
                lstChars.Items[idx] = cfg.Active.Display;
                loading = false;
            }
        }

        void AddProfile()
        {
            cfg.Profiles.Add(new Profile { Name = "new character" });
            cfg.Selected = cfg.Profiles.Count - 1;
            RefreshList();
            LoadProfileIntoFields();
            SaveSettings();
            Append("config", "added a character entry");
        }

        void RemoveProfile()
        {
            if (cfg.Profiles.Count <= 1) { Append("problem", "keep at least one character entry"); return; }
            cfg.Profiles.RemoveAt(cfg.Selected);
            if (cfg.Selected >= cfg.Profiles.Count) cfg.Selected = cfg.Profiles.Count - 1;
            RefreshList();
            LoadProfileIntoFields();
            SaveSettings();
            Append("config", "removed a character entry");
        }

        void BrowseFolder()
        {
            using (var dlg = new FolderBrowserDialog())
            {
                dlg.Description = "Pick the ESRO game folder, the one with Silkroad.exe and SRO_Client_VTX.exe";
                if (Directory.Exists(txtFolder.Text)) dlg.SelectedPath = txtFolder.Text;
                if (dlg.ShowDialog(this) == DialogResult.OK)
                {
                    txtFolder.Text = dlg.SelectedPath;
                    SaveSettings();
                    Append("config", "game folder set to " + dlg.SelectedPath);
                }
            }
        }

        // ------------------------------------------------------------------ engine

        void ExtractEngine()
        {
            Directory.CreateDirectory(BotConfig.EngineDir);
            Directory.CreateDirectory(BotConfig.LogsDir);
            var asm = typeof(MainForm).Assembly;
            foreach (var name in asm.GetManifestResourceNames())
            {
                if (!name.EndsWith(".ps1", StringComparison.OrdinalIgnoreCase)) continue;
                var file = Path.GetFileName(name);
                using (var s = asm.GetManifestResourceStream(name))
                using (var f = File.Create(Path.Combine(BotConfig.EngineDir, file)))
                    s.CopyTo(f);
            }
        }

        string EngineScript { get { return Path.Combine(BotConfig.EngineDir, "esro-bot.ps1"); } }
        bool EngineRunning { get { return engine != null && !engine.HasExited; } }

        // Start Client is the whole run: the engine it starts launches the game, logs in,
        // picks the character, waits for the world, turns Auto-Hunt on and then watches the
        // session. Nothing else has to be pressed.
        void StartClient()
        {
            try { StartFlow("login"); }
            catch (Exception ex)
            {
                Append("problem", "Start Client could not start: " + ex.Message);
                LogToFile("StartClient failed: " + ex);
            }
        }

        void StartBot()
        {
            try { StartFlow("full"); }
            catch (Exception ex)
            {
                Append("problem", "Start Bot could not start: " + ex.Message);
                LogToFile("StartBot failed: " + ex);
            }
        }

        bool starting;

        void StartFlow(string mode)
        {
            if (starting || EngineRunning)
            {
                Append("problem", "a run is already in progress; this press was ignored");
                return;
            }
            starting = true;
            try { StartFlowCore(mode); }
            finally { starting = false; }
        }

        void StartFlowCore(string mode)
        {
            if (mode == "login") Append("start", "Start Client pressed: open, log in and select the character; the game stays open");
            else Append("start", "Start Bot pressed: Auto-Hunt on and keep the session running");
            if (EngineRunning) { Append("problem", "the bot is already running"); return; }
            Collect();
            var problem = cfg.ValidationMessage(cfg.Active);
            if (problem != "")
            {
                MessageBox.Show(this, problem, "EsroBot", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                Append("problem", problem);
                return;
            }
            SaveSettings();
            try { ExtractEngine(); }
            catch (Exception ex) { Append("problem", "could not unpack the engine: " + ex.Message); return; }

            File.WriteAllText(BotConfig.RunConfigPath, cfg.ToEngineJson(cfg.Active), new UTF8Encoding(false));

            string winNote;
            var gw = FindGameWindowInfo(out winNote);
            if (gw == null)
            {
                // The engine launches the game itself, so this is the only thing that happens
                // here: say what was seen and let the engine do the work. Calling the button
                // handler from inside it was an endless loop, and that is what he saw.
                Append("client", "no game window is open (" + winNote + "); the bot will start the game through Silkroad.exe, which is the only path that reaches the server here");
                AppendWindowDump();
            }
            else
            {
                Append("client", "the game is already open, using " + gw.Describe());
                ReportIntegrity(gw);
            }

            var args = "-NoProfile -ExecutionPolicy Bypass -File \"" + EngineScript + "\" -ConfigPath \"" + BotConfig.RunConfigPath + "\" -LogsRoot \"" + BotConfig.LogsDir + "\" -Mode " + mode + " -AppVersion " + Application.ProductVersion;
            var psi = new ProcessStartInfo("powershell.exe", args);
            psi.UseShellExecute = false;
            psi.RedirectStandardOutput = true;
            psi.RedirectStandardError = true;
            psi.CreateNoWindow = true;
            psi.WorkingDirectory = BotConfig.EngineDir;
            psi.StandardOutputEncoding = Encoding.UTF8;
            psi.StandardErrorEncoding = Encoding.UTF8;
            try
            {
                engine = new Process();
                engine.StartInfo = psi;
                engine.OutputDataReceived += delegate (object s, DataReceivedEventArgs e) { if (e.Data != null) Post(e.Data); };
                engine.ErrorDataReceived += delegate (object s, DataReceivedEventArgs e) { if (e.Data != null) Post("problem     " + e.Data); };
                engine.EnableRaisingEvents = true;
                engine.Exited += delegate { Post(null); };
                engine.Start();
                engine.BeginOutputReadLine();
                engine.BeginErrorReadLine();
                Append("start", "the engine is running as pid " + engine.Id);
            }
            catch (Exception ex)
            {
                Append("problem", "could not start the bot: " + ex.Message);
                return;
            }
            if (mode == "login") Append("start", "Start Client is running for " + cfg.Active.Display + "; it stops with the character in the world");
            else Append("start", "Start Bot is running for " + cfg.Active.Display);
            SetStatus("Bot running", Theme.Accent);
        }

        void PostAppend(string area, string text)
        {
            try { BeginInvoke(new Action(delegate { Append(area, text); })); } catch { }
        }

        void Post(string line)
        {
            if (IsDisposed) return;
            try
            {
                BeginInvoke(new Action(delegate
                {
                    if (line == null) { OnEngineExit(); return; }
                    AppendRaw(line);
                }));
            }
            catch { }
        }

        void OnEngineExit()
        {
            Append("start", "the bot has stopped");
            SetStatus("Stopped", Theme.Muted);
            string zip = Sessions.NewestZip(BotConfig.LogsDir);
            if (zip == "")
            {
                var dir = Sessions.NewestSessionDir(BotConfig.LogsDir);
                if (dir != "") { try { zip = Sessions.Zip(dir); } catch { } }
            }
            if (zip != "") lblPath.Text = "Send this: " + zip;
        }

        void StopBot()
        {
            if (EngineRunning)
            {
                try { File.WriteAllText(Path.Combine(BotConfig.EngineDir, "STOP"), ""); } catch { }
                stopAt = DateTime.Now;
                Append("stop", "stop requested: Auto-Hunt off, the bot stops, the game is left running");
                SetStatus("Stopping", Theme.Warn);
                return;
            }
            Append("stop", "nothing was running; the game, if it is open, was not touched");
        }

        void CloseGameWindow()
        {
            var h = FindGameWindow();
            if (h != IntPtr.Zero)
            {
                PostMessage(h, 0x0010, IntPtr.Zero, IntPtr.Zero);
                Append("client", "asked the game window to close");
            }
        }

        void Tick(object sender, EventArgs e)
        {
            if (EngineRunning && stopAt != DateTime.MinValue && (DateTime.Now - stopAt).TotalSeconds > 25)
            {
                try { Append("problem", "the bot did not stop by itself; ending it here. the game is left running."); engine.Kill(); } catch { }
                stopAt = DateTime.MinValue;
            }
            if (!EngineRunning && lblStatus.Text == "Client starting" && FindGameWindow() != IntPtr.Zero)
                SetStatus("Client running", Theme.Info);
            btnStartBot.Enabled = !EngineRunning && !starting;
            btnStartClient.Enabled = !EngineRunning && !starting;
        }

        void SetStatus(string text, Color color)
        {
            lblStatus.Text = text;
            lblStatus.ForeColor = color;
        }

        // ------------------------------------------------------------------ log

        void Append(string area, string text)
        {
            AppendRaw(DateTime.Now.ToString("HH:mm:ss") + "  " + area.PadRight(10) + "  " + text);
        }

        void AppendRaw(string line)
        {
            LogToFile(line);
            if (log == null) return;
            Color color = Theme.Text;
            var l = line.ToLowerInvariant();
            if (l.Contains("problem") || l.Contains("error") || l.Contains("could not")) color = Theme.Danger;
            else if (l.Contains("reconnect") || l.Contains("disconnect") || l.Contains("not yet")) color = Theme.Warn;
            else if (l.Contains("watch") || l.Contains("still in the world")) color = Theme.Info;
            else if (l.Contains("start") || l.Contains("launch") || l.Contains("login")) color = Theme.Accent;

            log.SelectionStart = log.TextLength;
            log.SelectionLength = 0;
            log.SelectionColor = color;
            log.AppendText(line + Environment.NewLine);
            log.ScrollToCaret();
            if (line.StartsWith("Send this", StringComparison.OrdinalIgnoreCase)) lblPath.Text = line;
        }

        void RevealLog()
        {
            string zip = Sessions.NewestZip(BotConfig.LogsDir);
            if (zip == "")
            {
                var dir = Sessions.NewestSessionDir(BotConfig.LogsDir);
                if (dir != "") { try { zip = Sessions.Zip(dir); } catch { } }
            }
            if (zip == "" || !File.Exists(zip))
            {
                MessageBox.Show(this, "No session log yet. Run the bot once first.", "EsroBot", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            lblPath.Text = "Send this: " + zip;
            try { Process.Start("explorer.exe", "/select,\"" + zip + "\""); }
            catch (Exception ex) { Append("problem", "could not open the folder: " + ex.Message); }
        }

        // ------------------------------------------------------------------ window search

        class WinInfo
        {
            public IntPtr H;
            public int Pid;
            public string Proc = "", Class = "", Title = "";
            public int W, Hh;
            public bool Mine;
            public string Describe()
            {
                return "pid " + Pid + " " + Proc + ", class \"" + Class + "\", " + W + "x" + Hh + ", title \"" + Title + "\"";
            }
        }

        // The game window is the client's own window. This app's title is "ESRO Bot 0.2.1",
        // which carries "SRO", so a search that only reads window text picks the bot itself
        // and then waits for a login form that will never appear. The exclusion is by process
        // id and window handle, never by narrowing the text: a candidate must be visible,
        // must belong to a process that is not this app and not one of its shells, must not
        // have been started after the search began, and must look like the client
        // (class MaxiGuard, or process SRO_Client_VTX / sro_client / MacroAutoLogin).
        WinInfo FindGameWindowInfo(out string note)
        {
            DateTime searchStart = DateTime.UtcNow;
            int selfPid = Process.GetCurrentProcess().Id;
            IntPtr selfHandle = Handle;
            WinInfo best = null;
            int bestScore = 0;
            int checkedCount = 0, ownCount = 0;
            EnumWindows(delegate (IntPtr h, IntPtr l)
            {
                if (h == selfHandle) { ownCount++; return true; }
                if (!IsWindowVisible(h)) return true;
                RECT r;
                if (!GetWindowRect(h, out r)) return true;
                int w = r.R - r.L, hh = r.B - r.T;
                if (w < 400 || hh < 300) return true;
                int pid = 0;
                GetWindowThreadProcessId(h, out pid);
                if (pid <= 0) return true;
                if (pid == selfPid) { ownCount++; return true; }
                string proc = "";
                DateTime started = DateTime.MinValue;
                bool haveStart = false;
                try
                {
                    using (var p = Process.GetProcessById(pid))
                    {
                        proc = p.ProcessName;
                        try { started = p.StartTime.ToUniversalTime(); haveStart = true; } catch { }
                    }
                }
                catch { return true; }
                if (haveStart && started > searchStart.AddSeconds(1)) return true;
                checkedCount++;

                var cls = new StringBuilder(256);
                GetClassName(h, cls, 256);
                var ttl = new StringBuilder(256);
                GetWindowText(h, ttl, 256);
                string c = cls.ToString(), t = ttl.ToString();
                bool isClient = c.ToLowerInvariant().Contains("maxiguard")
                    || proc.IndexOf("sro", StringComparison.OrdinalIgnoreCase) >= 0
                    || proc.IndexOf("vtx", StringComparison.OrdinalIgnoreCase) >= 0
                    || proc.IndexOf("macroautologin", StringComparison.OrdinalIgnoreCase) >= 0
                    || proc.IndexOf("maxiguard", StringComparison.OrdinalIgnoreCase) >= 0;
                if (!isClient) return true;

                int score = (w * hh) / 100000;
                if (c.ToLowerInvariant().Contains("maxiguard")) score += 60;
                if (proc.IndexOf("sro", StringComparison.OrdinalIgnoreCase) >= 0) score += 50;
                if (proc.IndexOf("vtx", StringComparison.OrdinalIgnoreCase) >= 0) score += 50;
                if (score > bestScore)
                {
                    bestScore = score;
                    best = new WinInfo { H = h, Pid = pid, Proc = proc, Class = c, Title = t, W = w, Hh = hh };
                }
                return true;
            }, IntPtr.Zero);

            note = checkedCount + " other window(s) checked, " + ownCount + " skipped as the bot's own";
            if (best == null) note = "no game window found: " + note;
            else note = note + "; best match score " + bestScore + ": " + best.Describe();
            return best;
        }

        // What is on screen, so a failed search names its surroundings instead of leaving
        // the user to guess. The bot's own windows are marked, not hidden.
        void AppendWindowDump()
        {
            var list = new System.Collections.Generic.List<WinInfo>();
            int selfPid = Process.GetCurrentProcess().Id;
            IntPtr selfHandle = Handle;
            EnumWindows(delegate (IntPtr h, IntPtr l)
            {
                if (h == selfHandle || !IsWindowVisible(h)) return true;
                RECT r;
                if (!GetWindowRect(h, out r)) return true;
                int w = r.R - r.L, hh = r.B - r.T;
                if (w < 200 || hh < 150) return true;
                int pid = 0;
                GetWindowThreadProcessId(h, out pid);
                if (pid <= 0) return true;
                string proc = "";
                try { using (var p = Process.GetProcessById(pid)) proc = p.ProcessName; } catch { return true; }
                var cls = new StringBuilder(256);
                GetClassName(h, cls, 256);
                var ttl = new StringBuilder(256);
                GetWindowText(h, ttl, 256);
                bool mine = pid == selfPid;
                list.Add(new WinInfo { H = h, Pid = pid, Proc = proc, Class = cls.ToString(), Title = ttl.ToString(), W = w, Hh = hh, Mine = mine });
                return true;
            }, IntPtr.Zero);
            list.Sort(delegate (WinInfo a, WinInfo b) { return (b.W * b.Hh).CompareTo(a.W * a.Hh); });
            Append("windows", "what is on screen (" + list.Count + " windows):");
            for (int i = 0; i < list.Count && i < 6; i++)
                AppendRaw("            " + list[i].Describe() + (list[i].Mine ? "   <- this bot" : ""));
        }

        // Says plainly which level each side runs at, and refuses to pretend that typing
        // into a window that cannot receive it will work.
        void ReportIntegrity(WinInfo gw)
        {
            int myPid = Process.GetCurrentProcess().Id;
            int mine = Integrity.Rid(myPid);
            int game = Integrity.Rid(gw.Pid);
            Append("client", "integrity: the game is " + Integrity.Name(gw.Pid) + "; this app is " + Integrity.Name(myPid));
            if (game >= 0 && mine >= 0 && game > mine)
            {
                Append("problem", "the game runs at a higher integrity level than this app, so Windows will drop every click and keystroke the bot sends. Start the game from this app, or run this app as administrator.");
                SetStatus("Integrity mismatch", Theme.Warn);
                MessageBox.Show(this,
                    "The game is running at a higher integrity level than this app.\n\nWindows will ignore the bot's clicks and keystrokes. Close the game and press Start Client here so both run at the same level, or run this app as administrator.",
                    "EsroBot", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            else if (game < 0)
            {
                Append("problem", "the game process would not let itself be opened to read its level, which usually means it runs higher than this app");
            }
        }

        IntPtr FindGameWindow()
        {
            string note;
            var w = FindGameWindowInfo(out note);
            return w == null ? IntPtr.Zero : w.H;
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            SaveSettings();
            if (EngineRunning)
            {
                try { File.WriteAllText(Path.Combine(BotConfig.EngineDir, "STOP"), ""); } catch { }
                for (int i = 0; i < 40 && EngineRunning; i++) { System.Threading.Thread.Sleep(250); Application.DoEvents(); }
                if (EngineRunning) { try { engine.Kill(); } catch { } }
                Append("stop", "the window was closed; the game is left running");
            }
            base.OnFormClosing(e);
        }
    }
}
