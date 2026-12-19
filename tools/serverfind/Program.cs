using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace EsroServerFind
{
    // Finds where the client gets its server address from. It reads files and writes one
    // report; it never writes to them, and it never touches the game process.
    static class Program
    {
        static readonly List<string> report = new List<string>();
        static void W(string s) { Console.WriteLine(s); report.Add(s); }

        static void Main(string[] args)
        {
            try { Console.OutputEncoding = new UTF8Encoding(false); } catch { }
            string folder = args.Length > 0 ? args[0] : Directory.GetCurrentDirectory();
            if (args.Length > 0 && args[0] == "-folder" && args.Length > 1) folder = args[1];

            W("EsroServerFind 1.0");
            W("folder: " + folder);
            W("");
            if (!Directory.Exists(folder)) { W("that folder does not exist."); Pause(); return; }

            // The address and port this client actually connects to, as seen in the traffic.
            string[] needles = new string[] { "51.254.3.210", "18017", "254.3.210" };
            var hits = new List<string>();

            string[] files;
            try { files = Directory.GetFiles(folder, "*", SearchOption.AllDirectories); }
            catch (Exception e) { W("could not list the folder: " + e.Message); Pause(); return; }

            W("files in the folder tree: " + files.Length);
            W("looking for the server address and port in every file, text or binary, as ASCII and as UTF-16");
            W("");

            foreach (var f in files)
            {
                long len = 0;
                try { len = new FileInfo(f).Length; } catch { continue; }
                if (len > 64L * 1024 * 1024) continue;
                byte[] data;
                try { data = File.ReadAllBytes(f); } catch { continue; }
                string ascii = Encoding.ASCII.GetString(data);
                string uni = Encoding.Unicode.GetString(data);
                foreach (var needle in needles)
                {
                    int i = ascii.IndexOf(needle, StringComparison.Ordinal);
                    if (i >= 0)
                    {
                        hits.Add(f);
                        W("HIT " + f);
                        W("   as text: " + Snippet(ascii, i, 80));
                        break;
                    }
                    int j = uni.IndexOf(needle, StringComparison.Ordinal);
                    if (j >= 0)
                    {
                        hits.Add(f);
                        W("HIT " + f);
                        W("   as UTF-16: " + Snippet(uni, j, 80));
                        break;
                    }
                }
            }

            W("");
            if (hits.Count == 0)
            {
                W("No file in the folder contains that address or port as text.");
                W("That means the client does not read it from a plain file in this folder: it is compiled in, or it comes from the server list inside an archive, or it is built at launch.");
            }
            else
            {
                W("Files that contain the address or port: " + hits.Count);
                foreach (var h in hits) W("   " + h);
                W("");
                W("If one of these is a small configuration file, pointing it at 127.0.0.1 is a configuration change and the relay becomes possible. If the hits are only inside executables or archives, it is not.");
            }

            // Also name the small configuration files that exist, so we know what is there even
            // when they do not contain the address.
            W("");
            W("--- the configuration-shaped files that exist in the folder");
            string[] names = new string[] { "silkcfg.dat", "divisioninfo.txt", "gateport.txt", "server.ini", "sro.ini", "config.ini", "Silkroad.ini", "silkroad.ini", "Media.pk2", "Data.pk2" };
            foreach (var n in names)
            {
                var p = Path.Combine(folder, n);
                if (File.Exists(p)) W("   " + n + "  " + new FileInfo(p).Length + " bytes");
            }
            foreach (var f in Directory.GetFiles(folder, "*.ini"))
                W("   " + Path.GetFileName(f) + "  " + new FileInfo(f).Length + " bytes");

            Write(folder);
            Pause();
        }

        static string Snippet(string s, int at, int span)
        {
            int a = Math.Max(0, at - 30);
            int b = Math.Min(s.Length, at + span);
            var sb = new StringBuilder();
            for (int i = a; i < b; i++)
            {
                char c = s[i];
                sb.Append(c >= 32 && c < 127 ? c : '.');
            }
            return sb.ToString();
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
