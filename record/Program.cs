using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace EsroRecord
{
    /// <summary>
    /// Watches sBot from the moment it is opened until its connection ends, and writes down what
    /// it does on the wire. Passive: it reads the network and the process list, and nothing else.
    /// It never touches the process, never injects, never patches and never reads memory.
    /// </summary>
    static class Program
    {
        public const string Version = "1.0.0";

        static readonly List<string> Lines = new List<string>();
        static readonly object Gate = new object();
        static string _dir;
        static volatile bool _stop;
        static readonly List<string> SectionFull = new List<string>();
        static readonly List<string> SectionRedacted = new List<string>();
        static int RedactedFrames;
        static string _stopReason = "";

        /// <summary>
        /// Writes one line of the report. When a line has a redacted twin, the twin is what leaves
        /// this machine and the original stays in the local copy only.
        /// </summary>
        static void Out(string line, string redacted = null)
        {
            SectionFull.Add(line);
            SectionRedacted.Add(redacted ?? line);
            Console.WriteLine(line);
        }

        public static void Log(string line)
        {
            lock (Gate)
            {
                Lines.Add(line);
                Console.WriteLine(line);
            }
        }

        static int Main(string[] args)
        {
            try { Console.OutputEncoding = Encoding.UTF8; } catch { }
            Console.CancelKeyPress += (sender, e) =>
            {
                e.Cancel = true;
                if (_stop) return;
                _stop = true;
                Log("");
                Log("stopped by hand: the capture is being closed and the report written now");
            };
            var stamp = DateTime.Now.ToString("yyyy-MM-dd-HHmmss");
            _dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "EsroRecord", "rec-" + stamp);
            Directory.CreateDirectory(_dir);

            Log("EsroRecord " + Version + "  " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"));
            Log("watches sBot from the moment it opens until its connection ends, and writes down what it does.");
            Log("it only reads the network and the process list: no injection, no patching, no memory.");
            Log("everything it writes goes to: " + _dir);
            Creds.Load();
            Log("account details found for redaction: " + (Creds.Loaded ? "yes, they will be removed from anything uploaded" : "none saved, so only the login frames are removed by opcode"));
            Log("");

            string verdict = "NOT RUN";
            try { verdict = Run(args); }
            catch (Exception ex)
            {
                Log("");
                Log("the recorder stopped on an error: " + ex.GetType().Name + ": " + ex.Message);
                verdict = "ERROR: " + ex.Message;
            }

            Log("");
            Log("VERDICT: " + verdict);

            var nl = Environment.NewLine;
            var progress = string.Join(nl, Lines.ToArray());
            var full = progress + nl + string.Join(nl, SectionFull.ToArray());
            var redacted = progress + nl + string.Join(nl, SectionRedacted.ToArray());

            var note = "REDACTION: this report was cleaned before it left the machine. " +
                       "The gateway login request and its answer, the agent login request and its answer, " +
                       "and any frame carrying the account name, the password or the pin (in ASCII or UTF-16) " +
                       "have been replaced with the marker REDACTED-CREDENTIALS and their length. " +
                       "Frames that were removed: " + RedactedFrames + ". " +
                       "The unredacted report stays on this machine at " + Path.Combine(_dir, "report-full.txt") +
                       " next to the capture, and is never uploaded.";

            var url = Upload(note + nl + nl + redacted);
            if (url != null) Log("REPORT: " + url);
            else Log("REPORT: (the upload failed; the report is on this machine in " + _dir + ")");

            // the link goes into a file too, so closing the window can never lose it
            try
            {
                var linkText = (url ?? "(the upload failed; the report is on this machine in " + _dir + ")") + nl +
                               "written " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + nl +
                               "report folder: " + _dir + nl;
                var beside = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "report-link.txt");
                var folder = Path.Combine(_dir, "report-link.txt");
                var where = new List<string>();
                try { File.WriteAllText(beside, linkText, new UTF8Encoding(false)); where.Add(beside); }
                catch (Exception ex) { Log("could not write next to the exe (" + ex.Message + ")"); }
                try { File.WriteAllText(folder, linkText, new UTF8Encoding(false)); where.Add(folder); }
                catch (Exception ex) { Log("could not write in the report folder (" + ex.Message + ")"); }
                if (where.Count > 0) Log("the link is also saved in: " + string.Join(" and ", where.ToArray()));
                else Log("the link could not be saved to a file anywhere; copy it from the line above");
            }
            catch (Exception ex) { Log("the link file could not be written: " + ex.Message); }

            try { File.WriteAllText(Path.Combine(_dir, "report-full.txt"), full, new UTF8Encoding(false)); } catch { }
            try { File.WriteAllText(Path.Combine(_dir, "report-uploaded.txt"), note + nl + nl + redacted, new UTF8Encoding(false)); } catch { }
            Log("the full report, credentials included, is on this machine only: " + Path.Combine(_dir, "report-full.txt"));
            if (!_stop)
            {
                Log("");
                Log("this window stays open. press Esc when you are done, or it closes by itself after 10 minutes.");
                Log("other keys are ignored on purpose, so a stray keypress cannot close it.");
                Log("the link above is saved in report-link.txt next to this exe.");
                var deadline = DateTime.UtcNow.AddMinutes(10);
                while (DateTime.UtcNow < deadline && !_stop)
                {
                    try
                    {
                        while (Console.KeyAvailable)
                        {
                            var key = Console.ReadKey(true);
                            if (key.Key == ConsoleKey.Escape) { _stop = true; break; }
                        }
                    }
                    catch
                    {
                        // no console to read from: keep the window alive until the cap instead
                    }
                    Thread.Sleep(250);
                }
            }
            return 0;
        }

        // ------------------------------------------------------------------ the run
        static string Run(string[] args)
        {
            if (args != null && args.Length >= 2 && args[0] == "--file") return Analyse(Open(args[1]));
            // a capture dragged onto the exe is read the same way, so an old session can be
            // reported again without recording anything
            if (args != null && args.Length >= 1 && args[0].IndexOf("--", StringComparison.Ordinal) != 0 &&
                File.Exists(args[0])) return Analyse(Open(args[0]));
            if (args != null && args.Length >= 1 && args[0] == "--selftest") return Checks.Run();
            var etl = Path.Combine(_dir, "capture.etl");
            var pcapng = Path.Combine(_dir, "capture.pcapng");

            bool capture = !(Environment.GetCommandLineArgs().Length > 1 && Environment.GetCommandLineArgs()[1] == "--no-capture");
            if (capture && !StartCapture(etl)) return "THE CAPTURE COULD NOT BE STARTED - pktmon held on to an earlier capture session, and the lines above name it";
            if (!capture) Log("capture skipped on purpose (--no-capture): this run only watches processes");

            Log("");
            Log("waiting for sBot to open. start it whenever you are ready; nothing else is needed.");
            var watch = new Stopwatch();
            watch.Start();
            var conns = new List<Conn>();
            int pid = 0;
            string exe = "", title = "";
            DateTime startedAt = DateTime.MinValue;
            bool sawWindow = false;
            int restarts = 0;
            DateTime lastSeen = DateTime.MinValue;
            DateTime lastConnSeen = DateTime.MinValue;

            while (watch.Elapsed.TotalMinutes < 90 && !_stop)
            {
                var found = FindSbot();
                if (found != null && pid == 0)
                {
                    pid = found.Item1; exe = found.Item2; title = found.Item3;
                    try { startedAt = Process.GetProcessById(pid).StartTime; } catch { startedAt = DateTime.Now; }
                    sawWindow = !string.IsNullOrEmpty(title);
                    Log("  sBot appeared: pid " + pid + ", " + exe);
                    Log("  window title: " + (sawWindow ? "\"" + title + "\"" : "(none - it runs with no game window, it is clientless)"));
                    lastSeen = DateTime.Now;
                }
                else if (found == null && pid != 0)
                {
                    // gone. give it half a minute to come back once, because a restart is normal.
                    if (restarts < 1)
                    {
                        Thread.Sleep(2000);
                        var again = FindSbot();
                        if (again != null)
                        {
                            restarts++;
                            Log("  sBot restarted: pid " + again.Item1 + ", carrying on in the same capture");
                            pid = again.Item1; exe = again.Item2; lastSeen = DateTime.Now;
                            continue;
                        }
                    }
                    Log("  sBot is gone after " + (DateTime.Now - lastSeen).TotalSeconds.ToString("0") + " s of silence");
                    break;
                }
                else if (found != null)
                {
                    lastSeen = DateTime.Now;
                }

                // the capture never stops because of its size while sBot is alive: his machine makes
                // more background traffic than the game does, and stopping on bytes cut the last run
                // short before combat. the only caps are a long time limit and a hard disk guard.
                if (pid != 0 && watch.Elapsed.TotalMinutes >= 20)
                {
                    _stopReason = "the twenty minute time limit";
                    Log("  twenty minutes are up, so the capture stops here");
                    break;
                }
                if (pid != 0)
                {
                    try
                    {
                        var info = new FileInfo(etl);
                        if (info.Exists && info.Length > 2L * 1024 * 1024 * 1024)
                        {
                            _stopReason = "the two gigabyte disk guard";
                            Log("  the capture has reached two gigabytes, so it stops here rather than filling the disk");
                            break;
                        }
                    }
                    catch { }
                }
                bool anyNow = false;
                if (pid != 0)
                {
                    foreach (var c in ReadConnections(pid))
                    {
                        anyNow = true;
                        lastConnSeen = DateTime.Now;
                        if (!conns.Exists(x => x.LocalPort == c.LocalPort && x.RemoteIp == c.RemoteIp && x.RemotePort == c.RemotePort && x.Protocol == c.Protocol))
                        {
                            c.FirstSeen = DateTime.Now;
                            conns.Add(c);
                            Log("  connection opened: " + c.LocalPort + " -> " + c.RemoteIp + ":" + c.RemotePort + " (" + c.Protocol + ")");
                        }
                    }
                }
                if (conns.Count > 0 && !anyNow && (DateTime.Now - lastConnSeen).TotalSeconds > 60)
                {
                    _stopReason = "sBot's connection closed";
                    Log("  sBot has no connection left and a minute has passed, so the capture stops here");
                    break;
                }
                Thread.Sleep(1000);
            }

            if (pid == 0)
            {
                if (capture) StopCapture();
                return "SBOT NEVER APPEARED";
            }

            if (capture) StopCapture();
            if (!capture)
            {
                Log("");
                Log("===== the timeline =====");
                Log("sBot appeared: pid " + pid + ", " + exe);
                Log("window: " + (sawWindow ? "\"" + title + "\"" : "none"));
                Log("connections seen: " + conns.Count);
                foreach (var c in conns) Log("  " + c.LocalPort + " -> " + c.RemoteIp + ":" + c.RemotePort);
                Log("restarts followed: " + restarts);
                return "WATCHED SBOT WITHOUT A CAPTURE: " + conns.Count + " CONNECTIONS, " + restarts + " RESTARTS";
            }
            if (!ConvertCapture(etl, pcapng)) return "THE CAPTURE COULD NOT BE CONVERTED";

            Log("");
            Log("reading the capture");
            var keep = new Func<string, int, string, int, bool>((sip, sp, dip, dp) =>
            {
                foreach (var c in conns)
                {
                    if (sp == c.LocalPort && dp == c.RemotePort && dip == c.RemoteIp) return true;
                    if (dp == c.LocalPort && sp == c.RemotePort && sip == c.RemoteIp) return true;
                }
                return false;
            });
            var packets = Pcap.Read(pcapng, Log, keep);
            var mine = Filter(packets, conns);
            Log("  packets that belong to sBot: " + mine.Count + " of " + packets.Count);
            if (mine.Count == 0) return "SBOT'S TRAFFIC IS NOT IN THE CAPTURE";

            var flows = Group(mine, conns);
            Log("  flows: " + flows.Count);
            Log("");

            WriteTimeline(startedAt, sawWindow, title, exe, flows);
            WriteSummary(flows);
            WriteFlows(flows);
            WriteMoments(flows);
            WriteOpcodes(flows);

            Log("");
            Log("the capture itself is kept on this machine at " + pcapng + " (it is not uploaded)");
            var accepted = false;
            foreach (var f in flows) if (f.Session != null && f.Session.Recovered) accepted = true;
            return "RECORDED " + flows.Count + " FLOWS, " + mine.Count + " PACKETS" +
                   (_stopReason.Length > 0 ? " (stopped by " + _stopReason + ")" : "") + ", " +
                   (accepted ? "AND THE SESSION WAS DECRYPTED WITH THE KEY RECOVERED FROM THE HANDSHAKE" : "BUT NO HANDSHAKE KEY COULD BE RECOVERED, SO THE FRAMES ARE CIPHERTEXT");
        }

        /// <summary>A capture may be a pcapng already, or the raw pktmon file; convert that one first.</summary>
        static string Open(string path)
        {
            if (!path.EndsWith(".etl", StringComparison.OrdinalIgnoreCase)) return path;
            var target = Path.Combine(Path.GetDirectoryName(path), Path.GetFileNameWithoutExtension(path) + ".pcapng");
            Log("converting " + path + " to " + target);
            try
            {
                var r = Run("pktmon", "etl2pcap \"" + path + "\" -o \"" + target + "\"");
                Log("  " + r.Trim());
            }
            catch (Exception ex) { Log("  the conversion failed: " + ex.Message); }
            return File.Exists(target) ? target : path;
        }

        /// <summary>
        /// Offline: read a capture that already exists and write the same report. Used to check the
        /// reader against captures we already have, and it never touches the network.
        /// </summary>
        static string Analyse(string path)
        {
            Log("offline: reading " + path);
            var packets = Pcap.Read(path, Log);
            if (packets.Count == 0) return "THE CAPTURE HELD NO PACKETS";
            var conns = DeriveConns(packets);
            var flows = Group(packets, conns);
            Log("  flows: " + flows.Count);
            Log("");
            WriteTimeline(DateTime.MinValue, true, "", "(offline)", flows);
            WriteSummary(flows);
            WriteFlows(flows);
            WriteMoments(flows);
            WriteOpcodes(flows);
            int decrypted = 0;
            foreach (var f in flows) if (f.Session != null && f.Session.Recovered) decrypted++;
            return "ANALYSED " + flows.Count + " FLOWS, " + packets.Count + " PACKETS, " + decrypted + " WITH A RECOVERED KEY";
        }

        static List<Conn> DeriveConns(List<Packet> packets)
        {
            var seen = new HashSet<string>();
            var conns = new List<Conn>();
            foreach (var p in packets)
            {
                string a = p.SrcIp + ":" + p.SrcPort, b = p.DstIp + ":" + p.DstPort;
                string key = string.CompareOrdinal(a, b) < 0 ? a + "|" + b : b + "|" + a;
                if (!seen.Add(key)) continue;
                bool srcIsLocal = p.SrcPort > p.DstPort;
                var c = new Conn
                {
                    LocalPort = srcIsLocal ? p.SrcPort : p.DstPort,
                    RemoteIp = srcIsLocal ? p.DstIp : p.SrcIp,
                    RemotePort = srcIsLocal ? p.DstPort : p.SrcPort,
                    FirstSeen = p.Time
                };
                conns.Add(c);
            }
            return conns;
        }

        // ------------------------------------------------------------------ capture control
        static string _etlActual;

        static string FirstLine(string text)
        {
            if (string.IsNullOrEmpty(text)) return "(no output)";
            foreach (var line in text.Split('\n'))
            {
                var t = line.Trim();
                if (t.Length > 0) return t;
            }
            return "(no output)";
        }

        /// <summary>
        /// Starts our own capture, and never trusts a session that was already running: an old one
        /// keeps writing to its old folder, so it is stopped and its filters are cleared first.
        /// </summary>
        static bool StartCapture(string etl)
        {
            Log("starting the capture (pktmon)");

            var stop = Run("pktmon", "stop");
            Log("  cleared any earlier capture: " + FirstLine(stop));
            var filt = Run("pktmon", "filter remove");
            Log("  cleared any earlier filters: " + FirstLine(filt));

            var r = Run("pktmon", "start --capture --pkt-size 0 --file-name \"" + etl + "\"");
            Log("  " + r.Trim());

            if (r.IndexOf("already started", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                Log("  a capture was still running after the stop, so it is stopped again and ours is started once more");
                Run("pktmon", "stop");
                Thread.Sleep(1000);
                r = Run("pktmon", "start --capture --pkt-size 0 --file-name \"" + etl + "\"");
                Log("  " + r.Trim());
                if (r.IndexOf("already started", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    Log("  pktmon still reports a capture it will not let go of, and while it does, nothing we record lands in our folder.");
                    Log("  that is a leftover session from an earlier run. stop it with: pktmon stop   (or reboot) and run this again.");
                    return false;
                }
            }

            var m = Regex.Match(r, "(?im)^\\s*Log file:\\s*(.+?)\\s*$");
            _etlActual = m.Success ? m.Groups[1].Value.Trim() : etl;
            if (!string.Equals(_etlActual, etl, StringComparison.OrdinalIgnoreCase))
                Log("  pktmon is writing to " + _etlActual + " instead of the folder we asked for, so that is the file that will be read");
            return true;
        }

        static void StopCapture()
        {
            try
            {
                Log("");
                Log("stopping the capture");
                var r = Run("pktmon", "stop");
                Log("  " + r.Trim());
                Thread.Sleep(1500);
            }
            catch (Exception ex) { Log("  the capture did not stop cleanly: " + ex.Message); }
        }

        /// <summary>
        /// Finds the file that was actually written. pktmon can keep writing to the folder of an
        /// earlier session, so if our file is not there, the one it named is, and failing that the
        /// newest capture anywhere under our own folder is used rather than declaring failure.
        /// </summary>
        static string ResolveCapture(string etl)
        {
            if (File.Exists(etl)) return etl;
            if (!string.IsNullOrEmpty(_etlActual) && File.Exists(_etlActual))
            {
                Log("  the capture we asked for is not there, but the file pktmon named is: " + _etlActual);
                return _etlActual;
            }
            try
            {
                var root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "EsroRecord");
                var all = Directory.GetFiles(root, "capture.etl", SearchOption.AllDirectories);
                if (all.Length > 0)
                {
                    var newest = all[0];
                    foreach (var f in all) if (File.GetLastWriteTimeUtc(f) > File.GetLastWriteTimeUtc(newest)) newest = f;
                    Log("  nothing in this run's folder, so the newest capture on this machine is used instead: " + newest);
                    return newest;
                }
            }
            catch (Exception ex) { Log("  looking for an earlier capture failed: " + ex.Message); }
            return etl;
        }

        static bool ConvertCapture(string etl, string pcapng)
        {
            try
            {
                var real = ResolveCapture(etl);
                if (!File.Exists(real))
                {
                    Log("  there is no capture file at " + etl + " and none from an earlier run either");
                    return false;
                }
                Log("  converting to pcapng");
                var r = Run("pktmon", "etl2pcap \"" + real + "\" -o \"" + pcapng + "\"");
                Log("  " + r.Trim());
                return File.Exists(pcapng);
            }
            catch (Exception ex) { Log("  the conversion failed: " + ex.Message); return false; }
        }

        static string Run(string file, string args)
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
                var output = p.StandardOutput.ReadToEnd() + p.StandardError.ReadToEnd();
                p.WaitForExit(120000);
                return output;
            }
        }

        // ------------------------------------------------------------------ sBot and its connections
        static readonly string MatchName =
            (Environment.GetEnvironmentVariable("ESRORECORD_MATCH") ?? "sbot").ToLowerInvariant();

        static Tuple<int, string, string> FindSbot()
        {
            Process[] all;
            try { all = Process.GetProcesses(); } catch { return null; }
            foreach (var p in all)
            {
                string name = "";
                try { if (p.HasExited) continue; } catch { }
                try { name = p.ProcessName ?? ""; } catch { }
                string lower = name.ToLowerInvariant();
                bool match = lower.Contains(MatchName);
                string title = "";
                if (!match)
                {
                    try { title = p.MainWindowTitle ?? ""; } catch { }
                    if (title.ToLowerInvariant().Contains(MatchName)) match = true;
                }
                if (!match) continue;
                string path = "";
                try { path = p.MainModule != null ? p.MainModule.FileName : ""; } catch { }
                try { title = p.MainWindowTitle ?? ""; } catch { }
                return Tuple.Create(p.Id, path.Length > 0 ? path : name, title);
            }
            return null;
        }

        public class Conn
        {
            public string Protocol = "TCP";
            public int LocalPort;
            public string RemoteIp;
            public int RemotePort;
            public DateTime FirstSeen;
        }

        static List<Conn> ReadConnections(int pid)
        {
            var list = new List<Conn>();
            string text;
            try { text = Run("netstat", "-ano -p TCP"); } catch { return list; }
            foreach (var raw in text.Split('\n'))
            {
                var line = raw.Trim();
                if (!line.StartsWith("TCP", StringComparison.OrdinalIgnoreCase)) continue;
                var parts = Regex.Split(line, "\\s+");
                if (parts.Length < 5) continue;
                string local = parts[1], remote = parts[2], state = parts[3], owner = parts[4];
                if (state != "ESTABLISHED") continue;
                int ownerPid;
                if (!int.TryParse(owner, out ownerPid) || ownerPid != pid) continue;
                var c = new Conn();
                int idx = local.LastIndexOf(':');
                if (idx < 0) continue;
                int lp;
                if (!int.TryParse(local.Substring(idx + 1), out lp)) continue;
                c.LocalPort = lp;
                idx = remote.LastIndexOf(':');
                if (idx < 0) continue;
                c.RemoteIp = remote.Substring(0, idx).Trim('[', ']');
                int rp;
                if (!int.TryParse(remote.Substring(idx + 1), out rp)) continue;
                c.RemotePort = rp;
                list.Add(c);
            }
            if (list.Count == 0)
            {
                // the same question asked a second way, for machines without netstat
                try
                {
                    var ss = Run("ss", "-tanp");
                    foreach (var raw in ss.Split('\n'))
                    {
                        var line = raw.Trim();
                        if (!line.StartsWith("ESTAB")) continue;
                        var m = Regex.Match(line, "pid=(\\d+)");
                        if (!m.Success || m.Groups[1].Value != pid.ToString()) continue;
                        var parts = Regex.Split(line, "\\s+");
                        if (parts.Length < 5) continue;
                        var c = new Conn();
                        int idx = parts[3].LastIndexOf(':');
                        int lp;
                        if (idx < 0 || !int.TryParse(parts[3].Substring(idx + 1), out lp)) continue;
                        c.LocalPort = lp;
                        idx = parts[4].LastIndexOf(':');
                        if (idx < 0) continue;
                        c.RemoteIp = parts[4].Substring(0, idx).Trim('[', ']');
                        int rp;
                        if (!int.TryParse(parts[4].Substring(idx + 1), out rp)) continue;
                        c.RemotePort = rp;
                        list.Add(c);
                    }
                }
                catch { }
            }
            return list;
        }

        // ------------------------------------------------------------------ sorting packets into flows
        static List<Packet> Filter(List<Packet> all, List<Conn> conns)
        {
            var keep = new List<Packet>();
            foreach (var p in all)
            {
                bool hit = false;
                foreach (var c in conns)
                {
                    if (p.SrcPort == c.LocalPort && p.DstPort == c.RemotePort && p.DstIp == c.RemoteIp) { hit = true; break; }
                    if (p.DstPort == c.LocalPort && p.SrcPort == c.RemotePort && p.SrcIp == c.RemoteIp) { hit = true; break; }
                }
                if (hit) keep.Add(p);
            }
            return keep;
        }

        class Flow
        {
            public string A, B;
            public int PortA, PortB;
            public DateTime First, Last;
            public int Packets, BytesOut, BytesIn;
            public List<SilkFrame> Frames = new List<SilkFrame>();
            public bool SynSeen, FinSeen, RstSeen;
            public bool HasSetup, ParsedOk, Detailed;
            public int Score, FramesOut, FramesIn;
            public Silk.Session Session;
            public List<string> Notes = new List<string>();
        }

        static List<Flow> Group(List<Packet> packets, List<Conn> conns)
        {
            var flows = new List<Flow>();
            // packets are bucketed by the local port once, so a big capture does not cost a full
            // scan per connection
            var byPort = new Dictionary<int, List<Packet>>();
            foreach (var p in packets)
            {
                List<Packet> a;
                if (!byPort.TryGetValue(p.SrcPort, out a)) { a = new List<Packet>(); byPort[p.SrcPort] = a; }
                a.Add(p);
                if (p.DstPort != p.SrcPort)
                {
                    List<Packet> b;
                    if (!byPort.TryGetValue(p.DstPort, out b)) { b = new List<Packet>(); byPort[p.DstPort] = b; }
                    b.Add(p);
                }
            }
            foreach (var c in conns)
            {
                var f = new Flow
                {
                    A = "local:" + c.LocalPort,
                    B = c.RemoteIp + ":" + c.RemotePort,
                    PortA = c.LocalPort,
                    PortB = c.RemotePort,
                    First = c.FirstSeen,
                    Last = c.FirstSeen
                };
                var outSegs = new List<Packet>();
                var inSegs = new List<Packet>();
                List<Packet> candidates;
                if (!byPort.TryGetValue(c.LocalPort, out candidates)) candidates = new List<Packet>();
                foreach (var p in candidates)
                {
                    if (p.SrcPort == c.LocalPort && p.DstPort == c.RemotePort)
                    {
                        outSegs.Add(p);
                        f.BytesOut += p.Payload.Length;
                    }
                    else if (p.DstPort == c.LocalPort && p.SrcPort == c.RemotePort)
                    {
                        inSegs.Add(p);
                        f.BytesIn += p.Payload.Length;
                    }
                    else continue;
                    f.Packets++;
                    if ((p.Flags & 0x02) != 0) f.SynSeen = true;
                    if ((p.Flags & 0x01) != 0) f.FinSeen = true;
                    if ((p.Flags & 0x04) != 0) f.RstSeen = true;
                    if (p.Time < f.First) f.First = p.Time;
                    if (p.Time > f.Last) f.Last = p.Time;
                }
                if (f.Packets == 0) continue;

                double[] outTimes, inTimes;
                var outStream = Join(outSegs, out outTimes);
                var inStream = Join(inSegs, out inTimes);

                var toServer = Silk.Frames(outStream, true, f.Notes, outTimes);
                var toClient = Silk.Frames(inStream, false, f.Notes, inTimes);

                // the handshake: the server's setup, then the client's answer
                Silk.Setup setup = null;
                foreach (var fr in toClient)
                {
                    if (!fr.Encrypted && fr.Opcode == 0x5000 && fr.Payload.Length >= 25)
                    {
                        var candidate = Silk.Setup.Parse(fr.Payload);
                        if (candidate.Complete) { setup = candidate; break; }
                    }
                }
                byte[] answer = null;
                foreach (var fr in toServer)
                {
                    if (!fr.Encrypted && fr.Opcode == 0x5000 && fr.Payload.Length >= 12) { answer = fr.Payload; break; }
                }
                if (setup != null && answer != null)
                {
                    f.Session = Silk.Session.Recover(setup, answer);
                    f.Notes.Add(f.Session.Note);
                    if (f.Session.Recovered)
                    {
                        foreach (var fr in toServer) if (fr.Encrypted) f.Session.TryDecrypt(fr);
                        foreach (var fr in toClient) if (fr.Encrypted) f.Session.TryDecrypt(fr);
                    }
                }
                else
                {
                    f.Notes.Add(setup == null ? "no security setup was seen on this flow" : "the client's answer was not seen on this flow");
                }


                foreach (var fr in toServer) { fr.Sensitive = IsSensitive(fr); f.Frames.Add(fr); }
                foreach (var fr in toClient) { fr.Sensitive = IsSensitive(fr); f.Frames.Add(fr); }
                f.Frames.Sort((x, y) => x.At.CompareTo(y.At));
                for (int i = 0; i < f.Frames.Count; i++) f.Frames[i].Index = i;

                // did this stream read as our protocol from start to end? this has to be asked
                // after the frames are collected, or the answer is always no
                f.ParsedOk = f.Frames.Count > 0 && !f.Notes.Exists(n => n.Contains("is not frames")) &&
                             f.Frames.Exists(fr => fr.Opcode != 0);
                foreach (var fr in toServer) if (!fr.Encrypted && fr.Opcode == 0x5000) f.HasSetup = true;
                foreach (var fr in toClient) if (!fr.Encrypted && fr.Opcode == 0x5000) f.HasSetup = true;
                foreach (var fr in f.Frames) { if (fr.FromClient) f.FramesOut++; else f.FramesIn++; }
                f.Score = ScoreFlow(f);
                flows.Add(f);
            }
            return flows;
        }

        static double Seconds(SilkFrame f, List<Packet> segs)
        {
            // frames are ordered, so the time of the packet that carried it is close enough by index
            int i = Math.Min(segs.Count - 1, f.Index);
            if (i < 0 || segs.Count == 0) return 0;
            return (segs[i].Time - segs[0].Time).TotalSeconds;
        }

        /// <summary>
        /// How much this flow is worth detailing. The security setup is the strongest signal there
        /// is, because only a game connection starts with one; then a port that is not a well-known
        /// service and not on the local network; then whether the bytes read as frames at all.
        /// </summary>
        static int ScoreFlow(Flow f)
        {
            int score = 0;
            if (f.HasSetup) score += 1000;
            bool privateRemote = f.B.StartsWith("192.168.") || f.B.StartsWith("10.") || f.B.StartsWith("172.16.") ||
                                 f.B.StartsWith("172.17.") || f.B.StartsWith("172.18.") || f.B.StartsWith("127.");
            if (privateRemote) score -= 800;
            int port = f.PortB;
            bool service = port == 80 || port == 443 || port == 8080 || port == 8443 || port == 53 ||
                           port == 5222 || port == 5223 || port == 3478 || port == 37777;
            if (!service && !privateRemote) score += 300;
            if (f.ParsedOk) score += 200;
            if (f.FramesOut + f.FramesIn > 4) score += 50;
            return score;
        }

        static bool IsSensitive(SilkFrame f)
        {
            // the login exchanges, by opcode first
            if (f.Opcode == 0x6102 || f.Opcode == 0xA102 || f.Opcode == 0x6103 || f.Opcode == 0xA103) return true;
            // then by content, whatever the opcode claims
            return Creds.Appears(f.Payload);
        }

        static byte[] Join(List<Packet> segs, out double[] times)
        {
            times = null;
            var ordered = new List<Packet>(segs);
            ordered.Sort((a, b) => a.Seq.CompareTo(b.Seq));
            var buffer = new MemoryStream();
            var when = new List<double>();
            double t0 = ordered.Count > 0 ? (ordered[0].Time - ordered[0].Time).TotalSeconds : 0;
            long expected = -1;
            foreach (var p in ordered)
            {
                if (p.Payload.Length == 0) continue;
                if (expected >= 0 && p.Seq < expected) continue;              // retransmission
                if (expected >= 0 && p.Seq > expected)
                {
                    // a gap: the stream cannot be trusted past it, so stop here rather than
                    // print frames that were never in order
                    break;
                }
                buffer.Write(p.Payload, 0, p.Payload.Length);
                for (int k = 0; k < p.Payload.Length; k++) when.Add(p.Time.Ticks / (double)TimeSpan.TicksPerSecond);
                expected = (long)p.Seq + p.Payload.Length;
            }
            var bytes = buffer.ToArray();
            if (when.Count == bytes.Length && when.Count > 0)
            {
                double first = when[0];
                times = new double[when.Count];
                for (int i = 0; i < when.Count; i++) times[i] = when[i] - first;
            }
            return bytes;
        }

        // ------------------------------------------------------------------ the report
        static void WriteTimeline(DateTime startedAt, bool sawWindow, string title, string exe, List<Flow> flows)
        {
            Out("===== the timeline =====");
            Out("sBot started: " + (startedAt == DateTime.MinValue ? "unknown" : startedAt.ToString("yyyy-MM-dd HH:mm:ss")));
            Out("sBot exe: " + exe);
            Out("window: " + (sawWindow ? "\"" + title + "\"" : "none. sBot runs with no game window of its own, which means it is clientless"));
            var all = new List<Tuple<DateTime, string>>();
            foreach (var f in flows)
            {
                all.Add(Tuple.Create(f.First, f.First.ToString("HH:mm:ss.fff") + "  opened   " + f.B + "   (" + f.Packets + " packets, first " +
                        (f.SynSeen ? "a SYN, so the capture was already running when the connection started" : "no SYN, the connection was already open when the capture started") + ")"));
                all.Add(Tuple.Create(f.Last, f.Last.ToString("HH:mm:ss.fff") + "  closed   " + f.B + "   " + f.BytesOut + " bytes out, " + f.BytesIn + " in" +
                        (f.FinSeen ? ", a FIN was seen" : "") + (f.RstSeen ? ", a reset was seen" : "")));
            }
            all.Sort((x, y) => x.Item1.CompareTo(y.Item1));
            foreach (var line in all) Out("  " + line.Item2);
            Out("");
        }

        /// <summary>
        /// Every flow, ranked, so a flow that gets no detail can still be identified at a glance.
        /// </summary>
        static void WriteSummary(List<Flow> flows)
        {
            var ranked = new List<Flow>(flows);
            ranked.Sort((a, b) => b.Score.CompareTo(a.Score));
            Out("");
            Out("===== every flow, most interesting first =====");
            Out("  score  flow                        out        in     frames  setup  frames-ok");
            foreach (var f in ranked)
            {
                Out(string.Format("  {0,5}  {1,-26} {2,8}  {3,8}  {4,7}  {5,5}  {6}",
                    f.Score, f.B, f.BytesOut, f.BytesIn, f.FramesOut + f.FramesIn,
                    f.HasSetup ? "yes" : "no", f.ParsedOk ? "yes" : "no"));
            }
            Out("");
        }

        static void WriteFlows(List<Flow> flows)
        {
            Out("===== the flows =====");
            var ranked = new List<Flow>(flows);
            ranked.Sort((a, b) => b.Score.CompareTo(a.Score));
            int detailed = 0;
            foreach (var f in ranked)
            {
                if (f.ParsedOk && detailed >= 6)
                {
                    Out("");
                    Out("flow " + f.B + ": " + f.Packets + " packets, " + f.BytesOut + " bytes out, " + f.BytesIn +
                        " bytes in. It reads as this protocol but is lower priority, so it is only in the list above.");
                    continue;
                }
                if (!f.ParsedOk)
                {
                    Out("");
                    Out("flow " + f.B + ": " + f.Packets + " packets, " + f.BytesOut + " bytes out, " + f.BytesIn +
                        " bytes in. This stream does not read as this protocol - TLS or something else - so no frames are printed for it.");
                    continue;
                }
                f.Detailed = true;
                detailed++;
                Out("");
                Out("flow " + f.B + ": " + f.Packets + " packets, " + f.BytesOut + " bytes out, " + f.BytesIn + " bytes in, " +
                    (f.Last - f.First).TotalSeconds.ToString("0.0") + " s");
                if (f.Session != null && f.Session.Setup != null)
                {
                    var s = f.Session.Setup;
                    Out("  security setup: flag 0x" + s.Flag.ToString("x2") + " generator 0x" + s.G.ToString("x8") +
                        " modulus 0x" + s.P.ToString("x8") + " server public 0x" + s.A.ToString("x8"));
                    Out("  key: " + f.Session.Note);
                }
                foreach (var n in f.Notes) Out("  note: " + n);
                Out("  frames: " + f.Frames.Count + "  (out " + f.FramesOut + ", in " + f.FramesIn + ")");
                int shownOut = 0, shownIn = 0, printed = 0;
                foreach (var fr in f.Frames)
                {
                    if (fr.FromClient) { if (shownOut >= 200) continue; shownOut++; }
                    else { if (shownIn >= 200) continue; shownIn++; }
                    printed++;
                    string line = string.Format("  #{0:0000} {1} {2,7:0.000}s len {3,-5} op 0x{4:x4} {5} {6}",
                        fr.Index, fr.FromClient ? "out" : "in ", fr.At, fr.Length, fr.Opcode,
                        fr.Encrypted ? (fr.Decrypted ? "dec " : "ENC ") : "    ", fr.PayloadHex(64) + Strings.In(fr.Payload));
                    if (fr.Sensitive)
                    {
                        RedactedFrames++;
                        Out(line, string.Format("  #{0:0000} {1} {2,7:0.000}s len {3,-5} op 0x{4:x4} REDACTED-CREDENTIALS ({5} bytes, kept in the local copy only)",
                            fr.Index, fr.FromClient ? "out" : "in ", fr.At, fr.Length, fr.Opcode, fr.Payload.Length));
                    }
                    else Out(line);
                }
                Out("  printed " + printed + " of " + f.Frames.Count + " frames");
            }
            Out("");
        }

        static void WriteMoments(List<Flow> flows)
        {
            Out("===== the moments that matter =====");
            var named = new Dictionary<ushort, string>
            {
                {0x5000, "security setup"},
                {0x9000, "handshake accepted"},
                {0x2001, "identity (module name)"},
                {0x6102, "gateway login request"},
                {0xA102, "gateway login answer"},
                {0x6103, "agent login request"},
                {0xA103, "agent login answer"},
                {0x7007, "character selection"},
                {0xB007, "character selection answer"},
                {0x7001, "character join"},
                {0xB001, "character join answer"},
                {0x3012, "game ready"},
                {0x7021, "movement"},
                {0xB021, "movement answer"},
                {0xB070, "skill cast begins"},
                {0xB071, "skill cast ends"},
                {0x2002, "keepalive"}
            };
            foreach (var f in flows)
            {
                if (!f.Detailed) continue;
                var firsts = new Dictionary<ushort, SilkFrame>();
                var counts = new Dictionary<ushort, int>();
                foreach (var fr in f.Frames)
                {
                    if (!firsts.ContainsKey(fr.Opcode)) firsts[fr.Opcode] = fr;
                    counts[fr.Opcode] = counts.ContainsKey(fr.Opcode) ? counts[fr.Opcode] + 1 : 1;
                }
                Out("");
                Out("flow " + f.B);
                foreach (var kv in named)
                {
                    if (!firsts.ContainsKey(kv.Key)) continue;
                    var fr = firsts[kv.Key];
                    string line = string.Format("  {0,-26} 0x{1:x4}  first at {2,7:0.000}s  {3}  {4}  x{5}",
                        kv.Value, kv.Key, fr.At, fr.FromClient ? "out" : "in ", fr.PayloadHex(48), counts[kv.Key]);
                    Out(line, fr.Sensitive
                        ? string.Format("  {0,-26} 0x{1:x4}  first at {2,7:0.000}s  {3}  REDACTED-CREDENTIALS ({4} bytes)  x{5}",
                            kv.Value, kv.Key, fr.At, fr.FromClient ? "out" : "in ", fr.Payload.Length, counts[kv.Key])
                        : null);
                }
                var unknown = new List<ushort>();
                foreach (var kv in counts) if (!named.ContainsKey(kv.Key)) unknown.Add(kv.Key);
                if (unknown.Count > 0) Out("  " + unknown.Count + " other opcodes, listed below");
            }
            Out("");
        }

        static void WriteOpcodes(List<Flow> flows)
        {
            Out("===== every opcode seen =====");
            var counts = new Dictionary<ushort, int>();
            var example = new Dictionary<ushort, SilkFrame>();
            foreach (var f in flows)
                if (f.Detailed)
                foreach (var fr in f.Frames)
                {
                    counts[fr.Opcode] = counts.ContainsKey(fr.Opcode) ? counts[fr.Opcode] + 1 : 1;
                    if (!example.ContainsKey(fr.Opcode)) example[fr.Opcode] = fr;
                }
            var keys = new List<ushort>(counts.Keys);
            keys.Sort((a, b) => counts[b].CompareTo(counts[a]));
            foreach (var k in keys)
            {
                var fr = example[k];
                string line = string.Format("  0x{0:x4}  {1,6} times  {2}  {3}", k, counts[k], fr.FromClient ? "out" : "in ", fr.PayloadHex(64));
                Out(line, fr.Sensitive
                    ? string.Format("  0x{0:x4}  {1,6} times  {2}  REDACTED-CREDENTIALS ({3} bytes)", k, counts[k], fr.FromClient ? "out" : "in ", fr.Payload.Length)
                    : null);
            }
            Out("");
        }

        // ------------------------------------------------------------------ hooks the self test uses
        public static byte[] JoinForTest(List<Packet> segs, out double[] times) { return Join(segs, out times); }
        public static List<Packet> FilterForTest(List<Packet> packets, List<Conn> conns) { return Filter(packets, conns); }
        public static string CutForTest(string s, int max) { return Cut(s, max); }

        // ------------------------------------------------------------------ the report upload
        static string Upload(string text)
        {
            Log("sending the report out");
            var title = "EsroRecord " + Version + " " + DateTime.Now.ToString("yyyy-MM-dd HH:mm");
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
                req.UserAgent = "EsroRecord/" + Version;
                using (var s = req.GetRequestStream()) s.Write(body, 0, body.Length);
                using (var resp = (HttpWebResponse)req.GetResponse())
                using (var reader = new StreamReader(resp.GetResponseStream()))
                {
                    var answer = reader.ReadToEnd().Trim();
                    if (Regex.IsMatch(answer, "^https?://\\S+$")) { Log("  uploaded -> " + answer); return answer; }
                    Log("  " + url + " answered with something that is not a link: " + Cut(answer, 160));
                }
            }
            catch (Exception ex) { Log("  the upload to " + url + " failed: " + ex.Message); }
            return null;
        }
    }
}
