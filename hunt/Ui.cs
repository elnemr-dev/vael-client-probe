#if NETFRAMEWORK
using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Text;
using System.Threading;
using System.Windows.Forms;

namespace EsroHunt
{
    /// <summary>
    /// The window: the character on the left, the three buttons along the top, the settings in
    /// tabs laid out the way the bot he already uses lays them out, and the live log underneath.
    /// </summary>
    class MainForm : Form
    {
        Settings _s;
        ListBox _chars = new ListBox();
        TextBox _log = new TextBox();
        Label _status;
        Panel _body;
        Button _startClient, _startBot, _stop, _report, _save;
        bool _loading;

        // attack
        CheckBox _skipNearUnique, _berserk, _lure, _noInvisible, _ctfMonsters, _ctfPlayers;
        NumericUpDown _lureCount, _levelDiff;
        TextBox _ignore;

        // target
        CheckBox _autoUnique, _attackPlayers;
        TextBox _uniques;

        // training
        TextBox _slots;

        // general
        TextBox _clientRoot, _loginHost, _serverIp, _username, _password, _character, _pin;
        NumericUpDown _loginPort, _gamePort, _relogin, _loginWait;
        CheckBox _autoLogin, _autoRelogin;

        Process _client;
        Hop _gateway, _agent;
        Hunt _hunt;
        Thread _botThread;
        volatile bool _running;
        volatile bool _hunting;
        bool _hidden;

        public MainForm()
        {
            try { Build(); }
            catch (Exception ex)
            {
                try { File.WriteAllText(Path.Combine(Settings.Dir, "crash.txt"), ex.ToString()); } catch { }
                throw;
            }
        }

        void Build()
        {
            _s = Settings.Load();
            Text = "EsroHunt " + Program.Version;
            Width = 880; Height = 640;
            MinimumSize = new Size(760, 560);
            StartPosition = FormStartPosition.CenterScreen;
            Font = new Font("Segoe UI", 9f);
            BackColor = Color.FromArgb(28, 30, 34);
            ForeColor = Color.Gainsboro;

            // docking is resolved in reverse order of Controls: the body goes in first so it fills
            // whatever the bars leave, and each bar added after it takes its edge before the body
            _body = new Panel { Dock = DockStyle.Fill };
            Controls.Add(_body);
            BuildStats();
            BuildRail();
            BuildShell();
            BuildToolbar();
            BuildTabs();
            BuildLog();
            LoadFromSettings();
            WireAutoSave();
            // land on the fields he has to fill in first when the client folder is not usable yet
            if (Program.FindClientRoot(_s.ClientRoot) == null)
            {
                ShowPage(3);
                Program.Log("the client folder '" + _s.ClientRoot + "' has no SRO_Client_VTX.exe in it, so the window opens on General. Set the folder, then Save.");
            }

            Program.OnLog += Append;
            Program.Log("window ready, version " + Program.Version + ", settings loaded from " + Settings.FilePath);
            Program.LogEmbedded();
            Program.Log("layout: " + DescribeLayout());
            FormClosing += delegate
            {
                SaveSettings();
                Program.OnLog -= Append;
                _hunting = false;
                try { if (_gateway != null) _gateway.Stop(); } catch { }
                try { if (_agent != null) _agent.Stop(); } catch { }
                _gateway = null; _agent = null;
                Program.RestoreHosts();
            };
        }

        Label _lblHp, _lblMp, _lblXp, _lblServer, _lblBot, _lblConn, _lblBadge;
        ProgressBar _barHp, _barMp, _barXp;
        readonly System.Collections.Generic.Dictionary<string, Label> _stats = new System.Collections.Generic.Dictionary<string, Label>();

