using System;

namespace EsroPk2
{
    // Blowfish with a switchable word order. The Silkroad pk2 cipher is the little-endian
    // variant; the switch lets the tool try both and report which one made sense of the data
    // rather than trusting a guess.
    class Cipher
    {
        readonly uint[] P;
        readonly uint[][] S;
        readonly bool le;      // word order of the data blocks
        readonly bool keyLe;   // word order used when folding the key into P

        public Cipher(byte[] key, bool blockLittleEndian, bool keyLittleEndian)
        {
            le = blockLittleEndian;
            keyLe = keyLittleEndian;
            P = (uint[])Tables.P.Clone();
            S = new uint[4][];
            S[0] = (uint[])Tables.S0.Clone();
            S[1] = (uint[])Tables.S1.Clone();
            S[2] = (uint[])Tables.S2.Clone();
            S[3] = (uint[])Tables.S3.Clone();

            int k = 0;
            for (int i = 0; i < 18; i++)
            {
                uint word = 0;
                for (int b = 0; b < 4; b++)
                {
                    byte by = key[k % key.Length];
                    k++;
                    if (keyLe) word |= (uint)by << (8 * b);
                    else word = (word << 8) | by;
                }
                P[i] ^= word;
            }

            uint l = 0, r = 0;
            for (int i = 0; i < 18; i += 2)
            {
                EncryptWords(ref l, ref r);
                P[i] = l; P[i + 1] = r;
            }
            for (int s = 0; s < 4; s++)
            {
                for (int i = 0; i < 256; i += 2)
                {
                    EncryptWords(ref l, ref r);
                    S[s][i] = l; S[s][i + 1] = r;
                }
            }
        }

        uint F(uint x)
        {
            return ((S[0][(x >> 24) & 0xFF] + S[1][(x >> 16) & 0xFF]) ^ S[2][(x >> 8) & 0xFF]) + S[3][x & 0xFF];
        }

        void EncryptWords(ref uint l, ref uint r)
        {
            uint L = l, R = r;
            for (int i = 0; i < 16; i++)
            {
                L ^= P[i];
                R ^= F(L);
                uint t = L; L = R; R = t;
            }
            uint t2 = L; L = R; R = t2;
            R ^= P[16];
            L ^= P[17];
            l = L; r = R;
        }

        void DecryptWords(ref uint l, ref uint r)
        {
            uint L = l, R = r;
            for (int i = 17; i > 1; i--)
            {
                L ^= P[i];
                R ^= F(L);
                uint t = L; L = R; R = t;
            }
            uint t2 = L; L = R; R = t2;
            R ^= P[1];
            L ^= P[0];
            l = L; r = R;
        }

        uint Read(byte[] d, int o)
        {
            if (le) return (uint)(d[o] | (d[o + 1] << 8) | (d[o + 2] << 16) | (d[o + 3] << 24));
            return (uint)((d[o] << 24) | (d[o + 1] << 16) | (d[o + 2] << 8) | d[o + 3]);
        }

        void Write(byte[] d, int o, uint v)
        {
            if (le)
            {
                d[o] = (byte)(v & 0xFF); d[o + 1] = (byte)((v >> 8) & 0xFF);
                d[o + 2] = (byte)((v >> 16) & 0xFF); d[o + 3] = (byte)((v >> 24) & 0xFF);
            }
            else
            {
                d[o] = (byte)((v >> 24) & 0xFF); d[o + 1] = (byte)((v >> 16) & 0xFF);
                d[o + 2] = (byte)((v >> 8) & 0xFF); d[o + 3] = (byte)(v & 0xFF);
            }
        }

        public void Encrypt(byte[] data)
        {
            for (int i = 0; i + 8 <= data.Length; i += 8)
            {
                uint l = Read(data, i), r = Read(data, i + 4);
                EncryptWords(ref l, ref r);
                Write(data, i, l); Write(data, i + 4, r);
            }
        }

        public void Decrypt(byte[] data)
        {
            for (int i = 0; i + 8 <= data.Length; i += 8)
            {
                uint l = Read(data, i), r = Read(data, i + 4);
                DecryptWords(ref l, ref r);
                Write(data, i, l); Write(data, i + 4, r);
            }
        }
    }
}
