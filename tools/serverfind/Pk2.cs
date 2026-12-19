using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace EsroPk2
{
    class Entry
    {
        public byte Type;      // 0 empty, 1 folder, 2 file
        public string Name;
        public long Position;  // data offset for a file, first child block for a folder
        public uint Size;
        public long Next;      // continuation of the current directory chain
    }

    // The container, read the way the public format notes describe it: a 256 byte header,
    // then blocks of 20 entries of 128 bytes, chained through the last entry's next pointer.
    class Pk2 : IDisposable
    {
        readonly FileStream fs;
        public byte[] Sig = new byte[30];
        public uint VersionRaw;
        public bool Encrypted;
        public byte[] Verify = new byte[16];
        Cipher cipher;
        bool littleEndian;
        public string UnlockResult = "";

        public Pk2(string path)
        {
            fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            var h = new byte[256];
            fs.Position = 0;
            ReadFull(h, 0, 256);
            Array.Copy(h, 0, Sig, 0, 30);
            VersionRaw = BitConverter.ToUInt32(h, 30);
            Encrypted = h[34] != 0;
            Array.Copy(h, 35, Verify, 0, 16);
        }

        public void Dispose() { try { fs.Dispose(); } catch { } }

        public long Length { get { return fs.Length; } }

        public string SignatureText()
        {
            var sb = new StringBuilder();
            foreach (var b in Sig)
            {
                if (b == 0) break;
                sb.Append(b >= 32 && b < 127 ? (char)b : '.');
            }
            return sb.ToString();
        }

        void ReadFull(byte[] buf, int off, int count)
        {
            int got = 0;
            while (got < count)
            {
                int n = fs.Read(buf, off + got, count - got);
                if (n <= 0) break;
                got += n;
            }
        }

        byte[] ReadRaw(long offset, int count)
        {
            if (offset < 0 || offset + count > fs.Length) return null;
            var buf = new byte[count];
            fs.Position = offset;
            ReadFull(buf, 0, count);
            return buf;
        }

        // Try every combination of block word order and key word order, and believe the one
        // that turns the first block into something a directory can actually look like:
        // entries whose type is 0, 1 or 2, names that are printable, and a "." or ".." entry.
        public string Unlock(string password)
        {
            if (!Encrypted)
            {
                UnlockResult = "not encrypted: the directory blocks are stored plain";
                return UnlockResult;
            }
            var key = new byte[password.Length];
            for (int i = 0; i < key.Length; i++) key[i] = (byte)password[i];
            byte[] salt = new byte[] { 0x03, 0xF8, 0xE4, 0x44, 0x88, 0x99, 0x3F, 0x64, 0xFE, 0x35 };
            for (int i = 0; i < key.Length && i < salt.Length; i++) key[i] ^= salt[i];

            var tries = new[]
            {
                new { blockLe = true, keyLe = true, label = "little-endian blocks, little-endian key" },
                new { blockLe = true, keyLe = false, label = "little-endian blocks, big-endian key" },
                new { blockLe = false, keyLe = true, label = "big-endian blocks, little-endian key" },
                new { blockLe = false, keyLe = false, label = "big-endian blocks, big-endian key" },
            };
            var notes = new StringBuilder();
            foreach (var t in tries)
            {
                var c = new Cipher(key, t.blockLe, t.keyLe);
                var block = ReadRaw(256, 2560);
                if (block == null) { UnlockResult = "the file is too short to hold a root block"; return UnlockResult; }
                c.Decrypt(block);
                int sane = Score(block, out bool dots);
                notes.Append("   " + t.label + ": " + sane + " readable entries" + (dots ? ", including . or .." : "") + Environment.NewLine);
                if (sane >= 3 && dots)
                {
                    cipher = c;
                    littleEndian = t.blockLe;
                    UnlockResult = "password \"" + password + "\" works with " + t.label + "; the first block reads as " + sane + " entries including . or .." + Environment.NewLine + notes.ToString();
                    return UnlockResult;
                }
            }
            UnlockResult = "password \"" + password + "\" did not make sense of the first block with any of the four word orders:" + Environment.NewLine + notes.ToString();
            return UnlockResult;
        }

        int Score(byte[] block, out bool dots)
        {
            dots = false;
            int sane = 0;
            for (int i = 0; i < 20; i++)
            {
                int o = i * 128;
                byte type = block[o];
                if (type > 2) continue;
                bool printable = true;
                int len = 0;
                for (int n = 1; n < 89; n++)
                {
                    byte b = block[o + n];
                    if (b == 0) break;
                    len++;
                    if (b < 32 || b > 126) { printable = false; break; }
                }
                if (type == 0 && len == 0) { sane++; continue; }
                if (printable && len > 0)
                {
                    sane++;
                    if (len <= 2 && block[o + 1] == (byte)'.') dots = true;
                }
            }
            return sane;
        }

        List<Entry> Block(long offset)
        {
            var list = new List<Entry>();
            var raw = ReadRaw(offset, 2560);
            if (raw == null) return list;
            if (Encrypted)
            {
                if (cipher == null) return list;
                cipher.Decrypt(raw);
            }
            for (int i = 0; i < 20; i++)
            {
                int o = i * 128;
                var e = new Entry();
                e.Type = raw[o];
                var sb = new StringBuilder();
                for (int n = 1; n < 89; n++)
                {
                    byte b = raw[o + n];
                    if (b == 0) break;
                    sb.Append(b >= 32 && b < 127 ? (char)b : '?');
                }
                e.Name = sb.ToString();
                e.Position = BitConverter.ToInt64(raw, o + 106);
                e.Size = BitConverter.ToUInt32(raw, o + 114);
                e.Next = BitConverter.ToInt64(raw, o + 118);
                list.Add(e);
            }
            return list;
        }

        public List<Entry> Chain(long start)
        {
            var result = new List<Entry>();
            var seen = new HashSet<long>();
            long cur = start;
            int guard = 0;
            while (cur > 0 && !seen.Contains(cur) && guard < 100000)
            {
                guard++;
                seen.Add(cur);
                var entries = Block(cur);
                if (entries.Count == 0) break;
                for (int i = 0; i < entries.Count; i++)
                {
                    var e = entries[i];
                    if (e.Type != 1 && e.Type != 2) continue;
                    if (e.Name == "" || e.Name == "." || e.Name == "..") continue;
                    result.Add(e);
                }
                long next = entries[entries.Count - 1].Next;
                if (next == 0) break;
                cur = next;
            }
            return result;
        }

        // A whole-tree walk with limits, collecting the paths that matter for the hunt.
        public void Walk(List<string> lines, List<Entry> files, int maxLines)
        {
            var seen = new HashSet<long>();
            WalkDir(256, "", 0, lines, files, maxLines, seen);
        }

        void WalkDir(long start, string prefix, int depth, List<string> lines, List<Entry> files, int maxLines, HashSet<long> seen)
        {
            if (depth > 12 || seen.Contains(start)) return;
            seen.Add(start);
            foreach (var e in Chain(start))
            {
                string path = prefix + "/" + e.Name;
                if (e.Type == 1)
                {
                    if (lines.Count < maxLines) lines.Add("dir   " + path);
                    WalkDir(e.Position, path, depth + 1, lines, files, maxLines, seen);
                }
                else
                {
                    e.Name = path;
                    files.Add(e);
                    if (lines.Count < maxLines) lines.Add("file  " + path + "   " + e.Size + " bytes");
                }
            }
        }

        public byte[] ReadFile(Entry e)
        {
            return ReadRaw(e.Position, (int)e.Size);
        }
    }
}