        void BuildShell()
        {
            // the top band: HP, MP, XP on the left, the three status lines in the middle, a badge slot right
            var band = new Panel { Dock = DockStyle.Top, Height = 58, BackColor = Color.FromArgb(24, 26, 30) };
            _barHp = new ProgressBar { Left = 10, Top = 8, Width = 180, Height = 14, Style = ProgressBarStyle.Continuous };
            _lblHp = new Label { Left = 196, Top = 8, Width = 90, ForeColor = Color.Gainsboro, Text = "HP 0/0" };
            _barMp = new ProgressBar { Left = 10, Top = 26, Width = 180, Height = 14, Style = ProgressBarStyle.Continuous };
            _lblMp = new Label { Left = 196, Top = 26, Width = 90, ForeColor = Color.Gainsboro, Text = "MP 0/0" };
            _barXp = new ProgressBar { Left = 10, Top = 44, Width = 180, Height = 10, Style = ProgressBarStyle.Continuous };
            _lblXp = new Label { Left = 196, Top = 42, Width = 90, ForeColor = Color.Gainsboro, Text = "XP 0%" };
            _lblServer = new Label { Left = 300, Top = 8, Width = 260, ForeColor = Color.FromArgb(150, 200, 150), Text = "server: -" };
            _lblBot = new Label { Left = 300, Top = 26, Width = 260, ForeColor = Color.Gainsboro, Text = "bot: idle" };
            _lblConn = new Label { Left = 300, Top = 44, Width = 260, ForeColor = Color.FromArgb(150, 156, 164), Text = "connection: -" };
            _lblBadge = new Label { Left = 600, Top = 14, Width = 200, Height = 30, ForeColor = Color.FromArgb(220, 200, 140), Text = "VAEL", TextAlign = ContentAlignment.MiddleCenter, BorderStyle = BorderStyle.FixedSingle };
            band.Controls.Add(_barHp); band.Controls.Add(_lblHp); band.Controls.Add(_barMp); band.Controls.Add(_lblMp);
            band.Controls.Add(_barXp); band.Controls.Add(_lblXp); band.Controls.Add(_lblServer); band.Controls.Add(_lblBot);
            band.Controls.Add(_lblConn); band.Controls.Add(_lblBadge);
            Controls.Add(band);
        }

        void BuildRail()
        {
            var rail = new Panel { Dock = DockStyle.Left, Width = 96, BackColor = Color.FromArgb(22, 24, 28) };
            var names = new[] { "Login", "Items", "Setting", "Attack Spot", "Skills", "Chat" };
            for (int i = 0; i < names.Length; i++)
            {
                int idx = i;
                var b = new Button
                {
                    Text = names[i], Left = 6, Top = 8 + i * 56, Width = 84, Height = 48,
                    FlatStyle = FlatStyle.Flat, BackColor = Color.FromArgb(44, 48, 54), ForeColor = Color.Gainsboro
                };
                b.FlatAppearance.BorderColor = Color.FromArgb(80, 86, 94);
                b.Click += delegate { RailClick(idx); };
                rail.Controls.Add(b);
            }
            Controls.Add(rail);
        }

        void RailClick(int index)
        {
            // Login and Setting are the pages that exist; the rest say so plainly
            if (index == 0) { ShowPage(3); return; }     // Login lives on the General page for now
            if (index == 2) { ShowPage(0); return; }     // Setting is the Attack page set
            ShowPage(4);                                  // placeholder page
        }

        void BuildStats()
        {
            var right = new Panel { Dock = DockStyle.Right, Width = 210, BackColor = Color.FromArgb(24, 26, 30) };
            var lines = new[] { "X/Y", "Char", "Level", "Gold", "SP", "Loc", "Total time", "Kills", "XP gained", "XP/min", "XP/h", "SP gained", "SP/min", "SP/h", "Died", "Died/sess", "Itemdrops", "Goldloop" };
            int y = 6;
            foreach (var name in lines)
            {
                right.Controls.Add(new Label { Text = name, Left = 10, Top = y, Width = 80, ForeColor = Color.FromArgb(150, 156, 164) });
                var v = new Label { Text = "-", Left = 92, Top = y, Width = 108, ForeColor = Color.Gainsboro };
                right.Controls.Add(v);
                _stats[name] = v;
                y += 15;
            }
            var buttons = new[] { "Reset stats", "Save settings", "Hide client", "Start training", "Stop training" };
            y += 6;
            for (int i = 0; i < buttons.Length; i++)
            {
                int idx = i;
                var b = new Button
                {
                    Text = buttons[i], Left = 10, Top = y + i * 29, Width = 190, Height = 26,
                    FlatStyle = FlatStyle.Flat, BackColor = Color.FromArgb(48, 52, 58), ForeColor = Color.Gainsboro
                };
                b.FlatAppearance.BorderColor = Color.FromArgb(80, 86, 94);
                b.Click += delegate { StatsButton(idx); };
                right.Controls.Add(b);
            }
            Controls.Add(right);
        }

        void StatsButton(int index)
        {
            switch (index)
            {
                case 0: foreach (var k in new System.Collections.Generic.List<string>(_stats.Keys)) _stats[k].Text = "-"; break;
                case 1: SaveSettings(); Program.Log("settings saved to " + Settings.FilePath); SetStatus("saved"); break;
                case 2:
                    if (_client == null || _client.HasExited) { Program.Log("client: not running"); break; }
                    if (_hidden) { Login.Show(_client); _hidden = false; Program.Log("client: window shown"); }
                    else { Login.Hide(_client); _hidden = true; Program.Log("client: window hidden"); }
                    break;
                case 3: StartBot(); break;
                case 4: StopBot(); break;
            }
        }

