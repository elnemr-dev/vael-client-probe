using System;
using System.IO;
using System.Text;

namespace EsroHunt
{
    /// <summary>
    /// Writes a one line command into the hook's command file. The hook picks it up, acts on it and
    /// logs what it did to hook.log; nothing here can send anything the hook itself does not allow.
    /// The file is written to a temporary name and renamed, so the hook never reads half a line.
    /// </summary>
    static class HookCmd
    {
        public static string Folder()
        {
            string appdata = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
            return Path.Combine(appdata, "EsroHunt");
        }

        public static string FilePath() { return Path.Combine(Folder(), "hook.cmd"); }

        public static bool Send(string line, Action<string> log)
        {
            try
            {
                Directory.CreateDirectory(Folder());
                string path = FilePath();
                string tmp = path + ".tmp";
                File.WriteAllText(tmp, line + "\r\n", Encoding.ASCII);
                if (File.Exists(path)) File.Delete(path);
                File.Move(tmp, path);
                if (log != null) log("hook command written: " + line);
                return true;
            }
            catch (Exception ex)
            {
                if (log != null) log("hook command FAILED (" + line + "): " + ex.Message + " - the hook was not told to do this");
                return false;
            }
        }

        /// <summary>plainHex is the whole plaintext frame the client would send: opcode, count, crc, payload.</summary>
        public static bool SendOp(string plainHex, Action<string> log)
        {
            string clean = Clean(plainHex);
            if (clean.Length < 8) { if (log != null) log("hook command refused: the frame is shorter than an opcode and a header"); return false; }
            string op = clean.Substring(0, 4);
            string rest = clean.Substring(4);
            return Send("sendop " + op + " " + Spaced(rest), log);
        }

        /// <summary>
        /// A frame setting can hold either plaintext hex (built here) or "replay:XXXX", the opcode
        /// of a frame the client itself sent in this run (sent back byte for byte, nothing built).
        /// </summary>
        public static bool SendFrame(string spec, Action<string> log)
        {
            string line = Format(spec);
            if (line == null) { if (log != null) log("hook command refused: '" + spec + "' is neither a frame in hex nor replay:OPCODE"); return false; }
            return Send(line, log);
        }

        /// <summary>The command line a frame setting turns into: built hex, or a replay of the client's own bytes.</summary>
        public static string Format(string spec)
        {
            if (string.IsNullOrEmpty(spec)) return null;
            string t = spec.Trim();
            if (t.StartsWith("replay:", StringComparison.OrdinalIgnoreCase))
            {
                string op = Clean(t.Substring(7));
                if (op.Length < 4) return null;
                return "replay " + op.Substring(0, 4);
            }
            string clean = Clean(t);
            if (clean.Length < 8) return null;
            return "sendop " + clean.Substring(0, 4) + " " + Spaced(clean.Substring(4));
        }

        public static bool Check(string plainHex, Action<string> log)
        {
            string clean = Clean(plainHex);
            if (clean.Length < 8) return false;
            return Send("check " + clean.Substring(0, 4) + " " + Spaced(clean.Substring(4)), log);
        }

        static string Clean(string hex)
        {
            if (hex == null) return "";
            var sb = new StringBuilder();
            foreach (char c in hex)
                if (Uri.IsHexDigit(c)) sb.Append(char.ToLowerInvariant(c));
            return sb.ToString();
        }

        static string Spaced(string hex)
        {
            var sb = new StringBuilder();
            for (int i = 0; i + 1 < hex.Length; i += 2) { if (sb.Length > 0) sb.Append(' '); sb.Append(hex.Substring(i, 2)); }
            return sb.ToString();
        }
    }
}
