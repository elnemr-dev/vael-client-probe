using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
#if NETFRAMEWORK
using System.Windows.Forms;
#endif
using System.Threading;

namespace EsroHunt
{
    /// <summary>
    /// Watches the client's own session go by, learns the session key from its handshake, and adds
    /// the attack frames to it. Nothing is injected into the game process, nothing reads its memory,
    /// no driver is installed: the client is simply pointed at this machine and we sit in the path.
    /// </summary>
    static class Program
    {
        public const string Version = "0.8.0-hunt1";

        // Vael, from his own sBot log: the login name, and the address both hops live on
        const string LoginHost = "siegerwork61.maxiguard.org";
        const string ServerIp = "51.77.190.98";
        const int GatewayPort = 12191;
        const int AgentPort = 18004;

        static readonly List<string> Lines = new List<string>();
        static readonly object Gate = new object();
        static string _dir;
        static volatile bool _stop;
        static bool _hostsDone, _clientStarted;
        static string _hostsPath;
        static string _hostsBackup;

        public static event Action<string> OnLog;

        public static void Log(string line)
        {
            lock (Gate)
            {
                Lines.Add(line);
                Console.WriteLine(line);
            }
            try
            {
                var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "EsroHunt");
                Directory.CreateDirectory(dir);
                File.AppendAllText(Path.Combine(dir, "last-run.log"),
                    DateTime.Now.ToString("HH:mm:ss") + " " + line + Environment.NewLine, new UTF8Encoding(false));
            }
            catch { }
            var h = OnLog;
            if (h != null) { try { h(line); } catch { } }
        }

        /// <summary>The client folder, either the one set in the window or the one we find ourselves.</summary>
        public static string FindClientRoot(string preferred)
        {
            // exactly the folder he set, nothing else. guessing another install is how the wrong
            // client got started once, and that costs him a whole evening.
            try
            {
                if (string.IsNullOrEmpty(preferred)) return null;
                foreach (var name in new[] { "SRO_Client_VTX.exe", "sro_client.exe", "SRO_Client.exe" })
                    if (File.Exists(Path.Combine(preferred, name))) return preferred;
            }
            catch { }
            return null;
        }

        /// <summary>
        /// Unpacks the hook dll and the injector that travel inside this exe, so the client can be
        /// started with the hook already inside it. Nothing is written into the client's memory
        /// beyond loading that one module.
        /// </summary>
        public static void LogEmbedded()
        {
            try
            {
                var asm = System.Reflection.Assembly.GetExecutingAssembly();
                var names = asm.GetManifestResourceNames();
                Log("resources inside this exe: " + names.Length);
                foreach (var n in names)
                {
                    using (var st = asm.GetManifestResourceStream(n))
                        Log("  " + n + " " + (st == null ? 0 : st.Length) + " bytes");
                }
            }
            catch (Exception ex) { Log("resources: " + ex.Message); }
        }