        [System.Runtime.InteropServices.DllImport("user32.dll")]
        static extern bool ShowWindowAsync(IntPtr hWnd, int nCmdShow);

        string DescribeLayout()
        {
            var parts = new System.Collections.Generic.List<string>();
            foreach (Control c in Controls)
            {
                var b = c.Bounds;
                var name = c is MenuStrip ? "menu" : c is Panel && c.Dock == DockStyle.Fill ? "body" : c.GetType().Name + "/" + c.Dock;
                parts.Add(name + " " + b.Width + "x" + b.Height + " at " + b.X + "," + b.Y);
            }
            if (_body != null)
                foreach (Control c in _body.Controls)
                {
                    var b = c.Bounds;
                    var name = c == _log ? "log" : (c == _pages ? "pages" : c.GetType().Name + "/" + c.Dock);
                    parts.Add("  in body: " + name + " " + b.Width + "x" + b.Height + " at " + b.X + "," + b.Y);
                }
            return string.Join(" | ", parts.ToArray());
        }

        void BuildToolbar()
        {
            var bar = new Panel { Dock = DockStyle.Top, Height = 46, BackColor = Color.FromArgb(38, 41, 46) };
            _startClient = MakeButton("Start Game", 8, delegate { StartClient(true); }); _startClient.Width = 150;
            _startBot = MakeButton("Go clientless", 166, delegate { }); _startBot.Width = 150; _startBot.Enabled = false;
            _stop = MakeButton("Disconnect", 324, delegate { StopBot(); }); _stop.Width = 150;
            _report = MakeButton("REPORT", 482, delegate { Report(); });
            _save = MakeButton("Save", 582, delegate { SaveSettings(); Program.Log("settings saved to " + Settings.FilePath); SetStatus("saved"); });
            bar.Controls.Add(_startClient); bar.Controls.Add(_startBot); bar.Controls.Add(_stop); bar.Controls.Add(_report); bar.Controls.Add(_save);
            _status = new Label { Text = "idle", ForeColor = Color.FromArgb(150, 200, 150), AutoSize = true, Location = new Point(548, 16) };
            bar.Controls.Add(_status);
            Controls.Add(bar);
        }

        Button MakeButton(string text, int x, EventHandler onClick)
        {
            var b = new Button
            {
                Text = text, Left = x, Top = 9, Width = text == "REPORT" ? 90 : 112, Height = 28,
                FlatStyle = FlatStyle.Flat, BackColor = Color.FromArgb(52, 56, 62), ForeColor = Color.Gainsboro
            };
            b.FlatAppearance.BorderColor = Color.FromArgb(80, 86, 94);
            b.Click += onClick;
            return b;
        }

        void BuildLeft()
        {
            var panel = new Panel { Dock = DockStyle.Left, Width = 210, BackColor = Color.FromArgb(24, 26, 30), Padding = new Padding(8) };
            var title = new Label { Text = "Characters", Dock = DockStyle.Top, Height = 24, ForeColor = Color.FromArgb(150, 156, 164) };
            _chars.Dock = DockStyle.Fill;
            _chars.BackColor = Color.FromArgb(24, 26, 30);
            _chars.ForeColor = Color.Gainsboro;
            _chars.BorderStyle = BorderStyle.None;
            panel.Controls.Add(_chars);
            panel.Controls.Add(title);
            // the list is not shown: there is one character and the settings are what matter
            _chars.Visible = false;
        }

        void BuildLog()
        {
            _log.Multiline = true; _log.ScrollBars = ScrollBars.Vertical; _log.ReadOnly = true;
            _log.Dock = DockStyle.Bottom; _log.Height = 170;
            _log.BackColor = Color.FromArgb(18, 20, 23); _log.ForeColor = Color.FromArgb(180, 220, 180);
            _log.BorderStyle = BorderStyle.None; _log.Font = new Font("Consolas", 8.5f);
            _body.Controls.Add(_log);
        }

        Panel _pages, _host;
        readonly Panel[] _pageList = new Panel[5];
        readonly Button[] _sectionButtons = new Button[4];

