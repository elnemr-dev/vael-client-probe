using System;
using System.Collections.Generic;
using System.Text;

namespace EsroHunt
{
    /// <summary>
    /// A mock server and a mock client that speak the frame format we know, so the chain can be run
    /// end to end without the game. The server parses real frames, records every opcode it receives
    /// in order, and answers on cue. Nothing here touches the network or his machine.
    /// </summary>
    class MockServer
    {
        readonly List<byte> _buf = new List<byte>();
        public List<int> ReceivedOps = new List<int>();
        public List<int> ReceivedSizes = new List<int>();

        public void Feed(byte[] bytes) { _buf.AddRange(bytes); Parse(); }

        void Parse()
        {
            while (_buf.Count >= 2)
            {
                int len = _buf[0] | (_buf[1] << 8);
                int total;
                bool enc = (len & 0x8000) != 0;
                int content = len & 0x7fff;
                if (enc) total = 2 + ((content + 4 + 7) / 8) * 8;
                else total = 2 + content;
                if (_buf.Count < total) return;
                var frame = _buf.GetRange(0, total).ToArray();
                _buf.RemoveRange(0, total);
                int off = 2;
                if (enc) off = 2;                       // the mock client does not encrypt: bytes are plain here
                int op = frame[off] | (frame[off + 1] << 8);
                ReceivedOps.Add(op);
                ReceivedSizes.Add(total);
            }
        }

        /// <summary>One frame as the server would send it: length counts opcode, count, crc and payload.</summary>
        public static byte[] Frame(int op, byte[] payload)
        {
            var list = new List<byte>();
            int plain = 4 + payload.Length;
            list.Add((byte)(plain & 0xff)); list.Add((byte)((plain >> 8) & 0xff));
            list.Add((byte)(op & 0xff)); list.Add((byte)((op >> 8) & 0xff));
            list.Add(0x01); list.Add(0x00);             // count, crc
            list.AddRange(payload);
            return list.ToArray();
        }
    }

    class MockClient
    {
        readonly MockServer _server;
        readonly Action<string> _hookLine;              // what the hook would write to hook.log
        public List<int> SentOps = new List<int>();
        public List<string> Refused = new List<string>();

        public MockClient(MockServer server, Action<string> hookLine) { _server = server; _hookLine = hookLine; }

        /// <summary>Takes one hook command line, exactly as the bot writes it into hook.cmd.</summary>
        public bool Command(string line)
        {
            if (line == null) return false;
            line = line.Trim();
            int op; byte[] tail;
            if (line.StartsWith("replay ", StringComparison.OrdinalIgnoreCase))
            {
                op = Convert.ToInt32(line.Substring(7).Trim(), 16);
                tail = new byte[0];
                // a replay carries the client's own bytes; for the mock, the opcode is what matters
                var frame = BuildEncrypted(op, tail);
                SentOps.Add(op);
                _hookLine("send " + frame.Length + " bytes op=0x" + op.ToString("x4") + " count=0x01 crc=0x00 payload none");
                _server.Feed(frame);
                return true;
            }
            if (line.StartsWith("sendop ", StringComparison.OrdinalIgnoreCase))
            {
                var parts = line.Split(new[] { ' ' }, 3);
                op = Convert.ToInt32(parts[1], 16);
                tail = parts.Length > 2 ? HexToBytes(parts[2]) : new byte[0];
                var frame = BuildEncrypted(op, tail);
                SentOps.Add(op);
                _hookLine("send " + frame.Length + " bytes op=0x" + op.ToString("x4") + " count=0x01 crc=0x00 payload none");
                _server.Feed(frame);
                return true;
            }
            Refused.Add(line);
            return false;
        }

