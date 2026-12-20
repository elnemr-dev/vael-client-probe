using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;

namespace EsroHunt
{
    /// <summary>
    /// Everything the window edits. Laid out the way the bot he already uses lays it out, because
    /// that is what he will compare against. Saved to %APPDATA%\EsroHunt\settings.ini so the exe
    /// can sit anywhere.
    /// </summary>
    public class Settings
    {
        public string ClientRoot = "F:\\games\\VAEL";
        public string LoginHost = "siegerwork61.maxiguard.org";
        public int LoginPort = 12191;
        public int GamePort = 18004;
        public string ServerIp = "51.77.190.98";

        public string Username = "";
        public string Password = "";
        public string Character = "";
        public bool AutoLogin = true;
        public bool AutoRelogin = true;
        public int ReloginSeconds = 60;
        public int LoginWaitSeconds = 12;
        public bool ClickCharacter = false;
        public bool HideClient = false;
        public string Pin = "";
        public string HardwareId = "";
        public double ServerSelectX = 0.472, ServerSelectY = 0.723;
        public double ServerRowX = 0.415, ServerRowY = 0.419;

        // attack preferences
        public bool SkipNearUnique = true;
        public bool Berserk = false;
        public bool LureEnabled = false;
        public int LureCount = 5;
        public bool NoAttackInvisible = true;
        public int LevelDifference = 0;
        public string IgnoreList = "";
        public bool CtfMonsters = true;
        public bool CtfPlayers = false;

        // target selection
        public bool AutoUnique = false;
        public string UniqueList = "";
        public bool AttackPlayers = false;

        // training area script slots, in the order the bot cycles them
        public string Slots = "Select,Attack,Turn 1,Pickup";

        // where the character row and the start button sit, as a fraction of the client window
        public double CharacterRowX = 0.30, CharacterRowY = 0.34;
        public double StartButtonX = 0.50, StartButtonY = 0.90;

        public Login.ClickPoint CharacterRow { get { return new Login.ClickPoint(CharacterRowX, CharacterRowY); } }
        public Login.ClickPoint StartButton { get { return new Login.ClickPoint(StartButtonX, StartButtonY); } }

        public static string Dir
        {
            get
            {
                var d = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "EsroHunt");
                try { Directory.CreateDirectory(d); } catch { }
                return d;
            }
        }

        public static string FilePath { get { return Path.Combine(Dir, "settings.ini"); } }

        public static Settings Load()
        {
            var s = new Settings();
            try
            {
                if (!File.Exists(FilePath)) return s;
                foreach (var line in File.ReadAllLines(FilePath))
                {
                    int eq = line.IndexOf('=');
                    if (eq <= 0) continue;
                    var k = line.Substring(0, eq).Trim();
                    var v = Unescape(line.Substring(eq + 1));
                    s.Set(k, v);
                }
            }
            catch { }
            return s;
        }

        public void Save()
        {
            try
            {
                var sb = new StringBuilder();
                foreach (var kv in Pairs()) sb.AppendLine(kv.Key + "=" + Escape(kv.Value));
                File.WriteAllText(FilePath, sb.ToString(), new UTF8Encoding(false));
            }
            catch { }
        }

        IEnumerable<KeyValuePair<string, string>> Pairs()
        {
            yield return Pair("ClientRoot", ClientRoot);
            yield return Pair("LoginHost", LoginHost);
            yield return Pair("LoginPort", LoginPort.ToString());
            yield return Pair("GamePort", GamePort.ToString());
            yield return Pair("ServerIp", ServerIp);
            yield return Pair("Username", Username);
            yield return Pair("Password", Password);
            yield return Pair("Character", Character);
            yield return Pair("AutoLogin", AutoLogin ? "1" : "0");
            yield return Pair("AutoRelogin", AutoRelogin ? "1" : "0");
            yield return Pair("ReloginSeconds", ReloginSeconds.ToString());
            yield return Pair("LoginWaitSeconds", LoginWaitSeconds.ToString());
            yield return Pair("ClickCharacter", ClickCharacter ? "1" : "0");
            yield return Pair("HideClient", HideClient ? "1" : "0");
            yield return Pair("Pin", Pin);
            yield return Pair("HardwareId", HardwareId);
            yield return Pair("ServerSelectX", ServerSelectX.ToString("0.####", CultureInfo.InvariantCulture));
            yield return Pair("ServerSelectY", ServerSelectY.ToString("0.####", CultureInfo.InvariantCulture));
            yield return Pair("ServerRowX", ServerRowX.ToString("0.####", CultureInfo.InvariantCulture));
            yield return Pair("ServerRowY", ServerRowY.ToString("0.####", CultureInfo.InvariantCulture));
            yield return Pair("SkipNearUnique", SkipNearUnique ? "1" : "0");
            yield return Pair("Berserk", Berserk ? "1" : "0");
            yield return Pair("LureEnabled", LureEnabled ? "1" : "0");
            yield return Pair("LureCount", LureCount.ToString());
            yield return Pair("NoAttackInvisible", NoAttackInvisible ? "1" : "0");
            yield return Pair("LevelDifference", LevelDifference.ToString());
            yield return Pair("IgnoreList", IgnoreList);
            yield return Pair("CtfMonsters", CtfMonsters ? "1" : "0");
            yield return Pair("CtfPlayers", CtfPlayers ? "1" : "0");
            yield return Pair("AutoUnique", AutoUnique ? "1" : "0");
            yield return Pair("UniqueList", UniqueList);
            yield return Pair("AttackPlayers", AttackPlayers ? "1" : "0");
            yield return Pair("Slots", Slots);
            yield return Pair("CharacterRowX", CharacterRowX.ToString("0.####", CultureInfo.InvariantCulture));
            yield return Pair("CharacterRowY", CharacterRowY.ToString("0.####", CultureInfo.InvariantCulture));
            yield return Pair("StartButtonX", StartButtonX.ToString("0.####", CultureInfo.InvariantCulture));
            yield return Pair("StartButtonY", StartButtonY.ToString("0.####", CultureInfo.InvariantCulture));
        }

