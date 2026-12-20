using System;
using System.Collections.Generic;
using System.Net.Sockets;

namespace EsroProbe
{
    /// <summary>One packet as it sits on the wire.</summary>
    class Frame
    {
        public ushort Opcode;
        public byte Count;
        public byte Crc;
        public bool Encrypted;
        public byte[] Content = new byte[0];

        public string Hex()
        {
            return Program.Hex(Content);
        }
    }

    /// <summary>
    /// A Silkroad connection: the security handshake, then encrypted packets.
    /// Every byte that goes out or comes in is handed to the logger.
    /// </summary>
    class SilkClient
    {
        readonly string _label;
        TcpClient _tcp;
        NetworkStream _ns;
        Blowfish _bf;
        Sec.Counter _counter;
        Sec.Checksum _checksum;
        bool _secured;
        Frame _pending;

        public string Remote { get; private set; }
        public bool HandshakeAccepted { get; private set; }
        public string HandshakeNote = "";

        public SilkClient(string label) { _label = label; }

        public bool Connect(string host, int port, int timeoutMs)
        {
            Remote = host + ":" + port;
            Program.Log("connecting to " + Remote);
            try
            {
                _tcp = new TcpClient();
                var ar = _tcp.BeginConnect(host, port, null, null);
                if (!ar.AsyncWaitHandle.WaitOne(timeoutMs))
                {
                    Program.Log("  the connect did not complete in " + timeoutMs + " ms");
                    return false;
                }
                _tcp.EndConnect(ar);
                _tcp.NoDelay = true;
                _tcp.ReceiveTimeout = timeoutMs;
                _ns = _tcp.GetStream();
                Program.Log("  connected");
                return true;
            }
            catch (Exception ex)
            {
                Program.Log("  the connect failed: " + ex.Message);
                return false;
            }
        }

        public void Close()
        {
            try { if (_ns != null) _ns.Close(); } catch { }
            try { if (_tcp != null) _tcp.Close(); } catch { }
        }

        // ------------------------------------------------------------------ raw io
        byte[] ReadExact(int n, int timeoutMs)
        {
            var buf = new byte[n];
            int got = 0;
            _tcp.ReceiveTimeout = timeoutMs;
            while (got < n)
            {
                int r = _ns.Read(buf, got, n - got);
                if (r <= 0) throw new Exception("the server closed after " + got + " of " + n + " bytes");
                got += r;
            }
            return buf;
        }

        /// <summary>Reads one frame, decrypting it when the encrypted bit is set.</summary>
        public Frame ReadFrame(int timeoutMs)
        {
            if (_pending != null)
            {
                var held = _pending;
                _pending = null;
                Program.Log(string.Format("  <- {0,-5} opcode 0x{1:x4} (held from the handshake) content {2} bytes {3}",
                    _label, held.Opcode, held.Content.Length, held.Hex()));
                return held;
            }
            var head = ReadExact(2, timeoutMs);
            ushort size = BitConverter.ToUInt16(head, 0);
            bool enc = (size & 0x8000) != 0;
            int contentSize = size & 0x7FFF;
            var f = new Frame { Encrypted = enc };
            if (enc)
            {
                if (_bf == null) throw new Exception("an encrypted frame arrived before the handshake finished");
                int cipherLen = FindEncryptedLength(contentSize + 4);
                var cipher = ReadExact(cipherLen, timeoutMs);
                var plain = _bf.Decrypt(cipher);
                f.Opcode = BitConverter.ToUInt16(plain, 0);
                f.Count = plain[2];
                f.Crc = plain[3];
                f.Content = Blowfish.Slice(plain, 4, Math.Min(contentSize, plain.Length - 4));
            }
            else
            {
                var body = ReadExact(contentSize + 4, timeoutMs);
                if (body.Length < 4) throw new Exception("a frame arrived with only " + body.Length + " bytes");
                f.Opcode = BitConverter.ToUInt16(body, 0);
                f.Count = body[2];
                f.Crc = body[3];
                f.Content = Blowfish.Slice(body, 4, body.Length - 4);
            }
            Program.Log(string.Format("  <- {0,-5} opcode 0x{1:x4} count 0x{2:x2} crc 0x{3:x2} content {4} bytes {5}",
                _label, f.Opcode, f.Count, f.Crc, f.Content.Length, f.Hex()));
            return f;
        }

