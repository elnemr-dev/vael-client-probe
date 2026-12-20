using System;

namespace EsroRecord
{
    /// <summary>Blowfish with little-endian words, which is what Silkroad uses.</summary>
    class Blowfish
    {
        readonly uint[] p = new uint[18];
        readonly uint[][] s = new uint[4][];

        public Blowfish(byte[] key)
        {
            Array.Copy(Tables.P, p, 18);
            s[0] = (uint[])Tables.S0.Clone();
            s[1] = (uint[])Tables.S1.Clone();
            s[2] = (uint[])Tables.S2.Clone();
            s[3] = (uint[])Tables.S3.Clone();

            int nwords = key.Length / 4;
            if (nwords == 0) nwords = 1;
            var words = new uint[nwords];
            for (int i = 0; i < nwords; i++)
            {
                uint w = 0;
                for (int b = 0; b < 4; b++)
                {
                    int idx = i * 4 + b;
                    if (idx < key.Length) w |= (uint)key[idx] << (8 * b);
                }
                words[i] = w;
            }
            int j = 0;
            for (int i = 0; i < 18; i++) { p[i] ^= words[j]; j = (j + 1) % words.Length; }

            uint l = 0, r = 0;
            for (int i = 0; i < 18; i += 2) { EncryptWords(ref l, ref r); p[i] = l; p[i + 1] = r; }
            for (int box = 0; box < 4; box++)
                for (int i = 0; i < 256; i += 2) { EncryptWords(ref l, ref r); s[box][i] = l; s[box][i + 1] = r; }
        }

        uint F(uint x)
        {
            unchecked
            {
                return (((s[0][(x >> 24) & 0xFF] + s[1][(x >> 16) & 0xFF]) ^ s[2][(x >> 8) & 0xFF]) + s[3][x & 0xFF]);
            }
        }

        void EncryptWords(ref uint l, ref uint r)
        {
            unchecked
            {
                for (int i = 0; i < 16; i++)
                {
                    l ^= p[i];
                    r ^= F(l);
                    uint t = l; l = r; r = t;
                }
                uint t2 = l; l = r; r = t2;
                r ^= p[16];
                l ^= p[17];
            }
        }

        void DecryptWords(ref uint l, ref uint r)
        {
            unchecked
            {
                for (int i = 17; i > 1; i--)
                {
                    l ^= p[i];
                    r ^= F(l);
                    uint t = l; l = r; r = t;
                }
                uint t2 = l; l = r; r = t2;
                r ^= p[1];
                l ^= p[0];
            }
        }

        public byte[] EncryptBlock(byte[] data)
        {
            uint l = BitConverter.ToUInt32(data, 0);
            uint r = BitConverter.ToUInt32(data, 4);
            EncryptWords(ref l, ref r);
            var o = new byte[8];
            Buffer.BlockCopy(BitConverter.GetBytes(l), 0, o, 0, 4);
            Buffer.BlockCopy(BitConverter.GetBytes(r), 0, o, 4, 4);
            return o;
        }

        public byte[] DecryptBlock(byte[] data)
        {
            uint l = BitConverter.ToUInt32(data, 0);
            uint r = BitConverter.ToUInt32(data, 4);
            DecryptWords(ref l, ref r);
            var o = new byte[8];
            Buffer.BlockCopy(BitConverter.GetBytes(l), 0, o, 0, 4);
            Buffer.BlockCopy(BitConverter.GetBytes(r), 0, o, 4, 4);
            return o;
        }

        public byte[] Encrypt(byte[] data)
        {
            var o = new byte[data.Length];
            for (int i = 0; i + 8 <= data.Length; i += 8)
                Buffer.BlockCopy(EncryptBlock(Slice(data, i, 8)), 0, o, i, 8);
            return o;
        }

        public byte[] Decrypt(byte[] data)
        {
            var o = new byte[data.Length];
            for (int i = 0; i + 8 <= data.Length; i += 8)
                Buffer.BlockCopy(DecryptBlock(Slice(data, i, 8)), 0, o, i, 8);
            return o;
        }

        public static byte[] Slice(byte[] data, int offset, int length)
        {
            var o = new byte[length];
            Buffer.BlockCopy(data, offset, o, 0, length);
            return o;
        }
    }

    /// <summary>The handshake maths, the count byte and the crc, exactly as the reference does them.</summary>
    static class Sec
    {
        static uint[] _table;

        public static Blowfish FromInt(ulong key)
        {
            var b = new byte[8];
            for (int i = 0; i < 8; i++) b[i] = (byte)((key >> (8 * i)) & 0xFF);
            return new Blowfish(b);
        }

