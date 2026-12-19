using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using Microsoft.Win32;

namespace EsroCfgFind
{
    // EsroCfgFind - look for the config key names the client's own loader uses, and for the
    // values behind them.
    //
    // The client's pk2 key is not a plain string, so the archive route is closed. What the
    // client does contain, next to its "*.pk2" reference, is a list of config key names:
    // GatewayServer, AgentServer, DownloadServer, Replacer.exe, SMCReplacer.exe, TempPath.
    // Those are looked up by the same loader. This searches for the names everywhere the
    // client could read them from - files and the registry - and dumps whatever sits beside
    // them. It only reads. It writes one report file next to itself.
    static class CfgFind
    {
        static readonly List<string> report = new List<string>();
        static void W(string line) { Console.WriteLine(line); report.Add(line); }

        static readonly string[] Names = new string[]
        {
            "GatewayServer", "AgentServer", "DownloadServer", "Replacer.exe", "SMCReplacer.exe", "TempPath"
        };

        static int Main(string[] args)
        {
            try { Console.OutputEncoding = new UTF8Encoding(false); } catch { }
            string folder = null;
            for (int i = 0; i < args.Length; i++)
            {
                if (args[i] == "-folder" && i + 1 < args.Length) folder = args[++i];
            }
            if (folder == null)
            {
                folder = Path.GetDirectoryName(System.Reflection.Assembly.GetExecutingAssembly().Location);
                if (string.IsNullOrEmpty(folder)) folder = Directory.GetCurrentDirectory();
            }
            W("EsroCfgFind 1.0");
            W("folder: " + folder);
            W("looking for the config key names the client's loader uses, and for what sits beside them");
            W("");

            ScanFiles(folder);
            ScanRegistry();
            DumpSilkcfg(folder);
            ScanAddresses(folder);

            return Finish(folder);
        }

        // ---- 1. the names in every file ------------------------------------------------
        static void ScanFiles(string folder)
        {
            W("--- 1. the names in the files of this folder");
            string[] files;
            try { files = Directory.GetFiles(folder, "*", SearchOption.AllDirectories); }
            catch (Exception e) { W("   the folder could not be listed: " + e.Message); return; }
            Array.Sort(files, StringComparer.OrdinalIgnoreCase);
            int scanned = 0, skippedBig = 0, skippedArchive = 0;
            var big = new List<string>();
            var archives = new List<string>();
            foreach (var path in files)
            {
                string name = Path.GetFileName(path).ToLowerInvariant();
                // never read our own reports back: a previous run's output is not evidence
                if (name.StartsWith("esro") && name.EndsWith("-report.txt")) continue;
                if (name.EndsWith(".pk2")) { skippedArchive++; archives.Add(Path.GetFileName(path) + " (" + new FileInfo(path).Length + " bytes)"); continue; }
                long size = 0;
                try { size = new FileInfo(path).Length; } catch { continue; }
                if (size > 64L * 1024 * 1024) { skippedBig++; big.Add(Path.GetFileName(path) + " (" + size + " bytes)"); continue; }
                byte[] data;
                try { data = File.ReadAllBytes(path); } catch { continue; }
                scanned++;
                string shown = path.Length > folder.Length ? path.Substring(folder.Length).TrimStart('\\', '/') : Path.GetFileName(path);
                var hits = new List<string>();
                foreach (var nm in Names)
                {
                    int count = 0;
                    foreach (var enc in new[] { Encoding.ASCII, Encoding.Unicode })
                    {
                        var needle = enc.GetBytes(nm);
                        int from = 0;
                        while (count < 4)
                        {
                            int at = IndexOf(data, needle, from);
                            if (at < 0) break;
                            hits.Add("   " + shown + "  \"" + nm + "\" (" + (enc == Encoding.ASCII ? "ascii" : "utf-16") + ") at " + at +
                                Environment.NewLine + "      text around it: " + Text(data, Math.Max(0, at - 120), Math.Min(data.Length, at + 160)) +
                                Environment.NewLine + "      bytes: " + Hex(data, Math.Max(0, at - 24), 96));
                            count++; from = at + needle.Length;
                        }
                    }
                }
                if (hits.Count > 0) { W("   " + shown + " (" + size + " bytes)"); foreach (var h in hits) W(h); }
            }
            W("   files read: " + scanned + "; archives skipped: " + skippedArchive + "; files too large to read: " + skippedBig);
            if (archives.Count > 0) W("   archives skipped: " + string.Join(", ", archives.ToArray()));
            if (big.Count > 0) W("   too large: " + string.Join(", ", big.ToArray()));
            W("");
        }