        static int FindEncryptedLength(int given)
        {
            int rem = given % 8;
            return rem == 0 ? given : given + (8 - rem);
        }

        /// <summary>Sends one packet, encrypted once the handshake has finished.</summary>
        public void Send(ushort opcode, byte[] content)
        {
            if (content == null) content = new byte[0];
            byte[] wire;
            if (!_secured)
            {
                var plain = new byte[content.Length + 4];
                BitConverter.GetBytes(opcode).CopyTo(plain, 0);
                plain[2] = _counter.Next();
                plain[3] = 0;
                plain[3] = _checksum.Generate(plain);
                Buffer.BlockCopy(content, 0, plain, 4, content.Length);
                wire = new byte[plain.Length + 2];
                BitConverter.GetBytes((ushort)content.Length).CopyTo(wire, 0);
                Buffer.BlockCopy(plain, 0, wire, 2, plain.Length);
                Program.Log(string.Format("  -> {0,-5} opcode 0x{1:x4} count 0x{2:x2} crc 0x{3:x2} content {4} bytes {5}",
                    _label, opcode, plain[2], plain[3], content.Length, Program.Hex(content)));
            }
            else
            {
                int plainLen = content.Length + 4;
                int padded = FindEncryptedLength(plainLen);
                var plain = new byte[padded];
                BitConverter.GetBytes(opcode).CopyTo(plain, 0);
                plain[2] = _counter.Next();
                plain[3] = 0;
                var forCrc = Blowfish.Slice(plain, 0, plainLen);
                plain[3] = _checksum.Generate(forCrc);
                Buffer.BlockCopy(content, 0, plain, 4, content.Length);
                var cipher = _bf.Encrypt(plain);
                wire = new byte[cipher.Length + 2];
                BitConverter.GetBytes((ushort)(content.Length | 0x8000)).CopyTo(wire, 0);
                Buffer.BlockCopy(cipher, 0, wire, 2, cipher.Length);
                Program.Log(string.Format("  -> {0,-5} opcode 0x{1:x4} count 0x{2:x2} crc 0x{3:x2} content {4} bytes (encrypted) {5}",
                    _label, opcode, plain[2], plain[3], content.Length, Program.Hex(content)));
            }
            _ns.Write(wire, 0, wire.Length);
            _ns.Flush();
        }

