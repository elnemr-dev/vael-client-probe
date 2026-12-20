using System;
using System.Collections.Generic;
using System.Text;

namespace EsroRecord
{
    /// <summary>One frame of the game protocol.</summary>
    class SilkFrame
    {
        public int Index;
        public bool FromClient;
        public double At;
        public ushort Opcode;
        public int Length;
        public bool Encrypted;
        public bool Decrypted;
        public byte[] Payload = new byte[0];
        public bool Sensitive;

        public string PayloadHex(int max)
        {
            var sb = new StringBuilder();
            int n = Math.Min(Payload.Length, max);
            for (int i = 0; i < n; i++)
            {
                if (i > 0) sb.Append(' ');
                sb.Append(Payload[i].ToString("x2"));
            }
            if (Payload.Length > n) sb.Append(" ...");
            return sb.ToString();
        }
    }

    /// <summary>
    /// The wire rules, as proven against his own client's packets: a frame is a u16 length, a u16
    /// opcode, a count byte, a crc byte and then that many payload bytes. Once the handshake has
    /// run, a frame whose length has the top bit set carries the opcode, count, crc and payload
    /// encrypted together in a block padded to eight bytes.
    /// </summary>
    static class Silk
    {
        public static int FindEncryptedLength(int given)
        {
            int rem = given % 8;
            return rem == 0 ? given : given + (8 - rem);
        }

        /// <summary>Reads every frame out of one direction of a connection.</summary>
        public static List<SilkFrame> Frames(byte[] stream, bool fromClient, List<string> notes, double[] times = null)
        {
            var list = new List<SilkFrame>();
            int pos = 0;
            while (pos + 2 <= stream.Length)
            {
                ushort size = BitConverter.ToUInt16(stream, pos);
                bool enc = (size & 0x8000) != 0;
                int content = size & 0x7FFF;
                int need = enc ? 2 + FindEncryptedLength(content + 4) : 2 + 4 + content;
                if (pos + need > stream.Length)
                {
                    notes.Add("a frame at byte " + pos + " says it needs " + need + " bytes but only " +
                              (stream.Length - pos) + " are left; the rest of this stream is not frames");
                    break;
                }
                var f = new SilkFrame { FromClient = fromClient, Encrypted = enc, Length = need };
                if (times != null && pos < times.Length) f.At = times[pos];
                if (enc)
                {
                    int blockLen = FindEncryptedLength(content + 4);
                    f.Payload = new byte[blockLen];
                    Buffer.BlockCopy(stream, pos + 2, f.Payload, 0, blockLen);
                    f.Opcode = 0;
                }
                else
                {
                    f.Opcode = BitConverter.ToUInt16(stream, pos + 2);
                    f.Payload = new byte[content];
                    if (content > 0) Buffer.BlockCopy(stream, pos + 6, f.Payload, 0, content);
                }
                list.Add(f);
                pos += need;
            }
            return list;
        }

        /// <summary>
        /// The server's security setup: flag, key, count seed, crc seed, handshake seed, then the
        /// three group values. The flag decides which of those are present.
        /// </summary>
        public class Setup
        {
            public byte Flag;
            public byte[] InitialKey;
            public uint CountSeed, CrcSeed;
            public ulong HandshakeSeed;
            public uint G, P, A;
            public bool Complete;

            public static Setup Parse(byte[] payload)
            {
                var s = new Setup();
                if (payload == null || payload.Length < 1) return s;
                s.Flag = payload[0];
                int pos = 1;
                if ((s.Flag & 0x02) != 0 && payload.Length >= pos + 8) { s.InitialKey = new byte[8]; Buffer.BlockCopy(payload, pos, s.InitialKey, 0, 8); pos += 8; }
                if ((s.Flag & 0x04) != 0 && payload.Length >= pos + 8) { s.CountSeed = BitConverter.ToUInt32(payload, pos); s.CrcSeed = BitConverter.ToUInt32(payload, pos + 4); pos += 8; }
                if ((s.Flag & 0x08) != 0 && payload.Length >= pos + 8)
                {
                    s.HandshakeSeed = BitConverter.ToUInt64(payload, pos); pos += 8;
                    if (payload.Length >= pos + 12)
                    {
                        s.G = BitConverter.ToUInt32(payload, pos);
                        s.P = BitConverter.ToUInt32(payload, pos + 4);
                        s.A = BitConverter.ToUInt32(payload, pos + 8);
                        s.Complete = s.P >= 2 && s.A != 0;
                    }
                }
                return s;
            }
        }