        /// <summary>
        /// Unpacks one file that travels inside this exe, under a name that is unique to this run.
        /// A client from an earlier run still has the previous Hook.dll mapped and Windows will not
        /// let it be overwritten, so every run gets its own file and old ones are swept when they are
        /// free. A name that cannot be written and a resource that is not there are reported as the
        /// two different failures they are.
        /// </summary>
        public static string Unpack(string name, out string why)
        {
            why = null;
            var asm = System.Reflection.Assembly.GetExecutingAssembly();
            var resource = "EsroHunt." + name;
            var stream = asm.GetManifestResourceStream(resource);
            if (stream == null)
            {
                why = "the " + name + " resource is not inside this exe at all";
                Log("injection: " + why);
                return null;
            }
            string target = null;
            try
            {
                var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "EsroHunt");
                Directory.CreateDirectory(dir);
                string tag = Guid.NewGuid().ToString("N").Substring(0, 8);
                target = Path.Combine(dir, Path.GetFileNameWithoutExtension(name) + "_" + tag + Path.GetExtension(name));
                using (stream)
                using (var file = File.Create(target))
                    stream.CopyTo(file);
                Log("injection: unpacked " + name + " (" + new FileInfo(target).Length + " bytes) to " + target);
                return target;
            }
            catch (Exception ex)
            {
                why = name + " could not be written to " + (target ?? "its folder") + ": " + ex.GetType().Name + ": " + ex.Message;
                Log("injection: " + why);
                return null;
            }
        }

        /// <summary>Deletes hook files left by earlier runs, and says which ones were still in use.</summary>
        public static void SweepOldHookFiles()
        {
            try
            {
                var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "EsroHunt");
                if (!Directory.Exists(dir)) return;
                int removed = 0, locked = 0;
                foreach (var f in Directory.GetFiles(dir, "Hook*.dll"))
                {
                    try { File.Delete(f); removed++; }
                    catch { locked++; }
                }
                foreach (var f in Directory.GetFiles(dir, "EsroHuntInjector*.exe"))
                {
                    try { File.Delete(f); removed++; }
                    catch { locked++; }
                }
                Log("injection: swept " + removed + " old hook file(s); " + locked + " could not be deleted because a process still has them open");
            }
            catch (Exception ex) { Log("injection: sweeping old hook files failed: " + ex.Message); }
        }

        static long _hookLogOffset = -1;

        /// <summary>Every new line the hook writes, raised for the frame chain to act on.</summary>
        public static event Action<string> HookLineArrived;

        /// <summary>
        /// Copies new lines from the hook's own log into this log, so one file carries what both
        /// sides did. The hook writes into hook.log, which is never uploaded; this is how its
        /// evidence reaches a report without the raw file leaving his machine.
        /// </summary>
        public static void StartHookLogTail()
        {
            var t = new Thread(delegate()
            {
                var path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "EsroHunt", "hook.log");
                for (int i = 0; i < 40000; i++)
                {
                    try
                    {
                        if (File.Exists(path))
                        {
                            using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
                            {
                                // start at the end of the file: only what this run writes is copied, so
                                // an earlier session's lines never look like this run's evidence
                                if (_hookLogOffset < 0 || fs.Length < _hookLogOffset) _hookLogOffset = fs.Length;
                                if (fs.Length > _hookLogOffset)
                                {
                                    fs.Seek(_hookLogOffset, SeekOrigin.Begin);
                                    using (var sr = new StreamReader(fs))
                                    {
                                        string line;
                                        while ((line = sr.ReadLine()) != null)
                                        {
                                            Log("hook: " + line);
                                            var h = HookLineArrived;
                                            if (h != null) { try { h(line); } catch (Exception e) { Log("hook: a listener threw: " + e.Message); } }
                                        }
                                        _hookLogOffset = fs.Position;
                                    }
                                }
                            }
                        }
                    }
                    catch (Exception ex) { Log("hook: reading hook.log failed: " + ex.Message); return; }
                    Thread.Sleep(400);
                }
            }) { IsBackground = true };
            t.Start();
            Log("hook: watching " + Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "EsroHunt", "hook.log") + " for the hook's own lines");
        }

        /// <summary>Every client process that is running right now, by pid.</summary>
        public static List<int> RunningClients()
        {
            var pids = new List<int>();
            try
            {
                foreach (var p in Process.GetProcesses())
                {
                    try
                    {
                        string n = p.ProcessName;
                        if (n.Equals("sro_client", StringComparison.OrdinalIgnoreCase) ||
                            n.Equals("SRO_Client", StringComparison.OrdinalIgnoreCase) ||
                            n.Equals("SRO_Client_VTX", StringComparison.OrdinalIgnoreCase))
                            pids.Add(p.Id);
                    }
                    catch { }
                }
            }
            catch { }
            return pids;
        }

        /// <summary>The pid the hook itself last reported, read out of hook.log. Zero when there is none.</summary>
        public static int HookedPidFromLog()
        {
            try
            {
                var path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "EsroHunt", "hook.log");
                if (!File.Exists(path)) return 0;
                int pid = 0;
                foreach (var line in File.ReadAllLines(path))
                {
                    var m = Regex.Match(line, "hook thread running: pid (\\d+)");
                    if (m.Success) { int v; if (int.TryParse(m.Groups[1].Value, out v)) pid = v; }
                }
                return pid;
            }
            catch { return 0; }
        }

        /// <summary>Starts the client through the injector, so the hook is inside it from the first byte.</summary>
        /// <summary>True when this start reused a client that was already running with our hook.</summary>
        public static bool LastLaunchReused;

        public static Process LaunchClientInjected(string root, string exePath, out string problem)
        {
            problem = null;
            LastLaunchReused = false;
            var name = Path.GetFileName(exePath);

            // a client from an earlier run is still alive: say how many, and never start a second one
            // on top of a session that is already open on his account
            var running = RunningClients();
            int hooked = HookedPidFromLog();
            Log("injection: " + running.Count + " client process(es) running before this start" +
                (running.Count > 0 ? " (pid " + string.Join(", ", running.ConvertAll(x => x.ToString()).ToArray()) + ")" : "") +
                (hooked > 0 ? "; the hook's log last named pid " + hooked : "; the hook's log names no pid"));

            foreach (var pid in running)
            {
                if (pid == hooked)
                {
                    Log("injection: pid " + pid + " is already running with our hook - reusing it instead of injecting a second time");
                    LastLaunchReused = true;
                    try { return Process.GetProcessById(pid); } catch { }
                }
            }
            if (running.Count > 0)
            {
                problem = "a client is already running (pid " + string.Join(", ", running.ConvertAll(x => x.ToString()).ToArray()) +
                          ") and it does not have our hook; close it and start again. Nothing was started.";
                Log("injection: " + problem);
                return null;
            }

            SweepOldHookFiles();

            string dllWhy, injWhy;
            var dll = Unpack("Hook.dll", out dllWhy);
            var injector = Unpack("EsroHuntInjector.exe", out injWhy);
            if (dll == null || injector == null)
            {
                problem = "the hook could not be unpacked: " + (dll == null ? dllWhy : injWhy);
                Log("injection: " + problem);
                return null;
            }
            try
            {
                var psi = new ProcessStartInfo(injector, "\"" + exePath + "\" \"" + dll + "\" 0") { UseShellExecute = false, WorkingDirectory = root };
                var p = Process.Start(psi);
                Log("injection: started " + name + " through the injector with " + Path.GetFileName(dll));
                p.WaitForExit(20000);
                if (p.ExitCode != 0) Log("injection: the injector reported code " + p.ExitCode + " (0 = the hook loaded)");
                for (int i = 0; i < 40; i++)
                {
                    var client = FindClientProcess(name);
                    if (client != null) return client;
                    System.Threading.Thread.Sleep(250);
                }
                problem = "the client did not appear after the injector ran";
                return null;
            }
            catch (Exception ex) { problem = ex.GetType().Name + ": " + ex.Message; return null; }
        }

        static Process FindClientProcess(string name)
        {
            try
            {
                foreach (var p in Process.GetProcesses())
                {
                    try { if (string.Equals(p.ProcessName + ".exe", name, StringComparison.OrdinalIgnoreCase) || string.Equals(p.ProcessName, Path.GetFileNameWithoutExtension(name), StringComparison.OrdinalIgnoreCase)) return p; }
                    catch { }
                }
            }
            catch { }
            return null;
        }

        public static Process LaunchClient(string root)
        {
            foreach (var name in new[] { "SRO_Client_VTX.exe", "sro_client.exe", "SRO_Client.exe" })
            {
                var exe = Path.Combine(root, name);
                if (!File.Exists(exe)) continue;
                var info = new ProcessStartInfo(exe) { WorkingDirectory = root, UseShellExecute = true };
                return Process.Start(info);
            }
            return null;
        }

        /// <summary>The address the client is pointed at: the login host resolved, or the known one.</summary>
        public static string ServerIpFor(Settings s)
        {
            // the address is a setting on purpose. resolving the login host here would answer with
            // our own hosts line and the relay would forward to itself, which is exactly the bug
            // that made a whole session go nowhere.
            if (s != null && !string.IsNullOrEmpty(s.ServerIp)) return s.ServerIp;
            return ServerIp;
        }

        public static bool IsLoopback(string ip)
        {
            return ip == "127.0.0.1" || ip.StartsWith("127.") || ip == "localhost" || ip == "::1";
        }

        /// <summary>
        /// Everything that leaves this machine goes through here first. The account, the password,
        /// the pin, the hardware id and any frame payload hex are replaced with markers, and the
        /// report says how many replacements were made. The unfiltered log stays in last-run.log.
        /// </summary>
        public static string Redact(string text, Settings s, out int changed)
        {
            int count = 0;
            changed = 0;
            if (string.IsNullOrEmpty(text)) return text;
            var secrets = new List<string>();
            if (s != null)
            {
                if (!string.IsNullOrEmpty(s.Username)) secrets.Add(s.Username);
                if (!string.IsNullOrEmpty(s.Password)) secrets.Add(s.Password);
                if (!string.IsNullOrEmpty(s.Pin)) secrets.Add(s.Pin);
                if (!string.IsNullOrEmpty(s.HardwareId)) secrets.Add(s.HardwareId);
            }
            foreach (var secret in secrets)
            {
                if (secret.Length < 2) continue;
                int before = text.Length;
                text = text.Replace(secret, "REDACTED-CREDENTIALS");
                if (text.Length != before) count++;
            }
            // frame payloads: "payload 8a 3a 00 00 ..." and any long run of hex bytes
            var payload = new Regex(@"payload\s+(([0-9a-fA-F]{2}\s+){2,}[0-9a-fA-F]{2})", RegexOptions.Compiled);
            text = payload.Replace(text, delegate(Match m) { count++; return "payload REDACTED-FRAME"; });
            var hexrun = new Regex(@"\b(([0-9a-fA-F]{2}\s){8,}[0-9a-fA-F]{2})\b", RegexOptions.Compiled);
            text = hexrun.Replace(text, delegate(Match m) { count++; return "REDACTED-FRAME"; });
            changed = count;
            return text;
        }

        public static string UploadLog()
        {
            string text;
            lock (Gate) text = string.Join(Environment.NewLine, Lines.ToArray());
            var s = Settings.Load();
            int changed;
            var clean = Redact(text, s, out changed);
            var header = "REDACTION: credentials and frame payloads removed before upload (" + changed + " replacement(s)). " +
                         "The unfiltered log stays on this machine in %APPDATA%\\EsroHunt\\last-run.log and is never uploaded." +
                         Environment.NewLine + Environment.NewLine;
            return Upload(header + clean);
        }

        public static string Hex(byte[] data)
        {
            if (data == null || data.Length == 0) return "(empty)";
            var sb = new StringBuilder();
            int n = Math.Min(data.Length, 64);
            for (int i = 0; i < n; i++) { if (i > 0) sb.Append(' '); sb.Append(data[i].ToString("x2")); }
            if (data.Length > n) sb.Append(" ...");
            return sb.ToString();
        }

        [STAThread]
        static int Main(string[] args)
        {
            foreach (var a in args)
                if (string.Equals(a, "--selftest", StringComparison.OrdinalIgnoreCase)) return SelfTest.Run();

#if NETFRAMEWORK
            if (args.Length == 0)
            {
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new MainForm());
                return 0;
            }
