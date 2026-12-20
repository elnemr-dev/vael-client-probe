using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace EsroProbe
{
    /// <summary>
    /// A standalone clientless probe: it speaks the game's own protocol with no game client at
    /// all, prints every byte both ways, and ends with one verdict line and a report link.
    ///
    /// It does exactly what his own client does on the wire, in the same order:
    ///   gateway: security setup, answer, challenge, accept, identity, login
    ///   agent:   security setup, answer, challenge, accept, identity, login with the queue id
    /// Nothing is read from the game's memory and nothing is patched.
    /// </summary>
    static class Program
    {
        public const string Version = "1.0.0";

        static readonly List<string> Lines = new List<string>();
        static readonly object Gate = new object();
        static string _logPath;
        static bool _fast;

        public static void Log(string line)
        {
            lock (Gate)
            {
                Lines.Add(line);
                Console.WriteLine(line);
            }
        }

        public static string Hex(byte[] data)
        {
            if (data == null || data.Length == 0) return "(empty)";
            var sb = new StringBuilder();
            int n = Math.Min(data.Length, 96);
            for (int i = 0; i < n; i++)
            {
                if (i > 0) sb.Append(' ');
                sb.Append(data[i].ToString("x2"));
            }
            if (data.Length > n) sb.Append(" ... (" + data.Length + " bytes)");
            return sb.ToString();
        }

        static string Ascii(byte[] data)
        {
            var sb = new StringBuilder();
            foreach (byte b in data) sb.Append(b >= 32 && b < 127 ? (char)b : '.');
            return sb.ToString();
        }

        static int Main(string[] args)
        {
            try { Console.OutputEncoding = Encoding.UTF8; } catch { }
            var stamp = DateTime.Now.ToString("yyyy-MM-dd-HHmmss");
            _logPath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "EsroProbe-" + stamp + ".log");

            string label = null;
            bool fast = false;
            foreach (var a in args)
            {
                if (a.StartsWith("--label=", StringComparison.OrdinalIgnoreCase)) label = a.Substring(8);
                if (string.Equals(a, "--fast", StringComparison.OrdinalIgnoreCase)) fast = true;
            }
            _fast = fast;
            Log("EsroProbe " + Version + "  " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + (label != null ? "   [" + label + "]" : ""));
            Log("a clientless probe: no game client, no window, no clicks. it only speaks the protocol.");
            Log("");
            SnapshotProcesses();
            Log("");
            SelfTest();
            Log("");

            string verdict = "NOT RUN";
            try
            {
                verdict = Run(args);
            }
            catch (Exception ex)
            {
                Log("");
                Log("the probe stopped on an error: " + ex.GetType().Name + ": " + ex.Message);
                verdict = "ERROR: " + ex.Message;
            }

            Log("");
            Log("VERDICT: " + verdict);
            var url = Upload(string.Join(Environment.NewLine, Lines.ToArray()));
            if (url != null)
            {
                Log("REPORT: " + url);
            }
            else
            {
                Log("REPORT: (the upload failed; the log is on this machine at " + _logPath + ")");
            }

            try { File.WriteAllText(_logPath, string.Join(Environment.NewLine, Lines.ToArray()), new UTF8Encoding(false)); }
            catch { }

            Log("");
            Log("the log is saved next to this exe: " + _logPath);
            Log("press Enter to close");
            try { Console.ReadLine(); } catch { }
            return 0;
        }

        // ------------------------------------------------------------------ the self test
        /// <summary>
        /// Proves the crypto on this machine before any of it is used: the Blowfish, the key
        /// transform, the count byte and the crc, against values taken from his own client's
        /// packets in the capture. If any of these fail, nothing else in this run can be trusted.
        /// </summary>
        static void SelfTest()
        {
            Log("---- self test (checked against his own client's bytes)");
            int failed = 0;
            Action<string, string, string> check = (name, got, want) =>
            {
                bool ok = string.Equals(got, want, StringComparison.OrdinalIgnoreCase);
                if (!ok) failed++;
                Log(string.Format("  {0,-46} {1}  ({2}{3})", name, ok ? "PASS" : "FAIL", got,
                    ok ? "" : ", expected " + want));
            };

            var bf = new Blowfish(Unhex("0123456789abcdef"));
            check("blowfish, key 0123456789abcdef, block 0", HexFlat(bf.EncryptBlock(new byte[8])), "7b4837a316d5facd");
            var bf0 = new Blowfish(new byte[8]);
            check("blowfish, zero key, block 0", HexFlat(bf0.EncryptBlock(new byte[8])), "4597f94e78dd9861");
            check("key transform", Sec.TransformKey(0x0123456789abcdefUL, 0xdeadbeef, 3).ToString("x16"), "e3f0433ee3f0430e");

            var counter = new Sec.Counter(0x80);
            var counts = new StringBuilder();
            for (int i = 0; i < 4; i++) counts.Append(counter.Next().ToString("x2"));
            check("count byte from seed 0x80", counts.ToString(), "3b48ab3f");

            var hisFrame = Unhex("0c0000503b2619648d0540a7950e64b601cc");
            hisFrame[5] = 0;
            check("crc over his own first packet", new Sec.Checksum(0xf3).Generate(hisFrame).ToString("x2"), "26");

            Log(failed == 0 ? "  the crypto is correct on this machine" : "  " + failed + " CHECK(S) FAILED, the run cannot be trusted");
        }

        static string HexFlat(byte[] data)
        {
            var sb = new StringBuilder();
            foreach (byte b in data) sb.Append(b.ToString("x2"));
            return sb.ToString();
        }

        static byte[] Unhex(string s)
        {
            var b = new byte[s.Length / 2];
            for (int i = 0; i < b.Length; i++) b[i] = byte.Parse(s.Substring(i * 2, 2), NumberStyles.HexNumber, CultureInfo.InvariantCulture);
            return b;
        }

        /// <summary>
        /// Looks at what is already running, without touching it: no window is opened, nothing is
        /// clicked and no process is modified. It only tells the log whether a launcher or a game
        /// client was there when the probe started, because that changes what the server sees.
        /// </summary>
        static void SnapshotProcesses()
        {
            Log("---- what is running on this machine right now");
            var names = new[] { "Silkroad", "SRO_Client_VTX", "MacroAutoLogin", "Replacer", "MaxiGuard" };
            bool any = false;
            foreach (var n in names)
            {
                try
                {
                    var ps = System.Diagnostics.Process.GetProcessesByName(n);
                    foreach (var p in ps)
                    {
                        any = true;
                        Log("  running: " + n + " (pid " + p.Id + ")");
                    }
                }
                catch (Exception ex)
                {
                    Log("  could not look for " + n + ": " + ex.Message);
                }
            }
            if (any) Log("  a launcher or a game client is running, so the server sees the same machine as a normal session");
            else Log("  nothing game-related is running: this is the bare case, no launcher and no client");
        }

        // ------------------------------------------------------------------ the run
        /// <summary>
        /// Gives him the twenty seconds he needs to start the launcher first, without needing a
        /// second press: Enter skips the rest of the wait.
        /// </summary>
        static void Countdown(int seconds)
        {
            Log("if the launcher should run before this, start it now.");
            Log("the probe goes in " + seconds + " seconds, or press Enter to go now.");
            var done = false;
            try
            {
                var t = new Thread(() => { try { Console.ReadLine(); } catch { } done = true; });
                t.IsBackground = true;
                t.Start();
            }
            catch { }
            for (int i = seconds; i > 0 && !done; i--)
            {
                if (i % 5 == 0 || i <= 5) Log("  " + i + "...");
                Thread.Sleep(1000);
            }
            Log("going.");
            Log("");
        }

        static string Run(string[] args)
        {
            string user = null, pass = null;
            var profile = LoadCredentials(ref user, ref pass);
            if (user == null || user.Length == 0)
            {
                Log("the bot has no account saved on this machine, so the login part cannot be tried.");
                Log("the handshake part still runs, because that is the question this probe is here to answer.");
                user = ""; pass = "";
            }
            Log("account: " + (user.Length > 0 ? user : "(none saved)") +
                "   password: " + (pass.Length > 0 ? new string('*', pass.Length) + " (" + pass.Length + " characters)" : "(none saved)"));
            if (pass.Length == 0)
                Log("without a saved password the server will refuse the login; the handshake test is unaffected.");
            if (profile != null && profile.Length > 0) Log("character: " + profile);

            string host = "esro2026.maxiguard.org";
            string hostIp = ResolveOrFallback(host, "51.254.3.210");
            Log("gateway: " + host + " -> " + hostIp + ":11101");
            Log("");
            if (!_fast) Countdown(20); else Log("going straight in (--fast).\n");

            // ---- phase 1: the gateway
            Log("================ phase 1: the gateway ================");
            var gw = new SilkClient("gw");
            if (!gw.Connect(hostIp, 11101, 12000))
                return "COULD NOT REACH THE GATEWAY";

            if (!gw.Handshake(8000))
            {
                gw.Close();
                return "REFUSED AT THE HANDSHAKE (gateway): " + gw.HandshakeNote;
            }

            gw.Send(0x2001, Identity("SR_Client"));
            Frame f = null;
            try { f = gw.ReadFrame(6000); } catch (Exception ex) { Log("  reading the gateway identity failed: " + ex.Message); }
            if (f != null && f.Opcode == 0x2001)
                Log("  the gateway calls itself: " + Ascii(f.Content));

            var login = new List<byte>();
            login.Add(22);                                   // content id / locale, the launcher passes /22
            AddString(login, user);
            AddString(login, pass);
            login.Add(0); login.Add(0);                      // shard id
            gw.Send(0x6102, login.ToArray());

            uint queueId = 0;
            string agentIp = null;
            int agentPort = 0;
            string gatewayAnswer = "no answer to the login";
            for (int i = 0; i < 6; i++)
            {
                Frame r;
                try { r = gw.ReadFrame(6000); }
                catch (Exception ex) { gatewayAnswer = "the gateway closed: " + ex.Message; break; }
                if (r.Opcode == 0xA102)
                {
                    gatewayAnswer = ParseLoginAck(r.Content, out queueId, out agentIp, out agentPort);
                    break;
                }
            }
            Log("  gateway login answer: " + gatewayAnswer);
            gw.Close();

            if (agentIp == null)
            {
                return "GATEWAY ACCEPTED THE HANDSHAKE BUT NOT THE LOGIN: " + gatewayAnswer;
            }

            // ---- phase 2: the agent
            Log("");
            Log("================ phase 2: the agent at " + agentIp + ":" + agentPort + " ================");
            var ag = new SilkClient("ag");
            if (!ag.Connect(agentIp, agentPort, 12000))
                return "THE GATEWAY NAMED " + agentIp + ":" + agentPort + " BUT IT COULD NOT BE REACHED";

            if (!ag.Handshake(8000))
            {
                ag.Close();
                return "REFUSED AT THE HANDSHAKE (agent): " + ag.HandshakeNote;
            }

            ag.Send(0x2001, Identity("SR_Client"));
            try { var idf = ag.ReadFrame(6000); Log("  the agent calls itself: " + Ascii(idf.Content)); }
            catch (Exception ex) { Log("  reading the agent identity failed: " + ex.Message); }

            var auth = new List<byte>();
            auth.AddRange(BitConverter.GetBytes(queueId));
            AddString(auth, user);
            AddString(auth, pass);
            auth.Add(22);
            auth.AddRange(new byte[] { 0x02, 0x00, 0x00, 0x00, 0x00, 0x01 });   // a mac address
            ag.Send(0x6103, auth.ToArray());

            string agentAnswer = "no answer to the login";
            for (int i = 0; i < 10; i++)
            {
                Frame r;
                try { r = ag.ReadFrame(6000); }
                catch (Exception ex) { agentAnswer = "the agent closed: " + ex.Message; break; }
                if (r.Opcode == 0xA102)
                {
                    uint q2; string ip2; int p2;
                    agentAnswer = ParseLoginAck(r.Content, out q2, out ip2, out p2);
                    break;
                }
                if (r.Opcode == 0x7007 || r.Opcode == 0x7001 || r.Opcode == 0xB007)
                {
                    agentAnswer = "the agent sent character data (opcode 0x" + r.Opcode.ToString("x4") + "), the login was accepted";
                    break;
                }
            }
            ag.Close();
            Log("  agent login answer: " + agentAnswer);

            if (agentAnswer.StartsWith("accepted"))
                return "THE SERVER LET US IN WITH NO GAME CLIENT: " + agentAnswer;
            return "GATEWAY OK, AGENT SAID: " + agentAnswer;
        }

        static string ParseLoginAck(byte[] c, out uint queueId, out string agentIp, out int agentPort)
        {
            queueId = 0; agentIp = null; agentPort = 0;
            if (c.Length < 1) return "an empty login answer";
            byte result = c[0];
            if (result == 0x01)
            {
                int pos = 1;
                if (c.Length >= pos + 4) { queueId = BitConverter.ToUInt32(c, pos); pos += 4; }
                string ip = ReadString(c, ref pos);
                int port = 0;
                if (c.Length >= pos + 2) { port = BitConverter.ToUInt16(c, pos); pos += 2; }
                agentIp = string.IsNullOrEmpty(ip) ? "51.254.3.210" : ip;
                agentPort = port > 0 ? port : 18017;
                return "accepted, queue id " + queueId + ", agent " + agentIp + ":" + agentPort;
            }
            if (result == 0x02)
            {
                string code = c.Length > 1 ? c[1].ToString(CultureInfo.InvariantCulture) : "?";
                string meaning = "unknown";
                switch (code)
                {
                    case "1": meaning = "wrong username or password"; break;
                    case "2": meaning = "blocked"; break;
                    case "4": meaning = "this account is already connected"; break;
                    case "6": meaning = "the server is full"; break;
                    case "0": meaning = "this ip has reached its connection limit"; break;
                }
                return "refused, error code " + code + " (" + meaning + ")";
            }
            return "an answer with result 0x" + result.ToString("x2");
        }

        static byte[] Identity(string module)
        {
            var l = new List<byte>();
            AddString(l, module);
            l.Add(0);
            return l.ToArray();
        }

        static void AddString(List<byte> l, string s)
        {
            var b = Encoding.ASCII.GetBytes(s ?? "");
            l.AddRange(BitConverter.GetBytes((ushort)b.Length));
            l.AddRange(b);
        }

        static string ReadString(byte[] c, ref int pos)
        {
            if (c.Length < pos + 2) return "";
            int len = BitConverter.ToUInt16(c, pos);
            pos += 2;
            if (c.Length < pos + len) return "";
            var s = Encoding.ASCII.GetString(c, pos, len);
            pos += len;
            return s;
        }

        static string ResolveOrFallback(string host, string fallback)
        {
            try
            {
                var addrs = Dns.GetHostAddresses(host);
                if (addrs.Length > 0) return addrs[0].ToString();
            }
            catch (Exception ex)
            {
                Log("  the name " + host + " did not resolve here (" + ex.Message + "), using the address the capture showed");
            }
            return fallback;
        }

        // ------------------------------------------------------------------ the bot's own settings
        static string LoadCredentials(ref string user, ref string pass)
        {
            var envUser = Environment.GetEnvironmentVariable("ESRO_USER");
            var envPass = Environment.GetEnvironmentVariable("ESRO_PASS");
            if (!string.IsNullOrEmpty(envUser))
            {
                user = envUser;
                pass = envPass ?? "";
                Log("account: " + user + "   password: " + (pass.Length > 0 ? new string('*', pass.Length) : "(empty)") + "   (from the environment)");
                return null;
            }
            var path = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "EsroBot", "settings.json");
            Log("settings: " + path);
            if (!File.Exists(path))
            {
                Log("  the bot has never saved settings on this machine");
                return null;
            }
            string text;
            try { text = File.ReadAllText(path); }
            catch (Exception ex) { Log("  the settings could not be read: " + ex.Message); return null; }

            var users = Regex.Matches(text, "\"username\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
            var passes = Regex.Matches(text, "\"password\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
            var names = Regex.Matches(text, "\"name\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
            int selected = 0;
            var sel = Regex.Match(text, "\"selected\"\\s*:\\s*(\\d+)");
            if (sel.Success) selected = int.Parse(sel.Groups[1].Value, CultureInfo.InvariantCulture);

            if (users.Count == 0) return null;
            int idx = selected < users.Count ? selected : 0;
            for (int i = 0; i < users.Count; i++)
            {
                if (users[i].Groups[1].Value.Length > 0) { idx = i; break; }
            }
            user = Unescape(users[idx].Groups[1].Value);
            pass = passes.Count > idx ? Unescape(passes[idx].Groups[1].Value) : "";
            return names.Count > idx ? Unescape(names[idx].Groups[1].Value) : null;
        }

        static string Unescape(string s)
        {
            return s.Replace("\\\"", "\"").Replace("\\\\", "\\").Replace("\\n", "\n").Replace("\\r", "\r").Replace("\\t", "\t");
        }

        // ------------------------------------------------------------------ the report
        static string Upload(string text)
        {
            Log("");
            Log("sending the report out");
            var title = "EsroProbe " + Version + " " + DateTime.Now.ToString("yyyy-MM-dd HH:mm");
            var url = Post("https://dpaste.com/api/v2/", "application/x-www-form-urlencoded",
                Encoding.UTF8.GetBytes("content=" + Uri.EscapeDataString(Cut(text, 200000)) +
                                       "&expiry_days=7&title=" + Uri.EscapeDataString(title)));
            if (url != null) return url;
            var cut = Cut(text, 56000);
            url = Post("https://paste.rs/", "text/plain; charset=utf-8", Encoding.UTF8.GetBytes(cut));
            return url;
        }

        static string Cut(string s, int max)
        {
            return s.Length <= max ? s : s.Substring(0, max) + Environment.NewLine + "... [cut here]";
        }

        static string Post(string url, string contentType, byte[] body)
        {
            try
            {
                ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
                var req = (HttpWebRequest)WebRequest.Create(url);
                req.Method = "POST";
                req.ContentType = contentType;
                req.ContentLength = body.Length;
                req.Timeout = 30000;
                req.ReadWriteTimeout = 30000;
                req.UserAgent = "EsroProbe/" + Version;
                using (var s = req.GetRequestStream()) s.Write(body, 0, body.Length);
                using (var resp = (HttpWebResponse)req.GetResponse())
                using (var reader = new StreamReader(resp.GetResponseStream()))
                {
                    var answer = reader.ReadToEnd().Trim();
                    if (Regex.IsMatch(answer, "^https?://\\S+$"))
                    {
                        Log("  uploaded to " + url + " -> " + answer);
                        return answer;
                    }
                    Log("  " + url + " answered with something that is not a link: " + Cut(answer, 200));
                }
            }
            catch (Exception ex)
            {
                Log("  the upload to " + url + " failed: " + ex.Message);
            }
            return null;
        }
    }
}