        void BuildTabs()
        {
            // four plain buttons in a row, because a tab strip can end up hidden behind another
            // control and then he cannot reach the settings at all
            var bar = new Panel { Dock = DockStyle.Top, Height = 40, BackColor = Color.FromArgb(34, 37, 42) };
            var names = new[] { "Attack", "Target", "Training area", "General" };
            for (int i = 0; i < names.Length; i++)
            {
                int index = i;
                var b = new Button
                {
                    Text = names[i], Left = 8 + i * 122, Top = 6, Width = 114, Height = 28,
                    FlatStyle = FlatStyle.Flat, BackColor = Color.FromArgb(52, 56, 62), ForeColor = Color.Gainsboro
                };
                b.FlatAppearance.BorderColor = Color.FromArgb(90, 96, 104);
                b.Click += delegate { ShowPage(index); };
                bar.Controls.Add(b);
                _sectionButtons[i] = b;
            }
            // a real Windows menu: it is drawn above everything and cannot be covered by a panel
            var menu = new MenuStrip();
            var startMenu = new ToolStripMenuItem("Start");
            startMenu.DropDownItems.Add(new ToolStripMenuItem("Start with the hook (recommended)", null, delegate { StartClient(true); }));
            startMenu.DropDownItems.Add(new ToolStripMenuItem("Start plain, no hook (to compare)", null, delegate { StartClient(false); }));
            menu.Items.Add(startMenu);
            menu.Items.Add(new ToolStripMenuItem("File"));
            var settingsMenu = new ToolStripMenuItem("Settings");
            var names2 = new[] { "Attack", "Target", "Training area", "General" };
            for (int i = 0; i < names2.Length; i++)
            {
                int idx = i;
                settingsMenu.DropDownItems.Add(new ToolStripMenuItem(names2[i], null, delegate { ShowPage(idx); }));
            }
            menu.Items.Add(settingsMenu);
            settingsMenu.DropDownItems.Add(new ToolStripSeparator());
            settingsMenu.DropDownItems.Add(new ToolStripMenuItem("Start the relay fallback (hosts line)", null, delegate
            {
                if (!StartRelays(true)) { SetStatus("relay failed"); return; }
                Program.Log("relay fallback started by hand; the next client start will go through it");
            }));
            menu.Items.Add(new ToolStripMenuItem("Lists"));
            menu.Items.Add(new ToolStripMenuItem("Update"));
            menu.BackColor = Color.FromArgb(38, 41, 46);
            menu.ForeColor = Color.Gainsboro;
            Controls.Add(menu);
            MainMenuStrip = menu;

            _pages = new Panel { Dock = DockStyle.Fill };
            _host = new Panel { Dock = DockStyle.Fill };
            _pages.Controls.Add(_host);
            _pageList[0] = AttackTab();
            _pageList[1] = TargetTab();
            _pageList[2] = TrainingTab();
            _pageList[3] = GeneralTab();
            _pageList[4] = NotBuiltTab();
            foreach (var pg in _pageList) { pg.Dock = DockStyle.Fill; pg.Visible = false; _host.Controls.Add(pg); }
            _pages.Controls.Add(bar);
            _body.Controls.Add(_pages);
            ShowPage(0);
        }

        Panel NotBuiltTab()
        {
            var p = Page();
            p.Controls.Add(new Label { Text = "This page is not built yet.", Left = 24, Top = 24, AutoSize = true, ForeColor = Color.FromArgb(170, 176, 184) });
            return p;
        }

        void ShowPage(int index)
        {
            for (int i = 0; i < _pageList.Length; i++)
            {
                if (_pageList[i] == null) continue;
                _pageList[i].Visible = i == index;
                if (i == index) _pageList[i].BringToFront();
                if (i < _sectionButtons.Length && _sectionButtons[i] != null)
                {
                    _sectionButtons[i].BackColor = i == index ? Color.FromArgb(70, 96, 78) : Color.FromArgb(52, 56, 62);
                }
            }
        }

        static Label L(string text, int x, int y)
        {
            return new Label { Text = text, Location = new Point(x, y), AutoSize = true, ForeColor = Color.FromArgb(150, 156, 164) };
        }

        static CheckBox C(string text, int x, int y)
        {
            return new CheckBox { Text = text, Location = new Point(x, y), AutoSize = true, ForeColor = Color.Gainsboro };
        }

        Panel Page()
        {
            return new Panel { BackColor = Color.FromArgb(32, 35, 40), ForeColor = Color.Gainsboro, AutoScroll = true };
        }

