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
            W("EsroKeyFind 1.0");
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
            byte[] kb = Encoding.ASCII.GetBytes(key);
            byte[] salt = new byte[] { 0x03, 0xF8, 0xE4, 0x44, 0x88, 0x99, 0x3F, 0x64, 0xFE, 0x35 };
            for (int i = 0; i < kb.Length && i < salt.Length; i++) kb[i] ^= salt[i];
            new Cipher(kb, true, true).Encrypt(block);

            var file = new byte[256 + block.Length];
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
            Console.WriteLine(ok ? "selftest: PASS - the finder found the key" : "selftest: FAIL - the finder did not find the key");
            try { Console.ReadLine(); } catch { }
            return ok ? 0 : 1;
        }

        static void WriteEntry(byte[] block, int index, byte type, string name)
        {
            int o = index * 128;
            block[o] = type;
            byte[] n = Encoding.ASCII.GetBytes(name);
            Buffer.BlockCopy(n, 0, block, o + 1, n.Length);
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
