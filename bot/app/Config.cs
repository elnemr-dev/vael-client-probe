using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Text;

namespace EsroBot
{
    /// <summary>One account + character the bot can drive.</summary>
    public class Profile
    {
        public string Name = "";
        public string Username = "";
        public string Password = "";
        public string Pin = "";

        public string Display
        {
            get
            {
                var n = Name.Trim().Length > 0 ? Name.Trim() : "(no character)";
                var u = Username.Trim().Length > 0 ? Username.Trim() : "(no account)";
                return n + "   —   " + u;
            }
        }
    }

    /// <summary>
    /// Everything the window edits. Written to %APPDATA%\EsroBot\settings.json so the exe
    /// can live anywhere on the machine.
    /// </summary>
    public class BotConfig
    {
        public string ClientRoot = "";
        public bool AutoHunt = true;
        public bool ReadPotionThresholds = true;
        public bool ReconnectOnDrop = true;
        public int MaxReconnects = 10;
        public int ReconnectDelaySeconds = 30;
        public int MaxMinutes = 0;
        public int HeartbeatSeconds = 30;
        public List<Profile> Profiles = new List<Profile>();
        public int Selected = 0;

        // The network-layer redirect (see engine/esro-redirect.ps1). Off unless it is turned
        // on here; "sniff" only watches, "redirect" takes the client's packets and hands
        // them to the relay.
        // The gateway hop, pointed at this machine with one hosts line (see
        // engine/esro-hosts.ps1). Off unless it is turned on here.
        public bool GatewayEnabled = false;
        public string GatewayHost = "esro2026.maxiguard.org";
        public int GatewayPort = 11101;
        public int GatewayListenPort = 11101;
        public int AgentPort = 18017;
        public bool GatewayEditHosts = true;
        public string GatewayServerHost = "";
        // false: the gateway hop is passed through untouched, which is all that is needed if
        // the client takes the game host from the name it just resolved. true: the answer is
        // rewritten, which is only worth doing once we know which frame carries the address.
        public bool GatewayRewrite = false;
        public int GatewayRelayPort = 18019;

        public string RedirectMode = "off";
        public string RedirectServerHost = "";
        public int RedirectServerPort = 18017;
        public int RedirectListenPort = 18017;
        public int RedirectRelayPort = 18019;