        // ------------------------------------------------------------------ handshake
        /// <summary>The passive side of the handshake, step by step, printing each step.</summary>
        public bool Handshake(int timeoutMs)
        {
            Program.Log("");
            Program.Log("---- handshake with " + Remote);

            var init = ReadFrame(timeoutMs);
            if (init.Opcode != 0x5000)
            {
                HandshakeNote = "the first packet was not a security setup: opcode 0x" + init.Opcode.ToString("x4") + ", " + init.Content.Length + " bytes";
                Program.Log("  " + HandshakeNote);
                return false;
            }

            // the setup is built from the flag bits, so a shorter or longer one is read for
            // what it actually carries rather than refused on a fixed size
            byte flag = init.Content.Length > 0 ? init.Content[0] : (byte)0;
            int pos = 1;
            byte[] initialKey = null;
            uint countSeed = 0, crcSeed = 0;
            ulong hsSeed = 0;
            uint g = 0, p = 0, a = 0;
            if ((flag & 0x02) != 0 && init.Content.Length >= pos + 8) { initialKey = Blowfish.Slice(init.Content, pos, 8); pos += 8; }
            if ((flag & 0x04) != 0 && init.Content.Length >= pos + 8)
            {
                countSeed = BitConverter.ToUInt32(init.Content, pos); pos += 4;
                crcSeed = BitConverter.ToUInt32(init.Content, pos); pos += 4;
            }
            if ((flag & 0x08) != 0 && init.Content.Length >= pos + 8)
            {
                hsSeed = BitConverter.ToUInt64(init.Content, pos); pos += 8;
                int left = init.Content.Length - pos;
                if (left >= 12)
                {
                    g = BitConverter.ToUInt32(init.Content, pos);
                    p = BitConverter.ToUInt32(init.Content, pos + 4);
                    a = BitConverter.ToUInt32(init.Content, pos + 8);
                    pos += 12;
                }
                else if (left >= 8)
                {
                    g = BitConverter.ToUInt32(init.Content, pos);
                    p = BitConverter.ToUInt32(init.Content, pos + 4);
                    pos += 8;
                }
            }
            if ((flag & 0x08) == 0 || a == 0)
            {
                HandshakeNote = string.Format(
                    "the security setup carried flag 0x{0:x2} and {1} bytes: {2}. That is not a handshake this client can answer, because it did not bring a server public value.",
                    flag, init.Content.Length, init.Hex());
                Program.Log("  " + HandshakeNote);
                return false;
            }
            Program.Log(string.Format("  setup flag 0x{0:x2} count seed 0x{1:x8} crc seed 0x{2:x8} handshake seed 0x{3:x16}",
                flag, countSeed, crcSeed, hsSeed));
            Program.Log(string.Format("  generator 0x{0:x8} modulus 0x{1:x8} server public 0x{2:x8}", g, p, a));

            _counter = new Sec.Counter(countSeed);
            _checksum = new Sec.Checksum(crcSeed);

            uint priv;
            var rnd = new Random();
            do { priv = (uint)rnd.Next(1, int.MaxValue); } while (priv == 0);
            uint b, k;
            try
            {
                b = Sec.GPowXModP(p, priv, g);
                k = Sec.GPowXModP(p, priv, a);
            }
            catch (Exception ex)
            {
                HandshakeNote = "the group values from the server could not be used: " + ex.Message;
                Program.Log("  " + HandshakeNote);
                return false;
            }

            ulong clientKey = Sec.TransformKey(Sec.ToU64(a, b), k, (byte)((k & 0xFF) & 0x03));
            var hsBlowfish = Sec.FromInt(clientKey);
            ulong challenge = Sec.TransformKey(Sec.ToU64(b, a), k, (byte)((b & 0xFF) & 0x07));
            var encChallenge = hsBlowfish.EncryptBlock(U64(challenge));

            var answer = new byte[12];
            BitConverter.GetBytes(b).CopyTo(answer, 0);
            Buffer.BlockCopy(encChallenge, 0, answer, 4, 8);
            Send(0x5000, answer);

            // his own client sends the accept straight after the answer, without waiting for the
            // challenge, so this does the same: the two frames go out back to back
            Send(0x9000, new byte[0]);
            Program.Log("  both handshake frames are out, as his own client sends them");

            Frame reply = null;
            try { reply = ReadFrame(4000); }
            catch (Exception ex)
            {
                HandshakeNote = "the server reset or closed right after our two handshake frames (" + ex.Message + ")";
                Program.Log("  REFUSED: " + HandshakeNote);
                return false;
            }

            if (reply.Opcode == 0x5000 && reply.Content.Length >= 9)
            {
                ulong expected = Sec.TransformKey(Sec.ToU64(a, b), k, (byte)((a & 0xFF) & 0x07));
                var encExpected = hsBlowfish.EncryptBlock(U64(expected));
                bool ok = true;
                for (int i = 0; i < 8; i++) if (encExpected[i] != reply.Content[i + 1]) ok = false;
                Program.Log("  the server's challenge matches our key exchange: " + (ok ? "YES" : "NO"));
            }
            else
            {
                // not a challenge: the server moved on, which is also an acceptance. hold the
                // frame so the caller reads it in its proper order.
                Program.Log("  the server did not send a challenge, it sent opcode 0x" + reply.Opcode.ToString("x4") + " instead, which means it accepted us");
                _pending = reply;
            }

            ulong finalKey = Sec.TransformKey(hsSeed, k, 3);
            _bf = Sec.FromInt(finalKey);
            _secured = true;
            HandshakeAccepted = true;
            Program.Log("  handshake finished, the session key is in place");
            return true;
        }

        static byte[] U64(ulong v)
        {
            var b = new byte[8];
            for (int i = 0; i < 8; i++) b[i] = (byte)((v >> (8 * i)) & 0xFF);
            return b;
        }
    }
}
