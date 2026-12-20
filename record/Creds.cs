using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;

namespace EsroRecord
{
    /// <summary>
    /// The account details the bot already has saved, used for one purpose only: to find and
    /// remove them from anything that leaves this machine. They are never printed, never written
    /// to the report and never uploaded.
    /// </summary>
    static class Creds
    {
        public static string User = "";
        public static string Pass = "";
        public static string Pin = "";

        static readonly List<byte[]> Needles = new List<byte[]>();

        public static bool Loaded { get; private set; }

        public static void Load()
        {
            try
            {
                var path = Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "EsroBot", "settings.json");
                if (!File.Exists(path)) return;
                var text = File.ReadAllText(path);

                var users = Regex.Matches(text, "\"username\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
                var passes = Regex.Matches(text, "\"password\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
                var pins = Regex.Matches(text, "\"pin\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
                int selected = 0;
                var sel = Regex.Match(text, "\"selected\"\\s*:\\s*(\\d+)");
                if (sel.Success) selected = int.Parse(sel.Groups[1].Value);
                int idx = selected < users.Count ? selected : 0;
                if (users.Count == 0) return;
                User = Unescape(users[idx].Groups[1].Value);
                Pass = passes.Count > idx ? Unescape(passes[idx].Groups[1].Value) : "";
                Pin = pins.Count > idx ? Unescape(pins[idx].Groups[1].Value) : "";
                Loaded = true;
                AddNeedle(User);
                AddNeedle(Pass);
                AddNeedle(Pin);
            }
            catch { }
        }

        static void AddNeedle(string s)
        {
            if (string.IsNullOrEmpty(s) || s.Length < 3) return;
            Needles.Add(Encoding.ASCII.GetBytes(s));
            Needles.Add(Encoding.Unicode.GetBytes(s));   // UTF-16LE, which this protocol also uses
        }

        /// <summary>True when the payload carries the account name, the password or the pin, in ASCII or UTF-16.</summary>
        public static bool Appears(byte[] payload)
        {
            if (payload == null || payload.Length == 0 || Needles.Count == 0) return false;
            foreach (var needle in Needles)
            {
                if (needle.Length == 0 || needle.Length > payload.Length) continue;
                for (int i = 0; i + needle.Length <= payload.Length; i++)
                {
                    bool hit = true;
                    for (int k = 0; k < needle.Length; k++)
                    {
                        if (payload[i + k] != needle[k]) { hit = false; break; }
                    }
                    if (hit) return true;
                }
            }
            return false;
        }

        static string Unescape(string s)
        {
            return s.Replace("\\\"", "\"").Replace("\\\\", "\\").Replace("\\n", "\n").Replace("\\r", "\r").Replace("\\t", "\t");
        }
    }
}