        /// <summary>
        /// Recovers the client's private exponent from its public value. The modulus is small - the
        /// server picks it per connection below 2^31 - so the discrete log is a minute's work, not a
        /// research project. This is what lets the whole session be read instead of guessed at.
        /// </summary>
        public static uint DiscreteLog(uint g, uint p, uint target, int maxSteps)
        {
            if (p < 2) return 0;
            uint m = (uint)Math.Ceiling(Math.Sqrt(p));
            var table = new Dictionary<uint, uint>();
            ulong e = 1;
            for (uint j = 0; j < m; j++)
            {
                if (!table.ContainsKey((uint)e)) table[(uint)e] = j;
                e = (e * g) % p;
            }
            // g^-m mod p, by Fermat
            ulong gm = ModPow(g, m, p);
            ulong factor = ModPow((uint)gm, p - 2, p);
            ulong gamma = target % p;
            for (uint i = 0; i <= m && i <= maxSteps; i++)
            {
                uint key = (uint)gamma;
                if (table.ContainsKey(key))
                {
                    ulong x = (ulong)i * m + table[key];
                    if (x < p) return (uint)x;
                }
                gamma = (gamma * factor) % p;
            }
            return 0;
        }

        public static uint ModPow(uint b, ulong e, uint m)
        {
            ulong r = 1, x = b % m;
            while (e > 0)
            {
                if ((e & 1) != 0) r = (r * x) % m;
                x = (x * x) % m;
                e >>= 1;
            }
            return (uint)r;
        }

        /// <summary>Everything needed to read a connection: the setup, the client's answer, the key.</summary>
        public class Session
        {
            public Setup Setup;
            public uint ClientPublic;
            public ulong ClientKey;
            public uint Shared;
            public ulong FinalKey;
            public bool Recovered;
            public string Note = "";
            public Blowfish Cipher;

            public static Session Recover(Setup setup, byte[] clientAnswer)
            {
                var s = new Session { Setup = setup };
                if (setup == null || !setup.Complete) { s.Note = "the security setup was not complete"; return s; }
                if (clientAnswer == null || clientAnswer.Length < 12) { s.Note = "the client's answer was shorter than twelve bytes"; return s; }
                s.ClientPublic = BitConverter.ToUInt32(clientAnswer, 0);
                s.ClientKey = BitConverter.ToUInt64(clientAnswer, 4);
                uint b = DiscreteLog(setup.G, setup.P, s.ClientPublic, 1 << 22);
                if (b == 0) { s.Note = "the client's private value could not be recovered from this connection"; return s; }
                s.Shared = ModPow(setup.A, b, setup.P);
                var key = Sec.TransformKey(Sec.ToU64(setup.A, s.ClientPublic), s.Shared, (byte)((s.Shared & 0xFF) & 0x03));
                var bf = Sec.FromInt(key);
                var plain = bf.DecryptBlock(U64(s.ClientKey));
                ulong got = BitConverter.ToUInt64(plain, 0);
                ulong want = Sec.TransformKey(Sec.ToU64(s.ClientPublic, setup.A), s.Shared, (byte)((s.ClientPublic & 0xFF) & 0x07));
                s.Recovered = got == want;
                s.FinalKey = Sec.TransformKey(setup.HandshakeSeed, s.Shared, 3);
                s.Cipher = Sec.FromInt(s.FinalKey);
                s.Note = s.Recovered
                    ? "the key exchange was recovered and checked against the client's own signature"
                    : "the client's signature did not match, so the recovered key is not trustworthy";
                return s;
            }

            public bool TryDecrypt(SilkFrame f)
            {
                if (Cipher == null) return false;
                var plain = Cipher.Decrypt(f.Payload);
                if (plain.Length < 4) return false;
                f.Opcode = BitConverter.ToUInt16(plain, 0);
                int content = plain.Length - 4;
                var body = new byte[content];
                Buffer.BlockCopy(plain, 4, body, 0, content);
                f.Payload = body;
                f.Decrypted = true;
                return true;
            }
        }

        static byte[] U64(ulong v)
        {
            var b = new byte[8];
            for (int i = 0; i < 8; i++) b[i] = (byte)((v >> (8 * i)) & 0xFF);
            return b;
        }
    }
}