        static byte[] BuildEncrypted(int op, byte[] tail)
        {
            var plain = new List<byte> { (byte)(op & 0xff), (byte)((op >> 8) & 0xff), 0x01, 0x00 };
            plain.AddRange(tail);
            int padded = ((plain.Count + 7) / 8) * 8;
            int content = plain.Count - 4;
            var frame = new List<byte>();
            frame.Add((byte)((content | 0x8000) & 0xff));
            frame.Add((byte)(((content | 0x8000) >> 8) & 0xff));
            frame.AddRange(plain);
            for (int i = plain.Count; i < padded; i++) frame.Add(0);
            return frame.ToArray();
        }

        static byte[] HexToBytes(string hex)
        {
            var s = new StringBuilder();
            foreach (char c in hex) if (Uri.IsHexDigit(c)) s.Append(c);
            var outp = new byte[s.Length / 2];
            for (int i = 0; i < outp.Length; i++) outp[i] = Convert.ToByte(s.ToString().Substring(i * 2, 2), 16);
            return outp;
        }
    }

    static class SelfTest
    {
        static int _failures;
        static readonly StringBuilder _report = new StringBuilder();

        static void Say(string line)
        {
            Console.WriteLine(line);
            _report.AppendLine(line);
        }

        static void Check(string what, bool ok, string detail)
        {
            Say((ok ? "PASS: " : "FAIL: ") + what + (detail == null ? "" : " - " + detail));
            if (!ok) _failures++;
        }