        Panel AttackTab()
        {
            var p = Page();
            _skipNearUnique = C("Skip monsters standing near a unique when a unique is in range", 16, 18);
            _berserk = C("Berserk", 16, 44);
            _lure = C("Lure mode (beta) - pull monsters around the character", 16, 70);
            _lureCount = new NumericUpDown { Left = 330, Top = 68, Width = 60, Minimum = 1, Maximum = 50, BackColor = Color.FromArgb(44, 48, 54), ForeColor = Color.Gainsboro };
            _noInvisible = C("Do not attack while the character is invisible", 16, 96);
            _ctfMonsters = C("Separate rules for monsters in CTF", 16, 122);
            _ctfPlayers = C("Separate rules for players in CTF", 16, 148);
            _levelDiff = new NumericUpDown { Left = 330, Top = 172, Width = 60, Minimum = 0, Maximum = 99, BackColor = Color.FromArgb(44, 48, 54), ForeColor = Color.Gainsboro };
            _ignore = new TextBox { Left = 16, Top = 210, Width = 420, Height = 90, Multiline = true, ScrollBars = ScrollBars.Vertical, BackColor = Color.FromArgb(24, 26, 30), ForeColor = Color.Gainsboro, BorderStyle = BorderStyle.FixedSingle };
            p.Controls.Add(_skipNearUnique); p.Controls.Add(_berserk); p.Controls.Add(_lure); p.Controls.Add(_lureCount);
            p.Controls.Add(_noInvisible); p.Controls.Add(_ctfMonsters); p.Controls.Add(_ctfPlayers);
            p.Controls.Add(L("Skip monsters this many levels above the character (0 = never)", 16, 174));
            p.Controls.Add(_levelDiff);
            p.Controls.Add(L("Ignore list, one name per line", 16, 190));
            p.Controls.Add(_ignore);
            return p;
        }

        Panel TargetTab()
        {
            var p = Page();
            _autoUnique = C("Auto unique selecting", 16, 18);
            _attackPlayers = C("Attack players", 16, 44);
            _uniques = new TextBox { Left = 16, Top = 84, Width = 420, Height = 160, Multiline = true, ScrollBars = ScrollBars.Vertical, BackColor = Color.FromArgb(24, 26, 30), ForeColor = Color.Gainsboro, BorderStyle = BorderStyle.FixedSingle };
            p.Controls.Add(_autoUnique); p.Controls.Add(_attackPlayers);
            p.Controls.Add(L("Uniques to select, one per line", 16, 66));
            p.Controls.Add(_uniques);
            return p;
        }

        Panel TrainingTab()
        {
            var p = Page();
            _slots = new TextBox { Left = 16, Top = 44, Width = 420, Height = 120, Multiline = true, ScrollBars = ScrollBars.Vertical, BackColor = Color.FromArgb(24, 26, 30), ForeColor = Color.Gainsboro, BorderStyle = BorderStyle.FixedSingle };
            p.Controls.Add(L("Script slots the bot cycles, in order: Select, Pull, Pickup, Attack, General, Turn 1-3", 16, 18));
            p.Controls.Add(_slots);
            return p;
        }