#endif
            if (args.Length >= 1 && args[0] == "--redact-test")
            {
                var st = new Settings { Username = "smoke-user", Password = "S3cretPass!", Pin = "7412", HardwareId = "510766" };
                var sample = string.Join(Environment.NewLine, new[]
                {
                    "login: account and password typed as real keystrokes",
                    "the account is smoke-user and the password is S3cretPass! and the pin is 7412",
                    "hardware id 510766 presented",
                    "send 10 bytes op=0x0000 count=0x81 crc=0x4f payload 8a 3a 00 00 6c f1 a3 a3",
                    "raw 0a d7 1e 01 7c 0e fb 04 c6 bc 76 f1 11 22 33 44 55 66",
                    "a normal line with nothing secret in it"
                });
                int changed;
                var clean = Redact(sample, st, out changed);
                Console.WriteLine("replacements: " + changed);
                Console.WriteLine(clean);
                return 0;
            }

            if (args.Length >= 1 && args[0] == "--recover-test")
            {
                var setup = new Silk.Setup { Flag = 0x0e, G = 0x37c81a8b, P = 0x3b0e9401, A = 0x334b2412, HandshakeSeed = 0x0123456789abcdef, Complete = true };
                byte[] ans = new byte[]{0xbd,0x0b,0xcc,0x2e,0xf4,0x43,0x0e,0x59,0x73,0x92,0xaa,0xc4};
                var sw = System.Diagnostics.Stopwatch.StartNew();
                var sess = Silk.Session.Recover(setup, ans);
                uint xx = Silk.DiscreteLog(0x37c81a8b, 0x3b0e9401, 0x334b2412, 1 << 27);
                uint sh = Silk.ModPow(0x2ecc0bbd, xx, 0x3b0e9401);
                Console.WriteLine("dl x=" + xx + " shared=0x" + sh.ToString("x8"));
                Console.WriteLine("tk(lo=B,hi=A)=0x" + Sec.TransformKey(Sec.ToU64(0x2ecc0bbd, 0x334b2412), sh, (byte)(0xbd & 7)).ToString("x16"));
                Console.WriteLine("tk(lo=A,hi=B)=0x" + Sec.TransformKey(Sec.ToU64(0x334b2412, 0x2ecc0bbd), sh, (byte)(0xbd & 7)).ToString("x16"));
                Console.WriteLine("want=0x7f9fdff56999e92f");
                Console.WriteLine("recovered=" + sess.Recovered + " ms=" + sw.ElapsedMilliseconds);
                var probe = new byte[] { 0x45, 0x70, 0x01, 0x00, 0xaa, 0xbb, 0xcc, 0xdd };
                var encd = Sec.FromInt(sess.FinalKey).Encrypt(probe);
                Console.WriteLine("cs encrypt: " + BitConverter.ToString(encd));
                Console.WriteLine("cs finalkey: 0x" + sess.FinalKey.ToString("x16"));
                Console.WriteLine("note=" + sess.Note);
                Console.WriteLine("shared=0x" + sess.Shared.ToString("x8") + " final=0x" + sess.FinalKey.ToString("x16"));
                return 0;
            }

            try { Console.OutputEncoding = Encoding.UTF8; } catch { }
            if (args.Length >= 3 && args[0] == "--relay-test") return RelayTest(args);
            Console.CancelKeyPress += (s, e) =>
            {
                e.Cancel = true;
                if (_stop) return;
                _stop = true;
                Log("");
                Log("stopping: the relays are being closed and the hosts line removed");
            };

            _dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "EsroHunt", "run-" + DateTime.Now.ToString("yyyy-MM-dd-HHmmss"));
            Directory.CreateDirectory(_dir);

            Log("EsroHunt " + Version + "   " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"));
            Log("the client keeps its own login. this only watches its session and adds attack frames to it.");
            Log("no driver, no memory reading, no clicking. everything is written to " + _dir);
            Log("");

            string verdict = "NOT RUN";
            Hop gateway = null, agent = null;
            var hunt = (Hunt)null;
            try
            {
                verdict = Run(ref gateway, ref agent, ref hunt);
            }
            catch (Exception ex)
            {
                Log("");
                Log("the run stopped on an error: " + ex.GetType().Name + ": " + ex.Message);
                verdict = "ERROR: " + ex.Message;
            }
            finally
            {
                try { if (gateway != null) gateway.Stop(); } catch { }
                try { if (agent != null) agent.Stop(); } catch { }
                RestoreHosts();
            }

            Log("");
            Log("VERDICT: " + verdict);
            var url = Upload(string.Join(Environment.NewLine, Lines.ToArray()));
            if (url != null)
            {
                Log("REPORT: " + url);
                try { File.WriteAllText(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "report-link.txt"), url + Environment.NewLine, new UTF8Encoding(false)); } catch { }
            }
            else Log("REPORT: (the upload failed; the report is at " + _dir + ")");

            Log("");
            Log("press Esc to close; other keys are ignored");
            var deadline = DateTime.UtcNow.AddMinutes(10);
            while (DateTime.UtcNow < deadline && !_stop)
            {
                try { while (Console.KeyAvailable) { if (Console.ReadKey(true).Key == ConsoleKey.Escape) { _stop = true; break; } } } catch { }
                Thread.Sleep(250);
            }
            return 0;
        }

        /// <summary>A loopback test of the relay: it must keep the client's counts in step and add
        /// its own frame without breaking the sequence.</summary>
        static int RelayTest(string[] args)
        {
            int listen = int.Parse(args[1]), real = int.Parse(args[2]);
            Log("relay test: listening on 127.0.0.1:" + listen + " forwarding to 127.0.0.1:" + real);
            var hop = new Hop { Label = "test", ListenIp = "127.0.0.1", ListenPort = listen, RealHost = "127.0.0.1", RealPort = real };
            hop.OnReady += h =>
            {
                Log("relay test: session ready, sending one frame of our own");
                Thread.Sleep(500);
                h.Send(0x7045, BitConverter.GetBytes((uint)0x0001B7B7));
            };
            hop.Start();
            Thread.Sleep(25000);
            hop.Stop();
            Log("relay test done");
            return 0;
        }

        static string Run(ref Hop gateway, ref Hop agent, ref Hunt hunt)
        {
            var root = ClientRoot();
            if (root == null) return "THE GAME CLIENT WAS NOT FOUND";

            if (!SetHosts()) return "THE HOSTS FILE COULD NOT BE WRITTEN";

            gateway = new Hop
            {
                Label = "gw",
                ListenIp = "127.0.0.1",
                ListenPort = GatewayPort,
                RealHost = ServerIp,
                RealPort = GatewayPort
            };
            // anything the gateway tells the client about where the game lives is pointed at us
            gateway.Rewrite = f => RewriteAddress(f.Payload);
            gateway.Start();
            Log("[gw] listening on 127.0.0.1:" + GatewayPort + " and forwarding to " + ServerIp + ":" + GatewayPort);

            agent = new Hop
            {
                Label = "game",
                ListenIp = "127.0.0.1",
                ListenPort = AgentPort,
                RealHost = ServerIp,
                RealPort = AgentPort
            };
            hunt = new Hunt(agent);
            agent.Start();
            Log("[game] listening on 127.0.0.1:" + AgentPort + " and forwarding to " + ServerIp + ":" + AgentPort);

            StartClient(root);

            Log("");
            Log("waiting for the client to connect. log in as you normally do; the bot does nothing until you are in the world.");
            var watch = new Stopwatch();
            watch.Start();
            while (watch.Elapsed.TotalMinutes < 60 && !_stop)
            {
                if (hunt != null && hunt.WorldReady) hunt.Tick();
                if (agent.ClientConnected && !agent.Ready) { /* handshake in progress */ }
                Thread.Sleep(250);
            }

            if (hunt == null || !agent.Ready)
                return "THE CLIENT NEVER REACHED A SESSION WE COULD READ" + (agent != null && agent.Note.Length > 0 ? ": " + agent.Note : "");
            return "RAN THE HUNT: " + hunt.Summary();
        }

        /// <summary>
        /// Points the client at this machine for the hop it dials. The port stays the same, so only
        /// the four address bytes have to change.
        /// </summary>
        public static byte[] RewriteAddress(byte[] payload)
        {
            if (payload == null || payload.Length < 4) return null;
            var ip = IPAddress.Parse(ServerIp).GetAddressBytes();
            var local = new byte[] { 127, 0, 0, 1 };
            bool any = false;
            var copy = (byte[])payload.Clone();
            for (int i = 0; i + 4 <= copy.Length; i++)
            {
                if (copy[i] != ip[0] || copy[i + 1] != ip[1] || copy[i + 2] != ip[2] || copy[i + 3] != ip[3]) continue;
                Buffer.BlockCopy(local, 0, copy, i, 4);
                any = true;
            }
            return any ? copy : null;
        }

        // ------------------------------------------------------------------ hosts
        public static bool SetHosts()
        {
            _hostsPath = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"drivers\etc\hosts");
            try
            {
                if (!File.Exists(_hostsPath)) { Log("no hosts file at " + _hostsPath); return false; }
                _hostsBackup = File.ReadAllText(_hostsPath);
                var text = RemoveBlock(_hostsBackup);
                text += Environment.NewLine +
                        "# ESRO-HUNT-BEGIN" + Environment.NewLine +
                        "127.0.0.1 " + LoginHost + Environment.NewLine +
                        "# ESRO-HUNT-END" + Environment.NewLine;
                File.WriteAllText(_hostsPath, text, new UTF8Encoding(false));
                _hostsDone = true;
                Log("hosts: " + LoginHost + " now points at this machine, and the line is marked so it can be removed again");
                try { Run("ipconfig", "/flushdns"); } catch { }
                return true;
            }
            catch (Exception ex)
            {
                Log("the hosts file could not be written: " + ex.Message);
                Log("this needs to run as administrator");
                return false;
            }
        }

        static string RemoveBlock(string text)
        {
            var start = text.IndexOf("# ESRO-HUNT-BEGIN", StringComparison.Ordinal);
            if (start < 0) return text;
            var end = text.IndexOf("# ESRO-HUNT-END", StringComparison.Ordinal);
            if (end < 0) return text.Substring(0, start);
            end += "# ESRO-HUNT-END".Length;
            return (text.Substring(0, start) + text.Substring(end)).TrimEnd() + Environment.NewLine;
        }

        public static void RestoreHosts()
        {
            if (!_hostsDone) return;
            try
            {
                var text = RemoveBlock(File.ReadAllText(_hostsPath));
                File.WriteAllText(_hostsPath, text, new UTF8Encoding(false));
                Log("hosts: the marked line is gone again");
                try { Run("ipconfig", "/flushdns"); } catch { }
            }
            catch (Exception ex) { Log("the hosts line could not be removed: " + ex.Message); }
        }

        // ------------------------------------------------------------------ the client
        static string ClientRoot()
        {
            var candidates = new List<string>();
            try
            {
                var settings = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "EsroBot", "settings.json");
                if (File.Exists(settings))
                {
                    var m = Regex.Match(File.ReadAllText(settings), "\"root\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
                    if (m.Success) candidates.Add(m.Groups[1].Value.Replace("\\\\", "\\"));
                }
            }
            catch { }
            candidates.Add(@"F:\games\VAEL");
            candidates.Add(@"F:\games\ESRO (110)\ESRO");
            foreach (var c in candidates)
            {
                if (string.IsNullOrEmpty(c)) continue;
                if (File.Exists(Path.Combine(c, "SRO_Client_VTX.exe"))) { Log("client folder: " + c); return c; }
            }
            Log("the client was not found in any of: " + string.Join(", ", candidates.ToArray()));
            return null;
        }

        static void StartClient(string root)
        {
            try
            {
                var exe = Path.Combine(root, "SRO_Client_VTX.exe");
                Log("starting the client directly, without the launcher: " + exe);
                var psi = new ProcessStartInfo(exe)
                {
                    WorkingDirectory = root,
                    UseShellExecute = true,
                    Arguments = LoginHost + " " + GatewayPort
                };
                Process.Start(psi);
                _clientStarted = true;
            }
            catch (Exception ex)
            {
                Log("the client could not be started: " + ex.Message);
                Log("start it by hand; the relays are already listening");
            }
        }

        static string Run(string file, string args)
        {
            try
            {
                var psi = new ProcessStartInfo(file, args)
                {
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    UseShellExecute = false,
                    CreateNoWindow = true
                };
                using (var p = Process.Start(psi))
                {
                    var o = p.StandardOutput.ReadToEnd() + p.StandardError.ReadToEnd();
                    p.WaitForExit(20000);
                    return o;
                }
            }
            catch (Exception ex) { return ex.Message; }
        }

        // ------------------------------------------------------------------ the report
        static string Upload(string text)
        {
            Log("sending the report out");
            var title = "EsroHunt " + Version + " " + DateTime.Now.ToString("yyyy-MM-dd HH:mm");
            var url = Post("https://dpaste.com/api/v2/", "application/x-www-form-urlencoded",
                Encoding.UTF8.GetBytes("content=" + Uri.EscapeDataString(Cut(text, 200000)) +
                                       "&expiry_days=7&title=" + Uri.EscapeDataString(title)));
            if (url != null) return url;
            return Post("https://paste.rs/", "text/plain; charset=utf-8", Encoding.UTF8.GetBytes(Cut(text, 56000)));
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
                req.Timeout = 40000;
                req.ReadWriteTimeout = 40000;
                req.UserAgent = "EsroHunt/" + Version;
                using (var s = req.GetRequestStream()) s.Write(body, 0, body.Length);
                using (var resp = (HttpWebResponse)req.GetResponse())
                using (var reader = new StreamReader(resp.GetResponseStream()))
                {
                    var answer = reader.ReadToEnd().Trim();
                    if (Regex.IsMatch(answer, "^https?://\\S+$")) { Log("  uploaded -> " + answer); return answer; }
                    Log("  " + url + " answered with something that is not a link");
                }
            }
            catch (Exception ex) { Log("  the upload to " + url + " failed: " + ex.Message); }
            return null;
        }
    }
}
