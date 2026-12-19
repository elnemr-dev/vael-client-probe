using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace EsroPk2
{
    // EsroKeyFind - find the key that opens this server's .pk2 archives, by testing strings
    // that already sit inside the client's own files against the archive's key-check bytes
    // and its first directory block.
    //
    // It reads files. It writes one report. It never touches the game process, the account
    // or the archives themselves.
    static class KeyFind
    {
        static readonly List<string> report = new List<string>();
        static void W(string line) { Console.WriteLine(line); report.Add(line); }

        // The files the key can plausibly sit in. Missing ones are simply skipped.
        static readonly string[] Candidates = new string[]
        {
            "SRO_Client_VTX.exe", "sro_client.exe", "Silkroad.exe", "MaxiGuard.dll",
            "d3dx9_43.dll", "d3dx9.dll", "srwb.dll", "Vortex.dll", "WebView2Loader.dll",
            "silkcfg.dat", "Silkroad.dat"
        };

        static int Main(string[] args)
        {
            try { Console.OutputEncoding = new UTF8Encoding(false); } catch { }
            if (Array.IndexOf(args, "-selftest") >= 0) return SelfTest();
            string folder = null;
            string key1 = null, key2 = null;
            for (int i = 0; i < args.Length; i++)
            {
                if (args[i] == "-folder" && i + 1 < args.Length) folder = args[++i];
                else if (args[i] == "-data" && i + 1 < args.Length) key1 = args[++i];
                else if (args[i] == "-media" && i + 1 < args.Length) key2 = args[++i];
            }
            if (folder == null) folder = Directory.GetCurrentDirectory();
            return Run(folder, key1, key2);
        }

        static int Run(string folder, string key1, string key2)
        {
            W("EsroKeyFind 2.0");
            W("folder: " + folder);
            W("");

            var archives = new List<string>();
            if (key1 != null) archives.Add(key1);
            else
            {
                string d = Path.Combine(folder, "Data.pk2");
                if (File.Exists(d)) archives.Add(d);
                string m = Path.Combine(folder, "Media.pk2");
                if (File.Exists(m)) archives.Add(m);
            }
            if (archives.Count == 0)
            {
                W("No Data.pk2 or Media.pk2 in that folder, so there is nothing to test a key against.");
                W("Put EsroKeyFind.exe in the game folder, or run: EsroKeyFind.exe -folder \"F:\\games\\ESRO (110)\\ESRO\"");
                return Finish(folder, null);
            }
            W("archives to test against:");
            foreach (var a in archives) W("   " + a);

            Pk2 probe;
            try { probe = new Pk2(archives[0]); }
            catch (Exception e) { W("could not open " + archives[0] + ": " + e.Message); return Finish(folder, null); }

            W("signature: " + probe.SignatureText());
            W("version raw: 0x" + probe.VersionRaw.ToString("x8") + ", encrypted flag: " + (probe.Encrypted ? "1" : "0"));
            W("key-check bytes: " + Hex(probe.Verify));
            W("");
            ScanRefs(folder);


            // 1. the obvious ones first, so a plain server answers immediately
            var obvious = new List<string> { "169841", "esro", "ESRO", "Esro", "silkroad", "Silkroad", "joymax", "JoyMax" };
            string winner = TryAll(probe, obvious, "the obvious keys");
            if (winner != null) return Found(folder, archives, winner, obvious.Count);

            // 2. strings from the client's own files
            var seen = new HashSet<string>(StringComparer.Ordinal);
            var list = new List<string>();
            int filesRead = 0;
            foreach (var name in Candidates)
            {
                string path = Path.Combine(folder, name);
                if (!File.Exists(path)) continue;
                filesRead++;
                int before = list.Count;
                try { Harvest(path, seen, list); }
                catch (Exception e) { W("could not read " + name + ": " + e.Message); }
                W("   " + name.PadRight(22) + (list.Count - before).ToString().PadLeft(7) + " new strings");
            }
            if (filesRead == 0)
            {
                W("None of the client's files were found in that folder, so there were no strings to test.");
                return Finish(folder, null);
            }
            W("");
            W("candidates to test: " + list.Count);
            W("");

            winner = TryAll(probe, list, "the strings inside the client's files");
            if (winner != null) return Found(folder, archives, winner, list.Count + obvious.Count);

            W("No key in these files opens " + Path.GetFileName(archives[0]) + ".");
            W("That means the key is not stored as a plain string in the files listed above.");
            return Finish(folder, null);
        }

        // Builds an archive whose key is known, hides that key as a string in a fake client
        // file, and checks that the finder finds it. Nothing here touches a real game folder.
        static int SelfTest()
        {
            string dir = Path.Combine(Path.GetTempPath(), "esrokeyfind-selftest");
            try { if (Directory.Exists(dir)) Directory.Delete(dir, true); } catch { }
            Directory.CreateDirectory(dir);
            string key = "SelfTestKey42";
            // the key sits as its own null-terminated string, the way a real binary stores one
            var fake = new byte[4096];
            byte[] k = Encoding.ASCII.GetBytes(key);
            Buffer.BlockCopy(k, 0, fake, 1000, k.Length);
            fake[1000 + k.Length] = 0;
            File.WriteAllBytes(Path.Combine(dir, "SRO_Client_VTX.exe"), fake);

            var block = new byte[2560];
            WriteEntry(block, 0, 1, ".");
            WriteEntry(block, 1, 1, "..");
            WriteEntry(block, 2, 2, "test.txt");
            WriteEntry(block, 3, 2, "DIVISIONINFO.TXT");
            WriteEntry(block, 4, 2, "GATEPORT.TXT");
            // two real files behind the entries, so the extraction path is exercised too
            string div = "0 1 1 ESRO 203.0.113.9 15779 0";
            string gate = "15779";
            long divAt = 256 + block.Length;
            long gateAt = divAt + div.Length;
            PutEntryFile(block, 3, divAt, (uint)div.Length);
            PutEntryFile(block, 4, gateAt, (uint)gate.Length);
            byte[] kb = Encoding.ASCII.GetBytes(key);
            byte[] salt = new byte[] { 0x03, 0xF8, 0xE4, 0x44, 0x88, 0x99, 0x3F, 0x64, 0xFE, 0x35 };
            for (int i = 0; i < kb.Length && i < salt.Length; i++) kb[i] ^= salt[i];
            new Cipher(kb, true, true).Encrypt(block);

            var file = new byte[256 + block.Length + div.Length + gate.Length];
            Buffer.BlockCopy(Encoding.ASCII.GetBytes(div), 0, file, (int)divAt, div.Length);
            Buffer.BlockCopy(Encoding.ASCII.GetBytes(gate), 0, file, (int)gateAt, gate.Length);
            byte[] sig = Encoding.ASCII.GetBytes("JoyMax File Manager");
            Buffer.BlockCopy(sig, 0, file, 0, sig.Length);
            BitConverter.GetBytes(0x00000002u).CopyTo(file, 30);
            file[34] = 1;
            for (int i = 0; i < 16; i++) file[35 + i] = (byte)(0x10 + i);
            Buffer.BlockCopy(block, 0, file, 256, block.Length);
            File.WriteAllBytes(Path.Combine(dir, "Data.pk2"), file);

            Console.WriteLine("selftest: built a synthetic archive whose key is " + key + " and hid it in a fake client file");
            report.Clear();
            int rc = Run(dir, null, null);
            bool ok = report.Exists(x => x.StartsWith("KEY FOUND: " + key));
            bool extracted = report.Exists(x => x.Contains("203.0.113.9 15779"));
            Console.WriteLine(extracted ? "selftest: PASS - the gateway file was read out of the archive" : "selftest: FAIL - the gateway file was not read out");
            Console.WriteLine(ok ? "selftest: PASS - the finder found the key" : "selftest: FAIL - the finder did not find the key");
            try { Console.ReadLine(); } catch { }
            return ok ? 0 : 1;
        }

        static void PutEntryFile(byte[] block, int index, long position, uint size)
        {
            int o = index * 128;
            BitConverter.GetBytes(position).CopyTo(block, o + 106);
            BitConverter.GetBytes(size).CopyTo(block, o + 114);
        }

        static void WriteEntry(byte[] block, int index, byte type, string name)
        {
            int o = index * 128;
            block[o] = type;
            byte[] n = Encoding.ASCII.GetBytes(name);
            Buffer.BlockCopy(n, 0, block, o + 1, n.Length);
        }

        // The client keeps its gateway address inside Media.pk2, in DIVISIONINFO.TXT, and
        // the port in GATEPORT.TXT. Once the key is known those two files can be read
        // straight out of the archive, read-only, without unpacking or repacking anything.
        static void ExtractGateway(string archive, string key)
        {
            W("--- the gateway files inside " + Path.GetFileName(archive));
            try
            {
                using (var p = new Pk2(archive))
                {
                    string note = p.Unlock(key);
                    if (note.IndexOf(" works ") < 0) { W("   could not unlock it for extraction"); return; }
                    var lines = new List<string>();
                    var files = new List<Entry>();
                    p.Walk(lines, files, 200000);
                    W("   " + files.Count + " file(s) in the archive");
                    int shown = 0;
                    foreach (var e in files)
                    {
                        int slash = e.Name.LastIndexOf('/');
                        string leaf = (slash >= 0 ? e.Name.Substring(slash + 1) : e.Name).ToUpperInvariant();
                        bool wanted = leaf == "DIVISIONINFO.TXT" || leaf == "GATEPORT.TXT";
                        bool interesting = leaf.Contains("DIVISION") || leaf.Contains("GATEWAY") || leaf.Contains("GATEPORT");
                        if (!wanted && !interesting) continue;
                        if (shown++ > 6) break;
                        W("");
                        W("   " + e.Name + "   " + e.Size + " bytes");
                        var data = p.ReadFile(e);
                        if (data == null) { W("      could not be read"); continue; }
                        int n = Math.Min(data.Length, 4096);
                        var sb = new StringBuilder();
                        for (int i = 0; i < n; i++)
                        {
                            byte b = data[i];
                            if (b == 13) continue;
                            sb.Append(b == 10 || (b >= 32 && b < 127) ? (char)b : '.');
                        }
                        W("      text:");
                        foreach (var line in sb.ToString().Split(new[] { (char)10 }))
                        {
                            if (line.Trim().Length == 0) continue;
                            W("        " + line.Trim());
                        }
                        W("      first bytes: " + Hex(data, Math.Min(96, data.Length)));
                    }
                    if (shown == 0) W("   no DIVISIONINFO.TXT or GATEPORT.TXT in this archive");
                }
            }
            catch (Exception e) { W("   extraction failed: " + e.Message); }
        }

        // The method the community uses: find the string "*.pk2" in the client, and look at
        // what sits around it. The key is normally a string literal passed to the same call.
        static void ScanRefs(string folder)
        {
            string[] names = { "SRO_Client_VTX.exe", "SRO_Client.exe", "Silkroad.exe" };
            W("--- the *.pk2 references in the client, and what sits around them");
            bool any = false;
            foreach (var name in names)
            {
                string path = Path.Combine(folder, name);
                if (!File.Exists(path)) continue;
                byte[] data;
                try
                {
                    var fi = new FileInfo(path);
                    if (fi.Length > 80L * 1024 * 1024) { W("   " + name + ": too large to scan"); continue; }
                    data = File.ReadAllBytes(path);
                }
                catch (Exception e) { W("   " + name + ": could not be read: " + e.Message); continue; }
                var hits = new List<int>();
                hits.AddRange(FindAll(data, Encoding.ASCII.GetBytes("*.pk2")));
                hits.AddRange(FindAll(data, Encoding.Unicode.GetBytes("*.pk2")));
                hits.Sort();
                W("   " + name + ": " + hits.Count + " hit(s) for *.pk2");
                int shown = 0;
                foreach (int hit in hits)
                {
                    if (shown++ >= 4) break;
                    any = true;
                    W("      at offset " + hit + " (0x" + hit.ToString("x") + ")");
                    W("        around it, as text: " + Strings(data, Math.Max(0, hit - 512), Math.Min(data.Length, hit + 512), 24));
                    W("        around it, as bytes: " + Hex(data, Math.Max(0, hit - 48), Math.Min(128, data.Length - Math.Max(0, hit - 48))));
                }
            }
            if (!any) W("   no *.pk2 reference was found in the client files that are present");
            W("");
        }

        static IEnumerable<int> FindAll(byte[] hay, byte[] needle)
        {
            var found = new List<int>();
            if (needle.Length == 0) return found;
            for (int i = 0; i + needle.Length <= hay.Length; i++)
            {
                if (hay[i] != needle[0]) continue;
                bool ok = true;
                for (int j = 1; j < needle.Length; j++) if (hay[i + j] != needle[j]) { ok = false; break; }
                if (ok) { found.Add(i); i += needle.Length - 1; }
            }
            return found;
        }

        static string Strings(byte[] data, int from, int to, int max)
        {
            var sb = new StringBuilder();
            int count = 0;
            int i = from;
            while (i < to && count < max)
            {
                if (data[i] >= 32 && data[i] < 127)
                {
                    int start = i;
                    while (i < to && data[i] >= 32 && data[i] < 127) i++;
                    if (i - start >= 4)
                    {
                        if (sb.Length > 0) sb.Append(" | ");
                        sb.Append(Encoding.ASCII.GetString(data, start, i - start));
                        count++;
                    }
                }
                else i++;
            }
            return sb.Length == 0 ? "(nothing readable)" : sb.ToString();
        }

        static int Found(string folder, List<string> archives, string key, int tried)
        {
            W("");
            W("KEY FOUND: " + key);
            W("tried " + tried + " candidates.");
            W("");
            foreach (var a in archives)
            {
                W("--- " + Path.GetFileName(a) + " with this key");
                try
                {
                    using (var p = new Pk2(a))
                    {
                        W(p.Unlock(key));
                        var lines = new List<string>();
                        var files = new List<Entry>();
                        p.Walk(lines, files, 40);
                        W("entries walked: " + lines.Count + ", files found: " + files.Count);
                        foreach (var line in lines) W("   " + line);
                    }
                }
                catch (Exception e) { W("failed on " + a + ": " + e.Message); }
                W("");
            }
            foreach (var a in archives) ExtractGateway(a, key);
            return Finish(folder, key);
        }

        static string TryAll(Pk2 probe, List<string> candidates, string what)
        {
            W("--- trying " + what + " (" + candidates.Count + ")");
            var best = new List<string>();
            int done = 0;
            DateTime start = DateTime.UtcNow;
            foreach (var c in candidates)
            {
                done++;
                if (done % 5000 == 0)
                {
                    W("   " + done + " tried, " + ((DateTime.UtcNow - start).TotalSeconds).ToString("0") + " s");
                    if ((DateTime.UtcNow - start).TotalSeconds > 900) { W("   stopping after 15 minutes"); break; }
                }
                string note = probe.Unlock(c);
                if (note.StartsWith("password \"" + c + "\" works")) return c;
                // keep the closest misses: the count of readable entries is the signal
                int score = ScoreOf(note);
                if (score >= 8) best.Add(score + "  " + c);
            }
            W("   none of them worked.");
            if (best.Count > 0)
            {
                best.Sort();
                best.Reverse();
                W("   closest misses (readable entries out of 20, then the key):");
                for (int i = 0; i < best.Count && i < 8; i++) W("     " + best[i]);
            }
            else W("   nothing got close: no candidate produced even 8 readable entries, which means the key is not in this set at all.");
            W("");
            return null;
        }

        static int ScoreOf(string note)
        {
            // Unlock's note lists "N readable entries" per word order; take the best
            int best = 0;
            int i = 0;
            while (true)
            {
                i = note.IndexOf(" readable entries", i);
                if (i < 0) break;
                int j = i - 1;
                while (j >= 0 && char.IsDigit(note[j])) j--;
                int v;
                if (int.TryParse(note.Substring(j + 1, i - j - 1), out v) && v > best) best = v;
                i += 10;
            }
            return best;
        }

        // ASCII runs of 4..32, and UTF-16LE runs of the same length. Each string is kept as
        // it is and also reversed, because a re-keyed server's key is often a string that is
        // still sitting in the binary.
        static void Harvest(string path, HashSet<string> seen, List<string> list)
        {
            byte[] data = File.ReadAllBytes(path);
            var sb = new StringBuilder();
            for (int i = 0; i < data.Length; i++)
            {
                byte b = data[i];
                if (b >= 32 && b < 127) { sb.Append((char)b); }
                else
                {
                    if (sb.Length >= 4) Add(sb.ToString(), seen, list);
                    sb.Length = 0;
                }
            }
            if (sb.Length >= 4) Add(sb.ToString(), seen, list);

            var w = new StringBuilder();
            for (int i = 0; i + 1 < data.Length; i += 2)
            {
                byte lo = data[i], hi = data[i + 1];
                if (hi == 0 && lo >= 32 && lo < 127) w.Append((char)lo);
                else
                {
                    if (w.Length >= 4) Add(w.ToString(), seen, list);
                    w.Length = 0;
                }
            }
            if (w.Length >= 4) Add(w.ToString(), seen, list);
        }

        static void Add(string s, HashSet<string> seen, List<string> list)
        {
            if (s.Length > 32)
            {
                // a key is often one piece of a longer run of text; take 32-character windows
                // across it so it is not lost because the run around it is longer
                for (int i = 0; i + 32 <= s.Length; i += 8) Add(s.Substring(i, 32), seen, list);
                Add(s.Substring(s.Length - 32), seen, list);
                return;
            }
            if (s.Length < 4) return;
            if (!seen.Add(s)) return;
            list.Add(s);
            char[] arr = s.ToCharArray();
            Array.Reverse(arr);
            string r = new string(arr);
            if (r != s && seen.Add(r)) list.Add(r);
        }

        static string Hex(byte[] b, int len) { return Hex(b, 0, Math.Min(len, b.Length)); }

        static string Hex(byte[] b, int off, int len)
        {
            var sb = new StringBuilder();
            if (off < 0) off = 0;
            if (off > b.Length) return "";
            if (off + len > b.Length) len = b.Length - off;
            for (int i = 0; i < len; i++)
            {
                if (i > 0 && (i % 16) == 0) sb.Append(' ');
                sb.Append(b[off + i].ToString("x2"));
            }
            return sb.ToString();
        }

        static string Hex(byte[] b)
        {
            var sb = new StringBuilder();
            foreach (var x in b) sb.Append(x.ToString("x2"));
            return sb.ToString();
        }

        static int Finish(string folder, string key)
        {
            string outPath = Path.Combine(folder, "EsroKeyFind-report.txt");
            try { File.WriteAllText(outPath, string.Join(Environment.NewLine, report.ToArray()), new UTF8Encoding(false)); W(""); W("report: " + outPath); }
            catch (Exception e) { W("could not write the report: " + e.Message); }
            if (key == null) W("result: no key found");
            Pause();
            return key == null ? 1 : 0;
        }

        static void Pause()
        {
            Console.WriteLine();
            Console.WriteLine("Press Enter to close.");
            try { Console.ReadLine(); } catch { }
        }
    }
}