        public static int Run()
        {
            Say("self test: the chain against a mock server that speaks the frame format");
            Say("");

            // the frame format against real bytes from the capture
            var s288 = MockServer.Frame(0xa288, Hex("03 06 00 53 00 69 00 65 00 67 00 65 00 72 00 81 b9 10 ff 01 00 31 00 d6 e9 00 00 05 00 53 00 4f 00 4c 00 4f 00 4d 00 00 d4 ff ff"));
            var s101 = MockServer.Frame(0xa101, Hex("01 14 04 00 56 61 65 6c 00 01 40 00 04 00 56 61 65 6c b5 00 88 13 01 14 00"));
            Check("the server list frame is 49 bytes, as the capture shows", s288.Length == 49, s288.Length + " bytes");
            Check("the character list frame is 31 bytes, as the capture shows", s101.Length == 31, s101.Length + " bytes");
            var probe = new MockServer();
            probe.Feed(s288); probe.Feed(s101);
            Check("the parser reads 0xa288 then 0xa101 in order",
                  probe.ReceivedOps.Count == 2 && probe.ReceivedOps[0] == 0xa288 && probe.ReceivedOps[1] == 0xa101,
                  string.Join(",", probe.ReceivedOps.ConvertAll(x => "0x" + x.ToString("x4")).ToArray()));

            // 1: the whole chain, in order
            {
                var server = new MockServer();
                var log = new List<string>();
                Action<string> say = m => log.Add(m);
                var s = new Settings();
                s.SelectFrame1 = "a30f0100";            // opcode, count, crc: a 10-byte frame with no payload
                s.CharacterFrame = "replay:a277";
                s.EnterFrame = "replay:a119";
                MockClient client = null;
                var chain = new Chain(s, spec => client.Command(HookCmd.Format(spec)), say);
                client = new MockClient(server, line => { say("hook: " + line); chain.OnHookLine(line); });
                chain.Start();

                chain.OnHookLine("recv 49 bytes op=0xa288 count=0x03 crc=0x00 payload 03 06 00");
                chain.OnHookLine("recv 31 bytes op=0xa101 count=0x01 crc=0x00 payload 01 14 04 00");
                chain.OnHookLine("recv 7 bytes op=0xa300 count=0x01 crc=0x00 payload 01");

                Check("the chain finished on 0xa300", chain.Current == Chain.State.Done, chain.Current + " " + (chain.StopReason ?? ""));
                Check("the select frame went out first", client.SentOps.Count > 0 && client.SentOps[0] == 0xa30f,
                      client.SentOps.Count > 0 ? "0x" + client.SentOps[0].ToString("x4") : "nothing sent");
                Check("then the character frame, then the enter frame",
                      client.SentOps.Count == 3 && client.SentOps[1] == 0xa277 && client.SentOps[2] == 0xa119,
                      string.Join(",", client.SentOps.ConvertAll(x => "0x" + x.ToString("x4")).ToArray()));
                Check("the mock server received all three frames in that order",
                      server.ReceivedOps.Count == 3 && server.ReceivedOps[0] == 0xa30f && server.ReceivedOps[1] == 0xa277 && server.ReceivedOps[2] == 0xa119,
                      string.Join(",", server.ReceivedOps.ConvertAll(x => "0x" + x.ToString("x4")).ToArray()));
                Check("the select frame arrived as 10 bytes on the wire", server.ReceivedSizes.Count > 0 && server.ReceivedSizes[0] == 10,
                      server.ReceivedSizes.Count > 0 ? server.ReceivedSizes[0] + " bytes" : "nothing");
            }

            // 2: a missing setting stops, and stops without sending
            {
                var server = new MockServer();
                var log = new List<string>();
                Action<string> say = m => log.Add(m);
                var s = new Settings();                 // no frames set at all
                MockClient client = null;
                var chain = new Chain(s, spec => client.Command(HookCmd.Format(spec)), say);
                client = new MockClient(server, line => { say("hook: " + line); chain.OnHookLine(line); });
                chain.Start();
                chain.OnHookLine("recv 49 bytes op=0xa288 count=0x03 crc=0x00 payload 03 06 00");
                Check("a missing select frame stops the chain", chain.Current == Chain.State.Stopped, chain.Current.ToString());
                Check("it says exactly why, and mentions Settings",
                      chain.StopReason != null && chain.StopReason.Contains("no select frame is set") && chain.StopReason.Contains("Settings"),
                      chain.StopReason);
                Check("nothing at all was sent", client.SentOps.Count == 0 && server.ReceivedOps.Count == 0, "sent " + client.SentOps.Count);
            }

            // 3: a timeout ends in a sentence
            {
                var s = new Settings();
                s.SelectFrame1 = "a30f0100";
                var log = new List<string>();
                var chain = new Chain(s, line => true, m => log.Add(m));
                chain.Start();
                chain.Tick(21000);
                Check("a server list that never arrives ends in a sentence", chain.Current == Chain.State.Stopped &&
                      chain.StopReason.Contains("server list never arrived"), chain.StopReason);
            }

            // the mouse: this build must contain no pointer control at all, and that is checkable
            try
            {
                var self = System.Reflection.Assembly.GetExecutingAssembly().Location;
                var text = System.Text.Encoding.ASCII.GetString(System.IO.File.ReadAllBytes(self));
                foreach (var banned in new[] { "mouse_event", "SetCursorPos", "MOUSEEVENTF_LEFTDOWN", "MOUSEEVENTF_LEFTUP", "MOUSEEVENTF_RIGHTDOWN" })
                    Check("no pointer control: the exe does not reference " + banned, text.IndexOf(banned, StringComparison.Ordinal) < 0,
                          text.IndexOf(banned, StringComparison.Ordinal) < 0 ? null : "it is referenced");
            }
            catch (Exception ex) { Check("no pointer control: the exe could be read", false, ex.Message); }

            Say("");
            Say(_failures == 0 ? "self test: all checks passed" : "self test: " + _failures + " check(s) failed");
            // a windowless exe has nowhere to print, so the verdict also goes to a file the runner reads
            try
            {
                var path = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "EsroHunt-selftest.txt");
                System.IO.File.WriteAllText(path, _report.ToString());
            }
            catch { }
            return _failures == 0 ? 0 : 1;
        }

        static byte[] Hex(string s)
        {
            var t = new StringBuilder();
            foreach (char c in s) if (Uri.IsHexDigit(c)) t.Append(c);
            var b = new byte[t.Length / 2];
            for (int i = 0; i < b.Length; i++) b[i] = Convert.ToByte(t.ToString().Substring(i * 2, 2), 16);
            return b;
        }
    }
}
