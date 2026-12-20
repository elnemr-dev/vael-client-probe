using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace EsroRecord
{
    /// <summary>
    /// The checks that can be run without Windows and without a game: framing across split
    /// segments and retransmissions, garbage tails, empty streams, flow mapping with several
    /// connections, the handshake key recovery, and the report's size cap.
    /// </summary>
    static class Checks
    {
        static int _failed;

        static void Check(string name, bool ok, string detail)
        {
            if (!ok) _failed++;
            Program.Log(string.Format("  {0,-62} {1}{2}", name, ok ? "PASS" : "FAIL", ok ? "" : "  <- " + detail));
        }

        static byte[] Frame(ushort opcode, byte[] payload)
        {
            var b = new byte[6 + payload.Length];
            BitConverter.GetBytes((ushort)payload.Length).CopyTo(b, 0);
            BitConverter.GetBytes(opcode).CopyTo(b, 2);
            b[4] = 0x11; b[5] = 0x22;
            Buffer.BlockCopy(payload, 0, b, 6, payload.Length);
            return b;
        }

        static byte[] Cat(params byte[][] parts)
        {
            var ms = new MemoryStream();
            foreach (var p in parts) ms.Write(p, 0, p.Length);
            return ms.ToArray();
        }

        public static string Run()
        {
            Program.Log("---- self test (everything here runs without Windows and without a game)");

            // A. a frame split across two segments, with a retransmission in the middle
            var f1 = Frame(0x2002, new byte[0]);
            var f2 = Frame(0x7021, new byte[] { 1, 2, 3, 4, 5, 6, 7, 8, 9 });
            var f3 = Frame(0x30d0, new byte[] { 9, 8, 7, 6, 5, 4, 3, 2, 1, 0, 1, 2 });
            var stream = Cat(f1, f2, f3);
            var segs = new List<Packet>
            {
                new Packet { Seq = 1000, Payload = Sub(stream, 0, 10), Time = DateTime.Now },
                new Packet { Seq = 1010, Payload = Sub(stream, 10, 15), Time = DateTime.Now },
                new Packet { Seq = 1010, Payload = Sub(stream, 10, 15), Time = DateTime.Now },  // retransmission
                new Packet { Seq = 1025, Payload = Sub(stream, 25, stream.Length - 25), Time = DateTime.Now }
            };
            double[] times;
            var joined = JoinForTest(segs, out times);
            Check("a split frame and a retransmission rebuild the stream exactly",
                Same(joined, stream), "the rebuilt stream differs from the original");

            var notes = new List<string>();
            var frames = Silk.Frames(joined, true, notes);
            Check("the split frame comes out once, whole, in the right order",
                frames.Count == 3 && frames[0].Opcode == 0x2002 && frames[1].Opcode == 0x7021 &&
                frames[1].Payload.Length == 9 && frames[1].Payload[8] == 9 && frames[2].Opcode == 0x30d0,
                "got " + frames.Count + " frames: " + (frames.Count > 1 ? frames[1].Opcode.ToString("x4") + "/" + frames[1].Payload.Length : "-"));

            // B. a garbage tail must be named, not printed as a frame
            var withGarbage = Cat(stream, new byte[] { 0xff, 0xff, 0x01, 0x02, 0x03 });
            var notes2 = new List<string>();
            var frames2 = Silk.Frames(withGarbage, true, notes2);
            Check("a stream that stops being frames is reported, not guessed at",
                frames2.Count == 3 && notes2.Count == 1, "frames " + frames2.Count + ", notes " + notes2.Count);

            // C. nothing at all
            var notes3 = new List<string>();
            var frames3 = Silk.Frames(new byte[0], true, notes3);
            Check("an empty stream gives no frames and no crash", frames3.Count == 0 && notes3.Count == 0, "got " + frames3.Count);

            // D. several connections, one of them 443, and one unrelated
            var conns = new List<Program.Conn>
            {
                new Program.Conn { LocalPort = 50000, RemoteIp = "51.254.3.210", RemotePort = 18017 },
                new Program.Conn { LocalPort = 50001, RemoteIp = "142.250.1.1", RemotePort = 443 },
                new Program.Conn { LocalPort = 50002, RemoteIp = "1.2.3.4", RemotePort = 9999 }
            };
            var packets = new List<Packet>
            {
                new Packet { SrcIp = "10.0.0.5", SrcPort = 50000, DstIp = "51.254.3.210", DstPort = 18017, Payload = new byte[] { 1 }, Seq = 1 },
                new Packet { SrcIp = "51.254.3.210", SrcPort = 18017, DstIp = "10.0.0.5", DstPort = 50000, Payload = new byte[] { 2 }, Seq = 1 },
                new Packet { SrcIp = "10.0.0.5", SrcPort = 50001, DstIp = "142.250.1.1", DstPort = 443, Payload = new byte[] { 3 }, Seq = 1 },
                new Packet { SrcIp = "10.0.0.5", SrcPort = 50002, DstIp = "1.2.3.4", DstPort = 9999, Payload = new byte[] { 4 }, Seq = 1 },
                new Packet { SrcIp = "10.0.0.5", SrcPort = 50003, DstIp = "8.8.8.8", DstPort = 53, Payload = new byte[] { 5 }, Seq = 1 }
            };
            var kept = FilterForTest(packets, conns);
            Check("every one of the process's connections is kept, and nothing else is",
                kept.Count == 4, "kept " + kept.Count + " of 5, expected 4");

            // E. the handshake key can be recovered from the capture alone
            uint p = 2147483647, g = 5;
            uint x = 123456789, b = 987654321;
            uint A = Silk.ModPow(g, x, p);
            uint B = Silk.ModPow(g, b, p);
            uint K = Silk.ModPow(A, b, p);
            ulong seed = 0x0123456789abcdefUL;
            var key = Sec.TransformKey(Sec.ToU64(A, B), K, (byte)((K & 0xFF) & 0x03));
            var bf = Sec.FromInt(key);
            ulong expected = Sec.TransformKey(Sec.ToU64(B, A), K, (byte)((B & 0xFF) & 0x07));
            var enc = bf.EncryptBlock(U64(expected));
            var answer = new byte[12];
            BitConverter.GetBytes(B).CopyTo(answer, 0);
            Buffer.BlockCopy(enc, 0, answer, 4, 8);

            var setup = new Silk.Setup { Flag = 0x0E, CountSeed = 0x80, CrcSeed = 0xf3, HandshakeSeed = seed, G = g, P = p, A = A, Complete = true };
            var session = Silk.Session.Recover(setup, answer);
            Check("the client's private value is recovered from its public value", session.Recovered, session.Note);

            ulong wantFinal = Sec.TransformKey(seed, K, 3);
            Check("the session key matches the one the two ends agreed on", session.FinalKey == wantFinal,
                "got " + session.FinalKey.ToString("x16") + " want " + wantFinal.ToString("x16"));

            var plainFrame = Frame(0x7074, new byte[] { 0xaa, 0xbb, 0xcc, 0xdd });
            int padded = Silk.FindEncryptedLength(plainFrame.Length - 2);
            var block = new byte[padded];
            Buffer.BlockCopy(plainFrame, 2, block, 0, Math.Min(block.Length, plainFrame.Length - 2));
            var cipher = session.Cipher.Encrypt(block);
            var wire = new byte[2 + cipher.Length];
            BitConverter.GetBytes((ushort)((plainFrame.Length - 6) | 0x8000)).CopyTo(wire, 0);
            Buffer.BlockCopy(cipher, 0, wire, 2, cipher.Length);
            var encFrames = Silk.Frames(wire, true, new List<string>());
            bool decOk = encFrames.Count == 1 && encFrames[0].Encrypted && session.TryDecrypt(encFrames[0]) &&
                         encFrames[0].Opcode == 0x7074 && encFrames[0].Payload.Length >= 4 && encFrames[0].Payload[0] == 0xaa;
            Check("an encrypted frame is read back to its real opcode and payload", decOk,
                encFrames.Count == 1 ? "opcode 0x" + encFrames[0].Opcode.ToString("x4") : "no frame");

            // F. the report size cap
            var big = new string('x', 300000);
            var cut = Program.CutForTest(big, 56000);
            Check("a large report is cut for the paste and stays under the limit", cut.Length <= 56100,
                "cut length " + cut.Length);

            Program.Log(_failed == 0 ? "  all checks passed" : "  " + _failed + " CHECK(S) FAILED");
            return _failed == 0 ? "SELFTEST PASSED" : "SELFTEST FAILED " + _failed;
        }

        static byte[] Sub(byte[] all, int off, int len)
        {
            var b = new byte[len];
            Buffer.BlockCopy(all, off, b, 0, len);
            return b;
        }

        static bool Same(byte[] a, byte[] b)
        {
            if (a.Length != b.Length) return false;
            for (int i = 0; i < a.Length; i++) if (a[i] != b[i]) return false;
            return true;
        }

        static byte[] U64(ulong v)
        {
            var b = new byte[8];
            for (int i = 0; i < 8; i++) b[i] = (byte)((v >> (8 * i)) & 0xFF);
            return b;
        }

        // thin wrappers so the checks use the same code the run uses
        static byte[] JoinForTest(List<Packet> segs, out double[] times) { return Program.JoinForTest(segs, out times); }
        static List<Packet> FilterForTest(List<Packet> packets, List<Program.Conn> conns) { return Program.FilterForTest(packets, conns); }
    }
}