        Panel GeneralTab()
        {
            var p = Page();
            _clientRoot = new TextBox { Left = 130, Top = 18, Width = 380, BackColor = Color.FromArgb(24, 26, 30), ForeColor = Color.Gainsboro, BorderStyle = BorderStyle.FixedSingle };
            _loginHost = new TextBox { Left = 130, Top = 48, Width = 240, BackColor = Color.FromArgb(24, 26, 30), ForeColor = Color.Gainsboro, BorderStyle = BorderStyle.FixedSingle };
            _loginPort = new NumericUpDown { Left = 380, Top = 48, Width = 70, Maximum = 65535, BackColor = Color.FromArgb(44, 48, 54), ForeColor = Color.Gainsboro };
            _serverIp = new TextBox { Left = 460, Top = 48, Width = 120, BackColor = Color.FromArgb(24, 26, 30), ForeColor = Color.Gainsboro, BorderStyle = BorderStyle.FixedSingle };
            _gamePort = new NumericUpDown { Left = 130, Top = 78, Width = 70, Maximum = 65535, BackColor = Color.FromArgb(44, 48, 54), ForeColor = Color.Gainsboro };
            _username = new TextBox { Left = 130, Top = 112, Width = 200, BackColor = Color.FromArgb(24, 26, 30), ForeColor = Color.Gainsboro, BorderStyle = BorderStyle.FixedSingle };
            _password = new TextBox { Left = 130, Top = 142, Width = 200, UseSystemPasswordChar = true, BackColor = Color.FromArgb(24, 26, 30), ForeColor = Color.Gainsboro, BorderStyle = BorderStyle.FixedSingle };
            _pin = new TextBox { Left = 380, Top = 172, Width = 120, UseSystemPasswordChar = true, BackColor = Color.FromArgb(24, 26, 30), ForeColor = Color.Gainsboro, BorderStyle = BorderStyle.FixedSingle };
            _character = new TextBox { Left = 130, Top = 172, Width = 200, BackColor = Color.FromArgb(24, 26, 30), ForeColor = Color.Gainsboro, BorderStyle = BorderStyle.FixedSingle };
            _autoLogin = C("Log the character in automatically when the client starts", 16, 206);
            _autoRelogin = C("Restart the client and log back in when the connection drops", 16, 232);
            _relogin = new NumericUpDown { Left = 330, Top = 256, Width = 60, Minimum = 5, Maximum = 3600, BackColor = Color.FromArgb(44, 48, 54), ForeColor = Color.Gainsboro };
            _loginWait = new NumericUpDown { Left = 330, Top = 286, Width = 60, Minimum = 3, Maximum = 120, BackColor = Color.FromArgb(44, 48, 54), ForeColor = Color.Gainsboro };

            var browse = new Button { Text = "Browse...", Left = 520, Top = 16, Width = 90, Height = 24, FlatStyle = FlatStyle.Flat, BackColor = Color.FromArgb(52, 56, 62), ForeColor = Color.Gainsboro };
            browse.Click += delegate
            {
                using (var dlg = new FolderBrowserDialog())
                {
                    dlg.Description = "The folder that holds SRO_Client_VTX.exe";
                    if (!string.IsNullOrEmpty(_clientRoot.Text) && Directory.Exists(_clientRoot.Text)) dlg.SelectedPath = _clientRoot.Text;
                    if (dlg.ShowDialog() == DialogResult.OK) { _clientRoot.Text = dlg.SelectedPath; SaveSettings(); Program.Log("client folder set to " + dlg.SelectedPath); }
                }
            };
            p.Controls.Add(L("Client folder", 16, 20)); p.Controls.Add(_clientRoot); p.Controls.Add(browse);
            p.Controls.Add(L("Login server", 16, 50)); p.Controls.Add(_loginHost); p.Controls.Add(_loginPort);
            p.Controls.Add(L("server address", 380, 50)); p.Controls.Add(_serverIp);
            p.Controls.Add(L("Game port", 16, 80)); p.Controls.Add(_gamePort);
            p.Controls.Add(L("Account", 16, 114)); p.Controls.Add(_username);
            p.Controls.Add(L("Password", 16, 144)); p.Controls.Add(_password);
            p.Controls.Add(L("Character", 16, 174)); p.Controls.Add(_character);
            p.Controls.Add(L("PIN (optional)", 290, 174)); p.Controls.Add(_pin);
            p.Controls.Add(_autoLogin); p.Controls.Add(_autoRelogin);
            p.Controls.Add(L("Seconds to wait after the login before picking the character", 16, 258)); p.Controls.Add(_relogin);
            p.Controls.Add(L("Seconds to wait for the character screen", 16, 288)); p.Controls.Add(_loginWait);
            return p;
        }

        void WireAutoSave()
        {
            // nothing depends on him closing the window: every change is written as it is made
            Action save = delegate { if (!_loading) SaveSettings(); };
            Action<Control> walk = null;
            walk = delegate (Control c)
            {
                var cb = c as CheckBox; if (cb != null) cb.CheckedChanged += delegate { save(); };
                var tb = c as TextBox; if (tb != null) tb.TextChanged += delegate { save(); };
                var nu = c as NumericUpDown; if (nu != null) nu.ValueChanged += delegate { save(); };
                foreach (Control child in c.Controls) walk(child);
            };
            walk(this);
        }

        void LoadFromSettings()
        {
            _loading = true;
            _skipNearUnique.Checked = _s.SkipNearUnique; _berserk.Checked = _s.Berserk;
            _lure.Checked = _s.LureEnabled; _lureCount.Value = Math.Max(1, Math.Min(50, _s.LureCount));
            _noInvisible.Checked = _s.NoAttackInvisible; _ctfMonsters.Checked = _s.CtfMonsters; _ctfPlayers.Checked = _s.CtfPlayers;
            _levelDiff.Value = Math.Max(0, Math.Min(99, _s.LevelDifference));
            _ignore.Text = _s.IgnoreList.Replace("\n", Environment.NewLine);
            _autoUnique.Checked = _s.AutoUnique; _attackPlayers.Checked = _s.AttackPlayers;
            _uniques.Text = _s.UniqueList.Replace("\n", Environment.NewLine);
            _slots.Text = _s.Slots;
            _clientRoot.Text = _s.ClientRoot; _loginHost.Text = _s.LoginHost;
            _loginPort.Value = _s.LoginPort; _gamePort.Value = _s.GamePort; _serverIp.Text = _s.ServerIp;
            _username.Text = _s.Username; _password.Text = _s.Password; _character.Text = _s.Character; _pin.Text = _s.Pin;
            _autoLogin.Checked = _s.AutoLogin; _autoRelogin.Checked = _s.AutoRelogin;
            _relogin.Value = Math.Max(5, Math.Min(3600, _s.ReloginSeconds));
            _loginWait.Value = Math.Max(3, Math.Min(120, _s.LoginWaitSeconds));
            RefreshCharacters();
            _loading = false;
        }