        public static string AppDataDir
        {
            get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "EsroBot"); }
        }

        public static string LocalDir
        {
            get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "EsroBot"); }
        }

        public static string SettingsPath { get { return Path.Combine(AppDataDir, "settings.json"); } }
        public static string RunConfigPath { get { return Path.Combine(AppDataDir, "run-config.json"); } }
        public static string EngineDir { get { return Path.Combine(LocalDir, "engine"); } }
        public static string LogsDir { get { return Path.Combine(LocalDir, "logs"); } }

        public Profile Active
        {
            get
            {
                if (Profiles.Count == 0) Profiles.Add(new Profile());
                if (Selected < 0 || Selected >= Profiles.Count) Selected = 0;
                return Profiles[Selected];
            }
        }

        public string ToJson()
        {
            var sb = new StringBuilder();
            sb.AppendLine("{");
            sb.AppendLine("  \"client\": {");
            sb.AppendLine("    \"root\": " + Json.Str(ClientRoot) + ",");
            sb.AppendLine("    \"launcher\": \"Silkroad.exe\",");
            sb.AppendLine("    \"process\": \"SRO_Client_VTX\"");
            sb.AppendLine("  },");
            sb.AppendLine("  \"session\": {");
            sb.AppendLine("    \"reconnectOnDrop\": " + Json.Bool(ReconnectOnDrop) + ",");
            sb.AppendLine("    \"maxReconnects\": " + MaxReconnects.ToString(CultureInfo.InvariantCulture) + ",");
            sb.AppendLine("    \"reconnectDelaySeconds\": " + ReconnectDelaySeconds.ToString(CultureInfo.InvariantCulture) + ",");
            sb.AppendLine("    \"maxMinutes\": " + MaxMinutes.ToString(CultureInfo.InvariantCulture) + ",");
            sb.AppendLine("    \"heartbeatSeconds\": " + HeartbeatSeconds.ToString(CultureInfo.InvariantCulture));
            sb.AppendLine("  },");
            sb.AppendLine("  \"features\": {");
            sb.AppendLine("    \"autoHunt\": " + Json.Bool(AutoHunt) + ",");
            sb.AppendLine("    \"readPotionThresholds\": " + Json.Bool(ReadPotionThresholds) + ",");
            sb.AppendLine("    \"autoLoot\": false,");
            sb.AppendLine("    \"movement\": false,");
            sb.AppendLine("    \"autoStore\": false");
            sb.AppendLine("  },");
            sb.AppendLine("  \"gateway\": {");
        sb.AppendLine("    \"enabled\": " + Json.Bool(GatewayEnabled) + ",");
        sb.AppendLine("    \"host\": " + Json.Str(GatewayHost) + ",");
        sb.AppendLine("    \"port\": " + GatewayPort.ToString(CultureInfo.InvariantCulture) + ",");
        sb.AppendLine("    \"listenPort\": " + GatewayListenPort.ToString(CultureInfo.InvariantCulture) + ",");
        sb.AppendLine("    \"agentPort\": " + AgentPort.ToString(CultureInfo.InvariantCulture) + ",");
        sb.AppendLine("    \"editHosts\": " + Json.Bool(GatewayEditHosts) + ",");
        sb.AppendLine("    \"serverHost\": " + Json.Str(GatewayServerHost) + ",");
        sb.AppendLine("    \"relayPort\": " + GatewayRelayPort.ToString(CultureInfo.InvariantCulture) + ",");
        sb.AppendLine("    \"rewrite\": " + Json.Bool(GatewayRewrite));
        sb.AppendLine("  },");
        sb.AppendLine("  \"redirect\": {");
        sb.AppendLine("    \"mode\": " + Json.Str(RedirectMode) + ",");
        sb.AppendLine("    \"serverHost\": " + Json.Str(RedirectServerHost) + ",");
        sb.AppendLine("    \"serverPort\": " + RedirectServerPort.ToString(CultureInfo.InvariantCulture) + ",");
        sb.AppendLine("    \"listenPort\": " + RedirectListenPort.ToString(CultureInfo.InvariantCulture) + ",");
        sb.AppendLine("    \"relayPort\": " + RedirectRelayPort.ToString(CultureInfo.InvariantCulture));
        sb.AppendLine("  },");
        sb.AppendLine("  \"selected\": " + Selected.ToString(CultureInfo.InvariantCulture) + ",");
            sb.AppendLine("  \"profiles\": [");
            for (int i = 0; i < Profiles.Count; i++)
            {
                var p = Profiles[i];
                sb.Append("    { \"name\": " + Json.Str(p.Name) + ", \"username\": " + Json.Str(p.Username) +
                          ", \"password\": " + Json.Str(p.Password) + ", \"pin\": " + Json.Str(p.Pin) + " }");
                sb.AppendLine(i < Profiles.Count - 1 ? "," : "");
            }
            sb.AppendLine("  ]");
            sb.AppendLine("}");
            return sb.ToString();
        }

        /// <summary>The single-account file the PowerShell engine reads.</summary>
        public string ToEngineJson(Profile p)
        {
            var sb = new StringBuilder();
            sb.AppendLine("{");
            sb.AppendLine("  \"account\": {");
            sb.AppendLine("    \"username\": " + Json.Str(p.Username) + ",");
            sb.AppendLine("    \"password\": " + Json.Str(p.Password) + ",");
            sb.AppendLine("    \"pin\": " + Json.Str(p.Pin));
            sb.AppendLine("  },");
            sb.AppendLine("  \"character\": { \"name\": " + Json.Str(p.Name) + " },");
            sb.AppendLine("  \"client\": {");
            sb.AppendLine("    \"root\": " + Json.Str(ClientRoot) + ",");
            sb.AppendLine("    \"launcher\": \"Silkroad.exe\",");
            sb.AppendLine("    \"process\": \"SRO_Client_VTX\"");
            sb.AppendLine("  },");
            sb.AppendLine("  \"session\": {");
            sb.AppendLine("    \"reconnectOnDrop\": " + Json.Bool(ReconnectOnDrop) + ",");
            sb.AppendLine("    \"maxReconnects\": " + MaxReconnects.ToString(CultureInfo.InvariantCulture) + ",");
            sb.AppendLine("    \"reconnectDelaySeconds\": " + ReconnectDelaySeconds.ToString(CultureInfo.InvariantCulture) + ",");
            sb.AppendLine("    \"maxMinutes\": " + MaxMinutes.ToString(CultureInfo.InvariantCulture) + ",");
            sb.AppendLine("    \"heartbeatSeconds\": " + HeartbeatSeconds.ToString(CultureInfo.InvariantCulture));
            sb.AppendLine("  },");
            sb.AppendLine("  \"features\": {");
            sb.AppendLine("    \"autoHunt\": " + Json.Bool(AutoHunt) + ",");
            sb.AppendLine("    \"readPotionThresholds\": " + Json.Bool(ReadPotionThresholds) + ",");
            sb.AppendLine("    \"autoLoot\": false,");
            sb.AppendLine("    \"movement\": false,");
            sb.AppendLine("    \"autoStore\": false");
            sb.AppendLine("  }");
            sb.AppendLine("}");
            return sb.ToString();
        }

        public void Save(string path)
        {
            var dir = Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            File.WriteAllText(path, ToJson(), new UTF8Encoding(false));
        }

        public static BotConfig Load(string path)
        {
            var cfg = new BotConfig();
            if (!File.Exists(path)) { cfg.Profiles.Add(new Profile()); return cfg; }
            Dictionary<string, object> root;
            try { root = Json.ParseObject(File.ReadAllText(path)); }
            catch { cfg.Profiles.Add(new Profile()); return cfg; }

            var client = Json.ObjectAt(root, "client");
            cfg.ClientRoot = Json.StringAt(client, "root", cfg.ClientRoot);

            var session = Json.ObjectAt(root, "session");
            cfg.ReconnectOnDrop = Json.BoolAt(session, "reconnectOnDrop", cfg.ReconnectOnDrop);
            cfg.MaxReconnects = Json.IntAt(session, "maxReconnects", cfg.MaxReconnects);
            cfg.ReconnectDelaySeconds = Json.IntAt(session, "reconnectDelaySeconds", cfg.ReconnectDelaySeconds);
            cfg.MaxMinutes = Json.IntAt(session, "maxMinutes", cfg.MaxMinutes);
            cfg.HeartbeatSeconds = Json.IntAt(session, "heartbeatSeconds", cfg.HeartbeatSeconds);

            var features = Json.ObjectAt(root, "features");
            cfg.AutoHunt = Json.BoolAt(features, "autoHunt", cfg.AutoHunt);
            cfg.ReadPotionThresholds = Json.BoolAt(features, "readPotionThresholds", cfg.ReadPotionThresholds);

            var gateway = Json.ObjectAt(root, "gateway");
            cfg.GatewayEnabled = Json.BoolAt(gateway, "enabled", cfg.GatewayEnabled);
            cfg.GatewayHost = Json.StringAt(gateway, "host", cfg.GatewayHost);
            cfg.GatewayPort = Json.IntAt(gateway, "port", cfg.GatewayPort);
            cfg.GatewayListenPort = Json.IntAt(gateway, "listenPort", cfg.GatewayListenPort);
            cfg.AgentPort = Json.IntAt(gateway, "agentPort", cfg.AgentPort);
            cfg.GatewayEditHosts = Json.BoolAt(gateway, "editHosts", cfg.GatewayEditHosts);
            cfg.GatewayServerHost = Json.StringAt(gateway, "serverHost", cfg.GatewayServerHost);
            cfg.GatewayRelayPort = Json.IntAt(gateway, "relayPort", cfg.GatewayRelayPort);
            cfg.GatewayRewrite = Json.BoolAt(gateway, "rewrite", cfg.GatewayRewrite);

            var redirect = Json.ObjectAt(root, "redirect");
            cfg.RedirectMode = Json.StringAt(redirect, "mode", cfg.RedirectMode);
            cfg.RedirectServerHost = Json.StringAt(redirect, "serverHost", cfg.RedirectServerHost);
            cfg.RedirectServerPort = Json.IntAt(redirect, "serverPort", cfg.RedirectServerPort);
            cfg.RedirectListenPort = Json.IntAt(redirect, "listenPort", cfg.RedirectListenPort);
            cfg.RedirectRelayPort = Json.IntAt(redirect, "relayPort", cfg.RedirectRelayPort);

            cfg.Selected = Json.IntAt(root, "selected", 0);

            object profs;
            if (root.TryGetValue("profiles", out profs))
            {
                var list = profs as List<object>;
                if (list != null)
                {
                    foreach (var item in list)
                    {
                        var d = item as Dictionary<string, object>;
                        if (d == null) continue;
                        cfg.Profiles.Add(new Profile
                        {
                            Name = Json.StringAt(d, "name", ""),
                            Username = Json.StringAt(d, "username", ""),
                            Password = Json.StringAt(d, "password", ""),
                            Pin = Json.StringAt(d, "pin", "")
                        });
                    }
                }
            }
            if (cfg.Profiles.Count == 0) cfg.Profiles.Add(new Profile());
            if (cfg.Selected < 0 || cfg.Selected >= cfg.Profiles.Count) cfg.Selected = 0;
            return cfg;
        }

        public string ValidationMessage(Profile p)
        {
            if (p == null || p.Username.Trim().Length == 0 || p.Password.Length == 0)
                return "Fill in the account name and password first.";
            if (ClientRoot.Trim().Length == 0) return "Choose the game folder first.";
            if (!File.Exists(Path.Combine(ClientRoot, "Silkroad.exe")))
                return "Silkroad.exe was not found in the game folder you chose.";
            return "";
        }
    }

    /// <summary>Newest session bundle, zipping, and other file helpers.</summary>
    public static class Sessions
    {
        public static string NewestZip(string logsDir)
        {
            if (!Directory.Exists(logsDir)) return "";
            var zips = Directory.GetFiles(logsDir, "esro-session-*.zip");
            if (zips.Length == 0) return "";
            Array.Sort(zips, StringComparer.OrdinalIgnoreCase);
            return zips[zips.Length - 1];
        }

        public static string NewestSessionDir(string logsDir)
        {
            if (!Directory.Exists(logsDir)) return "";
            var dirs = Directory.GetDirectories(logsDir, "esro-session-*");
            if (dirs.Length == 0) return "";
            Array.Sort(dirs, StringComparer.OrdinalIgnoreCase);
            return dirs[dirs.Length - 1];
        }

        public static string Zip(string sessionDir)
        {
            if (!Directory.Exists(sessionDir)) return "";
            var zip = sessionDir.TrimEnd('\\', '/') + ".zip";
            if (File.Exists(zip)) File.Delete(zip);
            ZipFile.CreateFromDirectory(sessionDir, zip, CompressionLevel.Optimal, false);
            return zip;
        }
    }

    /// <summary>A very small JSON reader for our own files, plus the writers we need.</summary>
    public static class Json
    {
        public static string Str(string s)
        {
            if (s == null) s = "";
            var sb = new StringBuilder("\"");
            foreach (var c in s)
            {
                switch (c)
                {
                    case '\\': sb.Append("\\\\"); break;
                    case '"': sb.Append("\\\""); break;
                    case '\n': sb.Append("\\n"); break;
                    case '\r': sb.Append("\\r"); break;
                    case '\t': sb.Append("\\t"); break;
                    default:
                        if (c < 32) sb.Append("\\u" + ((int)c).ToString("x4"));
                        else sb.Append(c);
                        break;
                }
            }
            sb.Append("\"");
            return sb.ToString();
        }

        public static string Bool(bool b) { return b ? "true" : "false"; }

        public static Dictionary<string, object> ParseObject(string text)
        {
            int i = 0;
            var d = ParseValue(text, ref i) as Dictionary<string, object>;
            return d ?? new Dictionary<string, object>();
        }

        static object ParseValue(string s, ref int i)
        {
            Skip(s, ref i);
            if (i >= s.Length) return null;
            int start = i;
            char c = s[i];
            object v;
            if (c == '{') v = ParseObj(s, ref i);
            else if (c == '[') v = ParseArr(s, ref i);
            else if (c == '"') v = ParseStr(s, ref i);
            else if (c == 't') { i += 4; v = true; }
            else if (c == 'f') { i += 5; v = false; }
            else if (c == 'n') { i += 4; v = null; }
            else v = ParseNum(s, ref i);
            // never stall on input we did not expect: a broken settings file must not hang the app
            if (i == start) i++;
            return v;
        }

        static Dictionary<string, object> ParseObj(string s, ref int i)
        {
            var d = new Dictionary<string, object>(StringComparer.OrdinalIgnoreCase);
            i++;
            int guard = 0;
            while (true)
            {
                if (++guard > 100000) break;
                Skip(s, ref i);
                if (i >= s.Length) break;
                if (s[i] == '}') { i++; break; }
                if (s[i] == ',') { i++; continue; }
                string key = ParseStr(s, ref i);
                Skip(s, ref i);
                if (i < s.Length && s[i] == ':') i++;
                d[key] = ParseValue(s, ref i);
            }
            return d;
        }

        static List<object> ParseArr(string s, ref int i)
        {
            var list = new List<object>();
            i++;
            while (true)
            {
                Skip(s, ref i);
                if (i >= s.Length) break;
                if (s[i] == ']') { i++; break; }
                if (s[i] == ',') { i++; continue; }
                list.Add(ParseValue(s, ref i));
            }
            return list;
        }

        static string ParseStr(string s, ref int i)
        {
            Skip(s, ref i);
            if (i >= s.Length || s[i] != '"') return "";
            i++;
            var sb = new StringBuilder();
            while (i < s.Length)
            {
                char c = s[i++];
                if (c == '"') break;
                if (c == '\\' && i < s.Length)
                {
                    char e = s[i++];
                    switch (e)
                    {
                        case 'n': sb.Append('\n'); break;
                        case 'r': sb.Append('\r'); break;
                        case 't': sb.Append('\t'); break;
                        case 'b': sb.Append('\b'); break;
                        case 'f': sb.Append('\f'); break;
                        case 'u':
                            if (i + 4 <= s.Length)
                            {
                                sb.Append((char)Convert.ToInt32(s.Substring(i, 4), 16));
                                i += 4;
                            }
                            break;
                        default: sb.Append(e); break;
                    }
                }
                else sb.Append(c);
            }
            return sb.ToString();
        }

        static object ParseNum(string s, ref int i)
        {
            int start = i;
            while (i < s.Length && (char.IsDigit(s[i]) || s[i] == '-' || s[i] == '+' || s[i] == '.' || s[i] == 'e' || s[i] == 'E')) i++;
            double d;
            if (double.TryParse(s.Substring(start, i - start), NumberStyles.Float, CultureInfo.InvariantCulture, out d)) return d;
            return 0.0;
        }

        static void Skip(string s, ref int i)
        {
            while (i < s.Length && (s[i] == ' ' || s[i] == '\n' || s[i] == '\r' || s[i] == '\t')) i++;
        }

        public static Dictionary<string, object> ObjectAt(Dictionary<string, object> d, string key)
        {
            object v;
            if (d != null && d.TryGetValue(key, out v))
            {
                var sub = v as Dictionary<string, object>;
                if (sub != null) return sub;
            }
            return new Dictionary<string, object>();
        }

        public static string StringAt(Dictionary<string, object> d, string key, string fallback)
        {
            object v;
            if (d != null && d.TryGetValue(key, out v) && v is string) return (string)v;
            return fallback;
        }

        public static bool BoolAt(Dictionary<string, object> d, string key, bool fallback)
        {
            object v;
            if (d != null && d.TryGetValue(key, out v) && v is bool) return (bool)v;
            return fallback;
        }

        public static int IntAt(Dictionary<string, object> d, string key, int fallback)
        {
            object v;
            if (d != null && d.TryGetValue(key, out v))
            {
                if (v is double) return (int)Math.Round((double)v);
                if (v is bool) return ((bool)v) ? 1 : 0;
            }
            return fallback;
        }
    }
}
