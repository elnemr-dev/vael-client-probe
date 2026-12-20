using System;
using System.Collections.Generic;
using System.Text;

namespace EsroHunt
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
        public static uint DiscreteLog(uint g, uint p, uint target, int maxSteps, int budgetMs = 60000)
        {
            if (p < 2) return 0;
            uint a = g % p, b = target % p;
            if (b == 1) return 0;
            // This server's modulus is usually composite and the base shares a factor with it, so
            // the base cannot be inverted and a giant-step table cannot be built. Walk the powers
            // instead: the exponent this server picks is small, which is the whole reason the
            // session can be read at all. The cap keeps a bad connection from stalling the relay.
            ulong cur = a;
            int cap = maxSteps > 0 ? maxSteps : (1 << 27);
            var clock = System.Diagnostics.Stopwatch.StartNew();
            for (int x = 1; x <= cap; x++)
            {
                if ((uint)cur == b) return (uint)x;
                cur = (cur * a) % p;
                if ((x & 0xFFFF) == 0 && clock.ElapsedMilliseconds > budgetMs) return 0;
            }
            return 0;
        }

        static uint Gcd(uint a, uint b)
        {
            while (b != 0) { uint t = a % b; a = b; b = t; }
            return a;
        }

        static long ModInverse(long a, long m)
        {
            long t = 0, newT = 1, r = m, newR = ((a % m) + m) % m;
            while (newR != 0)
            {
                long q = r / newR;
                long tmp = t - q * newT; t = newT; newT = tmp;
                tmp = r - q * newR; r = newR; newR = tmp;
            }
            if (r != 1) return -1;
            if (t < 0) t += m;
            return t;
        }

        static uint BabyStepGiantStep(uint g, uint p, uint h)
        {
            if (p < 2) return 0;
            uint m = (uint)Math.Ceiling(Math.Sqrt(p));
            if (m == 0) m = 1;
            var table = new Dictionary<uint, uint>();
            ulong e = 1;
            for (uint j = 0; j < m; j++)
            {
                if (!table.ContainsKey((uint)e)) table[(uint)e] = j;
                e = (e * g) % p;
            }
            ulong gm = ModPow(g, m, p);
            long inv = ModInverse((long)gm, p);
            if (inv < 0) return 0;
            ulong gamma = h % p;
            for (uint i = 0; i <= m; i++)
            {
                uint key = (uint)gamma;
                if (table.ContainsKey(key))
                {
                    ulong x = (ulong)i * m + table[key];
                    if (x < p) return (uint)x;
                }
                gamma = (gamma * (ulong)inv) % p;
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
            public string Layout = "";
            public Blowfish Cipher;

            public static Session Recover(Setup setup, byte[] clientAnswer, int budgetMs = 60000)
            {
                var s = new Session { Setup = setup };
                if (setup == null || !setup.Complete) { s.Note = "the security setup was not complete"; return s; }
                if (clientAnswer == null || clientAnswer.Length < 8) { s.Note = "the client's answer was shorter than eight bytes"; return s; }

                // The reference layout is public then key, and the three group values in the order
                // the setup carries them. This server has already disagreed with the reference once,
                // so every arrangement is tried and the one that verifies is the one that is used.
                var orders = new[] { 0, 1, 2, 3, 4, 5 };
                foreach (int order in orders)
                {
                    uint g, p, a;
                    Assign(setup, order, out g, out p, out a);
                    if (p < 2 || a == 0) continue;
                    for (int pubOff = 0; pubOff + 4 <= clientAnswer.Length; pubOff++)
                    {
                        uint bPub = BitConverter.ToUInt32(clientAnswer, pubOff);
                        if (bPub == 0 || bPub >= p) continue;
                        uint x = DiscreteLog(g, p, a, 1 << 27, budgetMs);
                        if (x == 0) continue;
                        uint shared = ModPow(bPub, x, p);
                        for (int keyOff = 0; keyOff + 8 <= clientAnswer.Length; keyOff++)
                        {
                            if (keyOff == pubOff) continue;
                            ulong encKey = BitConverter.ToUInt64(clientAnswer, keyOff);
                            var pairs = new[] { Sec.ToU64(bPub, a), Sec.ToU64(a, bPub) };
                            foreach (var pair in pairs)
                            {
                                for (byte kb = 0; kb < 8; kb++)
                                {
                                    ulong candidate = Sec.TransformKey(pair, shared, kb);
                                    byte[] plain;
                                    try { plain = Sec.FromInt(candidate).Decrypt(BitConverter.GetBytes(encKey)); }
                                    catch { continue; }
                                    if (plain == null || plain.Length < 8) continue;
                                    ulong pv = BitConverter.ToUInt64(plain, 0);
                                    foreach (var pair2 in pairs)
                                    {
                                        for (byte t = 0; t < 8; t++)
                                        {
                                            if (pv != Sec.TransformKey(pair2, shared, t)) continue;
                                            s.ClientPublic = bPub;
                                            s.ClientKey = pv;
                                            s.Shared = shared;
                                            s.Recovered = true;
                                            s.FinalKey = Sec.TransformKey(setup.HandshakeSeed, shared, 3);
                                            s.Cipher = Sec.FromInt(s.FinalKey);
                                            s.Layout = string.Format("group values taken as {0}, client public at byte {1}, key at byte {2}, key byte 0x{3:x2}, signature byte 0x{4:x2}",
                                                order == 0 ? "generator, modulus, public" : "arrangement " + order, pubOff, keyOff, kb, t);
                                            s.Note = "the key exchange was recovered and checked against the client's own signature (" + s.Layout + ")";
                                            return s;
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                s.Note = "the client's signature could not be matched by any arrangement of the values in the setup and the answer, so this server's handshake differs from the reference in a way we have not seen yet";
                return s;
            }

            static void Assign(Setup setup, int order, out uint g, out uint p, out uint a)
            {
                uint[] v = { setup.G, setup.P, setup.A };
                int[] idx;
                switch (order)
                {
                    case 0: idx = new[] { 0, 1, 2 }; break;
                    case 1: idx = new[] { 0, 2, 1 }; break;
                    case 2: idx = new[] { 1, 0, 2 }; break;
                    case 3: idx = new[] { 1, 2, 0 }; break;
                    case 4: idx = new[] { 2, 0, 1 }; break;
                    default: idx = new[] { 2, 1, 0 }; break;
                }
                g = v[idx[0]]; p = v[idx[1]]; a = v[idx[2]];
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