        void SaveSettings()
        {
            _s.SkipNearUnique = _skipNearUnique.Checked; _s.Berserk = _berserk.Checked;
            _s.LureEnabled = _lure.Checked; _s.LureCount = (int)_lureCount.Value;
            _s.NoAttackInvisible = _noInvisible.Checked; _s.CtfMonsters = _ctfMonsters.Checked; _s.CtfPlayers = _ctfPlayers.Checked;
            _s.LevelDifference = (int)_levelDiff.Value;
            _s.IgnoreList = _ignore.Text.Replace("\r\n", "\n");
            _s.AutoUnique = _autoUnique.Checked; _s.AttackPlayers = _attackPlayers.Checked;
            _s.UniqueList = _uniques.Text.Replace("\r\n", "\n");
            _s.Slots = _slots.Text;
            _s.ClientRoot = _clientRoot.Text.Trim(); _s.LoginHost = _loginHost.Text.Trim();
            _s.LoginPort = (int)_loginPort.Value; _s.GamePort = (int)_gamePort.Value; _s.ServerIp = _serverIp.Text.Trim();
            _s.Username = _username.Text.Trim(); _s.Password = _password.Text; _s.Character = _character.Text.Trim(); _s.Pin = _pin.Text;
            _s.AutoLogin = _autoLogin.Checked; _s.AutoRelogin = _autoRelogin.Checked;
            _s.ReloginSeconds = (int)_relogin.Value; _s.LoginWaitSeconds = (int)_loginWait.Value;
            _s.Save();
        }

        void RefreshCharacters()
        {
            _chars.Items.Clear();
            var name = _s.Character.Trim().Length > 0 ? _s.Character.Trim() : "(no character)";
            var user = _s.Username.Trim().Length > 0 ? _s.Username.Trim() : "(no account)";
            _chars.Items.Add(name + "   -   " + user);
            if (_chars.Items.Count > 0) _chars.SelectedIndex = 0;
        }

        void Append(string line)
        {
            if (InvokeRequired) { try { BeginInvoke(new Action<string>(Append), line); } catch { } return; }
            _log.AppendText(line + Environment.NewLine);
        }

        void SetStatus(string text) { if (InvokeRequired) { try { BeginInvoke(new Action<string>(SetStatus), text); } catch { } return; } _status.Text = text; }

        /// <summary>
        /// Puts the hosts line in and brings both relays up. This has to happen before the client
        /// starts, otherwise the client dials the real server directly and nothing can be added to
        /// its session.
        /// </summary>
        bool StartRelays(bool useHosts)
        {
            if (_gateway != null) return true;
            if (useHosts)
            {
                if (!Program.SetHosts()) { Program.Log("relays: the hosts file could not be written"); return false; }
                Program.Log("relays: the hosts line is in place");
            }
            else Program.Log("relays: no hosts line; the client is pointed here by the hook instead");
            var ip = Program.ServerIpFor(_s);
            if (Program.IsLoopback(ip))
            {
                Program.Log("relays: the forward target is " + ip + ", which is this machine. That would loop the session back into itself, so nothing is started. Set the server address in General and press Save.");
                return false;
            }
            Program.Log("relays: the real server is " + ip + " on ports " + _s.LoginPort + " and " + _s.GamePort + " (this is the address the relays forward to, not a name)");
            _gateway = new Hop { Label = "gw", ListenIp = "127.0.0.1", ListenPort = _s.LoginPort, RealHost = ip, RealPort = _s.LoginPort };
            _gateway.Rewrite = f => Program.RewriteAddress(f.Payload);
            _gateway.Start();
            Program.Log("[gw] listening on 127.0.0.1:" + _s.LoginPort + " and forwarding to " + ip + ":" + _s.LoginPort);
            _agent = new Hop { Label = "game", ListenIp = "127.0.0.1", ListenPort = _s.GamePort, RealHost = ip, RealPort = _s.GamePort };
            _hunt = new Hunt(_agent);
            _agent.Start();
            Program.Log("[game] listening on 127.0.0.1:" + _s.GamePort + " and forwarding to " + ip + ":" + _s.GamePort);
            var tick = new Thread(() =>
            {
                while (_gateway != null)
                {
                    try
                    {
                        if (_hunt != null && _hunt.WorldReady)
                        {
                            if (_hunting) _hunt.Tick();
                            SetStatus(_hunting ? _hunt.Summary() : "in the world, not hunting");
                        }
                    }
                    catch (Exception ex) { Program.Log("hunt: " + ex.GetType().Name + ": " + ex.Message); }
                    Thread.Sleep(250);
                }
            }) { IsBackground = true };
            tick.Start();
            return true;
        }

