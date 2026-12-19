using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace EsroPk2
{
    // A read-only look at a Silkroad .pk2 archive. It reads files from disk and writes one
    // text report; it never writes to the archive and never touches the game process.
    static class Program
    {
        static readonly List<string> report = new List<string>();

        static void W(string line)
        {
            Console.WriteLine(line);
            report.Add(line);
        }

        static int Main(string[] args)
        {
            try { Console.OutputEncoding = new UTF8Encoding(false); } catch { }
            if (args.Length == 0)
            {
                Console.WriteLine("EsroPk2 1.0");
                Console.WriteLine("usage: EsroPk2.exe [-selftest] [-key 169841] [-max 200] [-get <path inside archive>] [-out <folder>] <file.pk2> [more.pk2 ...]");
                Console.WriteLine("It only reads. One report text file is written next to each archive.");
                Pause();
                return 0;
            }

            string key = "169841";
            string getPath = null;
            string outDir = null;
            int maxLines = 200;
            bool selftest = false;
            var files = new List<string>();
            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i];
                if (a == "-selftest") { selftest = true; continue; }
                if (a == "-key" && i + 1 < args.Length) { key = args[++i]; continue; }
                if (a == "-get" && i + 1 < args.Length) { getPath = args[++i]; continue; }
                if (a == "-out" && i + 1 < args.Length) { outDir = args[++i]; continue; }
                if (a == "-max" && i + 1 < args.Length) { int.TryParse(args[++i], out maxLines); continue; }
                files.Add(a);
            }

            if (selftest)
            {
                bool ok = SelfTest();
                Console.WriteLine(ok ? "blowfish selftest: PASS" : "blowfish selftest: FAIL");
                report.Add(ok ? "blowfish selftest: PASS" : "blowfish selftest: FAIL");
                if (files.Count == 0) { Pause(); return ok ? 0 : 1; }
            }

            foreach (var f in files)
            {
                report.Clear();
                W("EsroPk2 1.0  " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"));
                W("archive: " + f);
                try { Describe(f, key, getPath, outDir, maxLines); }
                catch (Exception ex) { W("could not read this archive: " + ex.Message); }
                string outPath = Path.Combine(Path.GetDirectoryName(Path.GetFullPath(f)) ?? ".", "EsroPk2-" + Path.GetFileNameWithoutExtension(f) + ".txt");
                try
                {
                    File.WriteAllLines(outPath, report.ToArray(), new UTF8Encoding(true));
                    Console.WriteLine("report written to: " + outPath);
                }
                catch (Exception ex) { Console.WriteLine("could not write the report: " + ex.Message); }
                Console.WriteLine("");
            }
            Pause();
            return 0;
        }

        static void Describe(string path, string key, string getPath, string outDir, int maxLines)
        {
            using (var pk2 = new Pk2(path))
            {
                W("size: " + pk2.Length + " bytes");
                W("signature: \"" + pk2.SignatureText() + "\"");
                W("version bytes: " + string.Format("0x{0:X8}", pk2.VersionRaw) + " (little endian reading)");
                W("encrypted flag: " + (pk2.Encrypted ? "1 - the directory blocks are encrypted" : "0 - the directory blocks are plain"));
                var vh = new StringBuilder();
                foreach (var b in pk2.Verify) vh.Append(b.ToString("X2"));
                W("key check bytes: " + vh);
                W("");

                string unlock = pk2.Unlock(key);
                W("unlock: " + unlock);
                W("");

                var lines = new List<string>();
                var files = new List<Entry>();
                pk2.Walk(lines, files, maxLines);

                long total = 0;
                foreach (var e in files) total += e.Size;
                W("contents: " + files.Count + " files, " + total + " bytes, " + lines.Count + " paths listed below");
                W("");
                foreach (var l in lines) W(l);
                W("");

                // What this tool is really here for: the data files the hunt needs.
                string[] wanted = new string[] { "characterdata", "itemdata", "skilldata", "monsterdata", "npcdata", "leveldata", "refdata", "textdata", "mobdata", "npcpos", "regioninfo" };
                W("files whose name looks like game data:");
                int found = 0;
                foreach (var e in files)
                {
                    string lower = e.Name.ToLowerInvariant();
                    foreach (var wnt in wanted)
                    {
                        if (lower.Contains(wnt))
                        {
                            found++;
                            string head = "";
                            if (e.Size > 0 && e.Size < 4 * 1024 * 1024)
                            {
                                var data = pk2.ReadFile(e);
                                if (data != null)
                                {
                                    int n = Math.Min(data.Length, 60);
                                    var sb = new StringBuilder();
                                    for (int i = 0; i < n; i++)
                                    {
                                        byte b = data[i];
                                        sb.Append(b >= 32 && b < 127 ? (char)b : '.');
                                    }
                                    head = "   first bytes: " + sb;
                                }
                            }
                            W("   " + e.Name + "   " + e.Size + " bytes" + head);
                            break;
                        }
                    }
                }
                if (found == 0) W("   none matched by name; the listing above is the evidence");
                W("");

                if (getPath != null)
                {
                    Entry hit = null;
                    foreach (var e in files)
                    {
                        if (string.Equals(e.Name, getPath, StringComparison.OrdinalIgnoreCase) ||
                            e.Name.ToLowerInvariant().EndsWith(getPath.ToLowerInvariant()))
                        {
                            hit = e;
                            break;
                        }
                    }
                    if (hit == null) W("extract: no entry matched \"" + getPath + "\"");
                    else
                    {
                        var data = pk2.ReadFile(hit);
                        if (data == null) W("extract: " + hit.Name + " could not be read");
                        else
                        {
                            string target = Path.Combine(outDir ?? ".", Path.GetFileName(hit.Name));
                            File.WriteAllBytes(target, data);
                            W("extract: wrote " + data.Length + " bytes to " + target);
                        }
                    }
                }
            }
        }

        static void Pause()
        {
            if (!Environment.UserInteractive) return;
            Console.WriteLine();
            Console.WriteLine("Press Enter to close.");
            try { Console.ReadLine(); } catch { }
        }

        static bool SelfTest()
        {
            var cases = new[]
            {
                new { key = Hex("0000000000000000"), pt = Hex("0000000000000000"), ct = Hex("4EF997456198DD78") },
                new { key = Hex("FFFFFFFFFFFFFFFF"), pt = Hex("FFFFFFFFFFFFFFFF"), ct = Hex("51866FD5B85ECB8A") },
                new { key = Hex("3000000000000000"), pt = Hex("1000000000000001"), ct = Hex("7D856F9A613063F2") },
            };
            foreach (var c in cases)
            {
                var bf = new Cipher(c.key, false, false);
                byte[] buf = (byte[])c.pt.Clone();
                bf.Encrypt(buf);
                if (!Same(buf, c.ct)) return false;
                bf.Decrypt(buf);
                if (!Same(buf, c.pt)) return false;
            }
            return true;
        }

        static bool Same(byte[] a, byte[] b)
        {
            if (a.Length != b.Length) return false;
            for (int i = 0; i < a.Length; i++) if (a[i] != b[i]) return false;
            return true;
        }

        public static byte[] Hex(string s)
        {
            var bytes = new byte[s.Length / 2];
            for (int i = 0; i < bytes.Length; i++) bytes[i] = Convert.ToByte(s.Substring(i * 2, 2), 16);
            return bytes;
        }
    }
}
