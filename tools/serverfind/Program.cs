using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using Microsoft.Win32;
using EsroPk2;

namespace EsroServerFind
{
    // Finds where the client gets its server address from. Read only: it opens files and the
    // registry, writes one report, and never modifies anything.
    static class Program
    {
        static readonly List<string> report = new List<string>();
        static void W(string s) { Console.WriteLine(s); report.Add(s); }

        static byte[] IpBytes(string ip)
        {
            var parts = ip.Split('.');
            var b = new byte[4];
            for (int i = 0; i < 4; i++) b[i] = byte.Parse(parts[i]);
            return b;
        }

        static int Find(byte[] hay, byte[] needle)
        {
            for (int i = 0; i + needle.Length <= hay.Length; i++)
            {
                bool ok = true;
                for (int j = 0; j < needle.Length; j++) if (hay[i + j] != needle[j]) { ok = false; break; }
                if (ok) return i;
            }
            return -1;
        }

        static void Main(string[] args)
        {
            try { Console.OutputEncoding = new UTF8Encoding(false); } catch { }
            string folder = args.Length > 0 ? args[0] : Directory.GetCurrentDirectory();
            if (args.Length > 1 && args[0] == "-folder") folder = args[1];

            W("EsroServerFind 2.0");
            W("folder: " + folder);
            W("");

            string ip = "51.254.3.210";
            int port = 18017;
            byte[] ipLe = IpBytes(ip); Array.Reverse(ipLe);          // network order as written
            byte[] ipPlain = IpBytes(ip);
            byte[] ipRev = (byte[])ipPlain.Clone(); Array.Reverse(ipRev);
            byte[] portLe = new byte[] { (byte)(port & 0xff), (byte)(port >> 8) };
            byte[] portBe = new byte[] { (byte)(port >> 8), (byte)(port & 0xff) };

            string[] files = new string[0];
            try { files = Directory.GetFiles(folder, "*", SearchOption.AllDirectories); }
            catch (Exception e) { W("could not list the folder: " + e.Message); }
            W("files in the folder tree: " + files.Length);
            W("");

            W("--- 1. the address as raw bytes, in every byte order, and the port as 16-bit");
            int byteHits = 0;
            foreach (var f in files)
            {
                long len = 0; try { len = new FileInfo(f).Length; } catch { continue; }
                if (len > 96L * 1024 * 1024) continue;
                byte[] data; try { data = File.ReadAllBytes(f); } catch { continue; }
                var hits = new List<string>();
                if (Find(data, ipPlain) >= 0) hits.Add("address, network order");
                if (Find(data, ipRev) >= 0) hits.Add("address, reversed");
                bool p1 = Find(data, portBe) >= 0, p2 = Find(data, portLe) >= 0;
                if (p1) hits.Add("port 18017 big-endian");
                if (p2) hits.Add("port 18017 little-endian");
                if (hits.Count > 0)
                {
                    byteHits++;
                    W("HIT " + f);
                    W("   " + string.Join(", ", hits.ToArray()));
                }
            }
            if (byteHits == 0) W("   nothing: the address does not appear as raw bytes in any file either");

            W("");
            W("--- 2. hostname-shaped strings that could be the server");
            var seen = new HashSet<string>();
            var re = new Regex(@"[A-Za-z0-9][A-Za-z0-9\-\.]{3,60}\.(com|net|org|info|biz|ru|tr|eg|to|io|gg|xyz|online|site|pw|tk|co|me)", RegexOptions.IgnoreCase);
            foreach (var f in files)
            {
                long len = 0; try { len = new FileInfo(f).Length; } catch { continue; }
                if (len > 96L * 1024 * 1024) continue;
                byte[] data; try { data = File.ReadAllBytes(f); } catch { continue; }
                string text = Encoding.ASCII.GetString(data);
                foreach (Match m in re.Matches(text))
                {
                    string s = m.Value.ToLowerInvariant();
                    if (!seen.Add(s)) continue;
                    W("   " + s + "   in " + f);
                }
            }
            if (seen.Count == 0) W("   nothing that looks like a hostname");

            W("");
            W("--- 3. the registry");
            string[] keys = new string[] {
                @"SOFTWARE\\Silkroad", @"SOFTWARE\\Joymax", @"SOFTWARE\\ESRO", @"SOFTWARE\\WOW6432Node\\Silkroad",
                @"SOFTWARE\\WOW6432Node\\Joymax", @"SOFTWARE\\WOW6432Node\\ESRO" };
            foreach (var root in new RegistryKey[] { Registry.LocalMachine, Registry.CurrentUser })
            {
                foreach (var k in keys)
                {
                    try
                    {
                        using (var key = root.OpenSubKey(k))
                        {
                            if (key == null) continue;
                            W("   key " + root.Name + "\\" + k);
                            foreach (var name in key.GetValueNames())
                                W("      " + name + " = " + key.GetValue(name));
                            foreach (var sub in key.GetSubKeyNames()) W("      subkey " + sub);
                        }
                    }
                    catch { }
                }
            }

            W("");
            W("--- 4. the archives, if the tables are readable");
            foreach (var name in new string[] { "Media.pk2", "Data.pk2" })
            {
                var p = Path.Combine(folder, name);
                if (!File.Exists(p)) continue;
                W("   " + name);
                try
                {
                    using (var pk = new Pk2(p))
                    {
                        string unlock = pk.Unlock("169841");
                        W("      key 169841: " + unlock.Split('\n')[0]);
                        var lines = new List<string>();
                        var found = new List<Entry>();
                        pk.Walk(lines, found, 40);
                        foreach (var e in found)
                        {
                            if (e.Name == null) continue;
                            var n = e.Name.ToLowerInvariant();
                            if (n.Contains("division") || n.Contains("gateport") || n.Contains("server"))
                            {
                                W("      entry " + e.Name + "  " + e.Size + " bytes");
                                try
                                {
                                    var bytes = pk.ReadFile(e);
                                    if (bytes != null)
                                    {
                                        string txt = Encoding.ASCII.GetString(bytes, 0, Math.Min(bytes.Length, 400));
                                        W("        " + txt.Replace("\r", " ").Replace("\n", " "));
                                    }
                                }
                                catch (Exception ex) { W("        could not read it: " + ex.Message); }
                            }
                        }
                    }
                }
                catch (Exception e) { W("      could not open: " + e.Message); }
            }

            Write(folder);
            Pause();
        }

        static void Write(string folder)
        {
            string path = Path.Combine(folder, "EsroServerFind-report.txt");
            try { File.WriteAllText(path, string.Join(Environment.NewLine, report.ToArray()), new UTF8Encoding(false)); W(""); W("report: " + path); }
            catch (Exception e) { W("could not write the report: " + e.Message); }
        }

        static void Pause()
        {
            Console.WriteLine();
            Console.WriteLine("Press Enter to close.");
            try { Console.ReadLine(); } catch { }
        }
    }
}