        static KeyValuePair<string, string> Pair(string k, string v) { return new KeyValuePair<string, string>(k, v ?? ""); }

        void Set(string k, string v)
        {
            switch (k)
            {
                case "ClientRoot": ClientRoot = v; break;
                case "LoginHost": LoginHost = v; break;
                case "LoginPort": LoginPort = Int(v, LoginPort); break;
                case "GamePort": GamePort = Int(v, GamePort); break;
                case "ServerIp": ServerIp = v; break;
                case "Username": Username = v; break;
                case "Password": Password = v; break;
                case "Character": Character = v; break;
                case "AutoLogin": AutoLogin = Flag(v, AutoLogin); break;
                case "AutoRelogin": AutoRelogin = Flag(v, AutoRelogin); break;
                case "ReloginSeconds": ReloginSeconds = Int(v, ReloginSeconds); break;
                case "LoginWaitSeconds": LoginWaitSeconds = Int(v, LoginWaitSeconds); break;
                case "ClickCharacter": ClickCharacter = Flag(v, ClickCharacter); break;
                case "HideClient": HideClient = Flag(v, HideClient); break;
                case "Pin": Pin = v; break;
                case "HardwareId": HardwareId = v; break;
                case "ServerSelectX": ServerSelectX = Dbl(v, ServerSelectX); break;
                case "ServerSelectY": ServerSelectY = Dbl(v, ServerSelectY); break;
                case "ServerRowX": ServerRowX = Dbl(v, ServerRowX); break;
                case "ServerRowY": ServerRowY = Dbl(v, ServerRowY); break;
                case "SkipNearUnique": SkipNearUnique = Flag(v, SkipNearUnique); break;
                case "Berserk": Berserk = Flag(v, Berserk); break;
                case "LureEnabled": LureEnabled = Flag(v, LureEnabled); break;
                case "LureCount": LureCount = Int(v, LureCount); break;
                case "NoAttackInvisible": NoAttackInvisible = Flag(v, NoAttackInvisible); break;
                case "LevelDifference": LevelDifference = Int(v, LevelDifference); break;
                case "IgnoreList": IgnoreList = v; break;
                case "CtfMonsters": CtfMonsters = Flag(v, CtfMonsters); break;
                case "CtfPlayers": CtfPlayers = Flag(v, CtfPlayers); break;
                case "AutoUnique": AutoUnique = Flag(v, AutoUnique); break;
                case "UniqueList": UniqueList = v; break;
                case "AttackPlayers": AttackPlayers = Flag(v, AttackPlayers); break;
                case "Slots": Slots = v; break;
                case "CharacterRowX": CharacterRowX = Dbl(v, CharacterRowX); break;
                case "CharacterRowY": CharacterRowY = Dbl(v, CharacterRowY); break;
                case "StartButtonX": StartButtonX = Dbl(v, StartButtonX); break;
                case "StartButtonY": StartButtonY = Dbl(v, StartButtonY); break;
            }
        }

        static int Int(string v, int fallback) { int n; return int.TryParse(v, out n) ? n : fallback; }
        static bool Flag(string v, bool fallback) { return v == "1" ? true : v == "0" ? false : fallback; }
        static double Dbl(string v, double fallback) { double d; return double.TryParse(v, NumberStyles.Float, CultureInfo.InvariantCulture, out d) ? d : fallback; }

        static string Escape(string s) { return (s ?? "").Replace("\\", "\\\\").Replace("\r", "").Replace("\n", "\\n"); }

        static string Unescape(string s)
        {
            var sb = new StringBuilder();
            for (int i = 0; i < s.Length; i++)
            {
                if (s[i] == '\\' && i + 1 < s.Length)
                {
                    char n = s[i + 1];
                    if (n == 'n') { sb.Append('\n'); i++; continue; }
                    if (n == '\\') { sb.Append('\\'); i++; continue; }
                }
                sb.Append(s[i]);
            }
            return sb.ToString();
        }
    }
}