        public static ulong ToU64(uint low, uint high)
        {
            return ((ulong)high << 32) | low;
        }

        public static ulong TransformKey(ulong val, uint key, byte keyByte)
        {
            var b = new byte[8];
            for (int i = 0; i < 8; i++) b[i] = (byte)((val >> (8 * i)) & 0xFF);
            byte loLo = (byte)(key & 0xFF), hiLo = (byte)((key >> 8) & 0xFF);
            byte loHi = (byte)((key >> 16) & 0xFF), hiHi = (byte)((key >> 24) & 0xFF);
            unchecked
            {
                b[0] ^= (byte)(b[0] + loLo + keyByte);
                b[1] ^= (byte)(b[1] + hiLo + keyByte);
                b[2] ^= (byte)(b[2] + loHi + keyByte);
                b[3] ^= (byte)(b[3] + hiHi + keyByte);
                b[4] ^= (byte)(b[4] + loLo + keyByte);
                b[5] ^= (byte)(b[5] + hiLo + keyByte);
                b[6] ^= (byte)(b[6] + loHi + keyByte);
                b[7] ^= (byte)(b[7] + hiHi + keyByte);
            }
            ulong o = 0;
            for (int i = 7; i >= 0; i--) o = (o << 8) | b[i];
            return o;
        }

        public static uint GPowXModP(uint p, uint x, uint g)
        {
            if (p < 2) throw new ArgumentException("modulus below 2");
            ulong current = 1, mult = g % p;
            uint e = x;
            while (e != 0)
            {
                if ((e & 1) != 0) current = (mult * current) % p;
                e >>= 1;
                mult = (mult * mult) % p;
            }
            return (uint)current;
        }

        static uint GenerateValue(uint value)
        {
            unchecked
            {
                for (int i = 0; i < 32; i++)
                {
                    uint v = value;
                    v = (v >> 2) ^ value;
                    v = (v >> 2) ^ value;
                    v = (v >> 1) ^ value;
                    v = (v >> 1) ^ value;
                    v = (v >> 1) ^ value;
                    value = ((value >> 1) | ((value & 1) << 31)) & 0xFFFFFFFEu | (v & 1);
                }
                return value;
            }
        }

        public class Counter
        {
            readonly byte[] seeds = new byte[3];

            public Counter(uint seed)
            {
                uint m1 = GenerateValue(seed);
                uint m2 = GenerateValue(m1);
                uint m3 = GenerateValue(m2);
                uint m4 = GenerateValue(m3);
                byte b1 = (byte)((m1 & 0xFF) ^ (m2 & 0xFF));
                if (b1 == 0) b1 = 1;
                byte b2 = (byte)((m3 & 0xFF) ^ (m4 & 0xFF));
                if (b2 == 0) b2 = 1;
                seeds[0] = (byte)(b1 ^ b2);
                seeds[1] = b1;
                seeds[2] = b2;
            }

            public byte Next()
            {
                unchecked
                {
                    byte value = (byte)(seeds[2] * ((~seeds[0] & 0xFF) + seeds[1]));
                    seeds[0] = (byte)(value ^ (value >> 4));
                    return seeds[0];
                }
            }
        }

        public class Checksum
        {
            readonly int seed;

            public Checksum(uint crcSeed)
            {
                seed = (int)(crcSeed & 0xFF) << 8;
            }

            static uint[] Table()
            {
                if (_table != null) return _table;
                var t = new uint[256 * 256];
                int i = 0;
                unchecked
                {
                    foreach (uint edx in Tables.BASE)
                    {
                        for (int ecx = 0; ecx < 256; ecx++)
                        {
                            uint eax = (uint)(ecx >> 1);
                            if ((ecx & 1) != 0) eax ^= edx;
                            for (int k = 0; k < 7; k++)
                            {
                                if ((eax & 1) != 0) eax = (eax >> 1) ^ edx;
                                else eax >>= 1;
                            }
                            t[i++] = eax;
                        }
                    }
                }
                _table = t;
                return _table;
            }

            public byte Generate(byte[] data)
            {
                var table = Table();
                uint current = 0xFFFFFFFF;
                unchecked
                {
                    foreach (byte value in data)
                    {
                        int index = seed + ((value ^ (byte)current) & 0xFF);
                        current = (current >> 8) ^ table[index & 0xFFFF];
                    }
                }
                return (byte)((current >> 24 & 0xFF) + (current >> 16 & 0xFF) + (current >> 8 & 0xFF) + (current & 0xFF));
            }
        }
    }
}