        // ---- 2. the names, and the Joymax keys, in the registry ------------------------
        static void ScanRegistry()
        {
            W("--- 2. the registry");
            foreach (var root in new[] { RegistryHive.LocalMachine, RegistryHive.CurrentUser })
            {
                RegistryKey baseKey;
                try { baseKey = RegistryKey.OpenBaseKey(root, RegistryView.Registry64); }
                catch (Exception e) { W("   " + root + ": could not be opened: " + e.Message); continue; }
                W("   " + root + ":");
                Walk(baseKey, "", 0);
                try { baseKey.Close(); } catch { }
            }
            W("");
        }

        static int keyBudget = 40000;

        static void Walk(RegistryKey key, string path, int depth)
        {
            if (depth > 6 || keyBudget <= 0) return;
            keyBudget--;
            string[] subKeys = new string[0];
            try { subKeys = key.GetSubKeyNames(); } catch { }
            foreach (var sub in subKeys)
            {
                if (subKeys.Length > 0 && depth == 0)
                {
                    // only the branches anything could plausibly live in
                    string low = sub.ToLowerInvariant();
                    if (!(low.Contains("joymax") || low.Contains("silkroad") || low.Contains("esro") || low == "software" || low == "wow6432node")) continue;
                }
                RegistryKey child = null;
                try { child = key.OpenSubKey(sub); } catch { }
                if (child == null) continue;
                Walk(child, path + "\\" + sub, depth + 1);
                try { child.Close(); } catch { }
            }
            bool interesting = false;
            string lower = path.ToLowerInvariant();
            if (lower.Contains("joymax") || lower.Contains("silkroad") || lower.Contains("esro")) interesting = true;
            string[] names = new string[0];
            try { names = key.GetValueNames(); } catch { }
            foreach (var vn in names)
            {
                object val = null;
                try { val = key.GetValue(vn); } catch { }
                string text = AsText(val);
                bool nameHit = false;
                foreach (var nm in Names) if (vn.IndexOf(nm, StringComparison.OrdinalIgnoreCase) >= 0) nameHit = true;
                bool dataHit = false;
                foreach (var nm in Names) if (text.IndexOf(nm, StringComparison.OrdinalIgnoreCase) >= 0) dataHit = true;
                if (!interesting && !nameHit && !dataHit) continue;
                string shown = text.Length > 600 ? text.Substring(0, 600) + " ..." : text;
                W("      " + (path.Length == 0 ? "(root)" : path) + "  [" + vn + "] = " + shown);
            }
        }

        static string AsText(object val)
        {
            if (val == null) return "(null)";
            var bytes = val as byte[];
            if (bytes != null)
            {
                var sb = new StringBuilder();
                sb.Append("byte[" + bytes.Length + "] ");
                sb.Append(Hex(bytes, 0, Math.Min(bytes.Length, 256)));
                var ascii = new StringBuilder();
                foreach (var b in bytes) ascii.Append(b >= 32 && b < 127 ? (char)b : ' ');
                sb.Append("   as text: " + Regex.Replace(ascii.ToString(), " {2,}", " ").Trim());
                return sb.ToString();
            }
            var arr = val as string[];
            if (arr != null) return string.Join(" | ", arr);
            return val.ToString();
        }

        // ---- 3. silkcfg.dat -----------------------------------------------------------
        static void DumpSilkcfg(string folder)
        {
            W("--- 3. silkcfg.dat");
            string path = Path.Combine(folder, "silkcfg.dat");
            if (!File.Exists(path)) { W("   not present"); W(""); return; }
            byte[] data;
            try { data = File.ReadAllBytes(path); }
            catch (Exception e) { W("   could not be read: " + e.Message); W(""); return; }
            W("   " + data.Length + " bytes");
            W("   text: " + Text(data, 0, data.Length));
            W("   bytes: " + Hex(data, 0, data.Length));
            // the shapes a small name/value store takes: lines, null separated pairs, or
            // length prefixed strings
            var parts = new List<string>();
            var cur = new StringBuilder();
            foreach (var b in data)
            {
                if (b == 0 || b == 10 || b == 13 || b == '=' || b == ';') { if (cur.Length > 0) { parts.Add(cur.ToString()); cur.Length = 0; } }
                else if (b >= 32 && b < 127) cur.Append((char)b);
            }
            if (cur.Length > 0) parts.Add(cur.ToString());
            W("   as name/value pieces: " + string.Join(" | ", parts.ToArray()));
            bool anyName = false;
            foreach (var nm in Names) foreach (var p in parts) if (p.IndexOf(nm, StringComparison.OrdinalIgnoreCase) >= 0) anyName = true;
            W(anyName ? "   one of the config names is in there" : "   none of the config names is in there, and there is no address either");
            W("");
        }