        static string ClientExeName(string root)
        {
            foreach (var n in new[] { "sro_client.exe", "SRO_Client_VTX.exe", "SRO_Client.exe" })
                if (File.Exists(Path.Combine(root, n))) return n;
            return "sro_client.exe";
        }

        void StartClient() { StartClient(true); }

        void StartClient(bool inject)
        {
            SaveSettings();
            if (_client != null && !_client.HasExited) { SetStatus("client already running"); return; }
            var root = Program.FindClientRoot(_s.ClientRoot);
            if (root == null)
            {
                Program.Log("client: there is no SRO_Client_VTX.exe in '" + _s.ClientRoot + "'. Nothing was started. Put the right folder in General and press Save.");
                SetStatus("pick the client folder");
                return;
            }
            SetStatus("starting client");
            var t = new Thread(() =>
            {
                try
                {
                    // no hosts line and no relay for the login: the client talks to the server
                    // itself and the hook sits inside it. A silent fallback is what cost a run.
                    string problem2 = null;
                    if (inject)
                    {
                        Program.Log("client: starting with the hook");
                        _client = Program.LaunchClientInjected(root, Path.Combine(root, ClientExeName(root)), out problem2);
                    }
                    else
                    {
                        Program.Log("client: starting plain, no hook - this is the comparison run");
                        _client = Program.LaunchClient(root);
                    }
                    if (_client == null)
                    {
                        Program.Log("injection: " + (problem2 ?? "the client was not started"));
                        Program.Log("injection: the client was NOT started. The relay fallback is under the Settings menu if you want it, but it is not used automatically.");
                        SetStatus("start failed");
                        return;
                    }
                    Program.Log("client: started from " + root);
                    if (inject)
                    {
                        // prove the command channel end to end on his machine: the hook answers a
                        // ping in hook.log and the tail above copies that answer into this log
                        Program.StartHookLogTail();
                        Thread.Sleep(4000);
                        HookCmd.Send("ping", Program.Log);
                        Thread.Sleep(1500);
                    }
                    if (!_s.AutoLogin) { SetStatus("client up"); return; }
                    var problem = Login.SignBackground(_client, _s, _gateway, _agent, Program.Log, Program.LastLaunchReused);
                    if (problem != null) { Program.Log("login: stopped - " + problem); SetStatus("login stopped"); return; }
                    // the world is read from the traffic, never from the window title
                    for (int i = 0; i < 240 && _hunt != null && !_hunt.WorldReady; i++) Thread.Sleep(500);
                    if (_hunt != null && _hunt.WorldReady) { Program.Log("client: the character is in the world, standing still"); SetStatus("in the world"); }
                    else if (_s.HideClient) { }
                    if (_client != null && !_client.HasExited && _s.HideClient) { Login.Hide(_client); Program.Log("client: window hidden; the Hide client button brings it back"); }
                    else Program.Log("client: the login chain finished but no world traffic arrived; the character may be sitting on a screen we cannot see");
                }
                catch (Exception ex) { Program.Log("client: " + ex.GetType().Name + ": " + ex.Message); SetStatus("client error"); }
            }) { IsBackground = true };
            t.Start();
        }

        void StartBot()
        {
            SaveSettings();
            if (_hunt == null || !_hunt.WorldReady) { Program.Log("bot: not in the world yet. Start Client first and wait for the character to be standing in the world."); SetStatus("not in the world"); return; }
            if (_hunting) { SetStatus("already hunting"); return; }
            _hunting = true;
            Program.Log("bot: auto-hunt on");
            SetStatus("hunting");
        }

        void StopBot()
        {
            _hunting = false;
            Program.Log("bot: auto-hunt off; the session is left alive and the game stays open");
            SetStatus("stopped");
        }

        void Report()
        {
            SetStatus("uploading");
            var t = new Thread(() =>
            {
                var url = Program.UploadLog();
                if (url == null) { Program.Log("report: the upload failed"); SetStatus("report failed"); return; }
                Program.Log("REPORT: " + url);
                SetStatus("report ready");
                try { Clipboard.SetText(url); } catch { }
            }) { IsBackground = true };
            t.Start();
        }
    }
}
#endif