        // ---- 4. any address sitting in a small text-ish file --------------------------
        static void ScanAddresses(string folder)
        {
            W("--- 4. addresses in the small config-shaped files");
            var exts = new[] { ".dat", ".ini", ".cfg", ".conf", ".txt", ".xml", ".json", ".properties", ".lua", ".yml", ".yaml" };
            string[] files;
            try { files = Directory.GetFiles(folder, "*", SearchOption.AllDirectories); }
            catch { W(""); return; }
            int found = 0;
            foreach (var path in files)
            {
                string ext = Path.GetExtension(path).ToLowerInvariant();
                if (Array.IndexOf(exts, ext) < 0) continue;
                string fname = Path.GetFileName(path).ToLowerInvariant();
                if (fname.StartsWith("esro") && fname.EndsWith("-report.txt")) continue;
                long size = 0;
                try { size = new FileInfo(path).Length; } catch { continue; }
                if (size > 4L * 1024 * 1024) continue;
                string text;
                try { text = File.ReadAllText(path); } catch { continue; }
                foreach (Match m in Regex.Matches(text, @"\b(\d{1,3}\.){3}\d{1,3}\b"))
                {
                    int at = Math.Max(0, m.Index - 60);
                    W("   " + Path.GetFileName(path) + ": " + m.Value + "   ... " + Regex.Replace(text.Substring(at, Math.Min(140, text.Length - at)), @"\s+", " "));
                    found++;
                    if (found > 40) { W("   (stopping after 40)"); W(""); return; }
                }
            }
            if (found == 0) W("   no address in any of them");
            W("");
            W("--- what a clean result means");
            W("   If the names appear only inside the client executables and nowhere else, then the client does not");
            W("   read those values from a file or from the registry on this machine: they come from its own encrypted");
            W("   archive or from the server itself, and the name search cannot reach them.");
            W("");
        }

        // ---- helpers ------------------------------------------------------------------
        static int IndexOf(byte[] hay, byte[] needle, int from)
        {
            if (needle.Length == 0 || hay.Length < needle.Length) return -1;
            for (int i = Math.Max(0, from); i + needle.Length <= hay.Length; i++)
            {
                if (hay[i] != needle[0]) continue;
                bool ok = true;
                for (int j = 1; j < needle.Length; j++) if (hay[i + j] != needle[j]) { ok = false; break; }
                if (ok) return i;
            }
            return -1;
        }

        static string Text(byte[] data, int from, int to)
        {
            if (to > data.Length) to = data.Length;
            var sb = new StringBuilder();
            for (int i = from; i < to; i++)
            {
                byte b = data[i];
                sb.Append(b >= 32 && b < 127 ? (char)b : (b == 0 ? ' ' : '.'));
            }
            return Regex.Replace(sb.ToString(), " {2,}", " ").Trim();
        }

        static string Hex(byte[] b, int off, int len)
        {
            var sb = new StringBuilder();
            if (off < 0) off = 0;
            if (off >= b.Length) return "";
            if (off + len > b.Length) len = b.Length - off;
            for (int i = 0; i < len; i++)
            {
                if (i > 0 && (i % 16) == 0) sb.Append(' ');
                sb.Append(b[off + i].ToString("x2"));
            }
            return sb.ToString();
        }

        static int Finish(string folder)
        {
            string outPath = Path.Combine(folder, "EsroCfgFind-report.txt");
            try
            {
                File.WriteAllText(outPath, string.Join(Environment.NewLine, report.ToArray()), new UTF8Encoding(false));
                Console.WriteLine("report: " + outPath);
            }
            catch (Exception e) { Console.WriteLine("could not write the report: " + e.Message); }
            try { Console.WriteLine("Press Enter to close."); Console.ReadLine(); } catch { }
            return 0;
        }
    }
}
