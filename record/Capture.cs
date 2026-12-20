using System;
using System.Collections.Generic;
using System.IO;

namespace EsroRecord
{
    /// <summary>One packet as it came off the wire, already parsed to the transport layer.</summary>
    class Packet
    {
        public DateTime Time;
        public string SrcIp, DstIp;
        public int SrcPort, DstPort;
        public bool Tcp;
        public uint Seq;
        public byte Flags;
        public byte[] Payload = new byte[0];
    }

    /// <summary>
    /// Reads what pktmon writes. pktmon produces pcapng: a section header, one interface
    /// description, then enhanced packet blocks. Reading it as classic pcap is what once made a
    /// capture full of traffic look empty.
    /// </summary>
    static class Pcap
    {
        public static List<Packet> Read(string path, Action<string> log, Func<string, int, string, int, bool> keep = null)
        {
            var list = new List<Packet>();
            var all = File.ReadAllBytes(path);
            log("  the capture file is " + all.Length + " bytes");
            int pos = 0, link = 1;
            uint firstTsSec = 0;
            while (pos + 12 <= all.Length)
            {
                uint type = BitConverter.ToUInt32(all, pos);
                int len = BitConverter.ToInt32(all, pos + 4);
                if (len < 12 || pos + len > all.Length) break;
                int body = pos + 8;
                int bodyLen = len - 12;
                if (type == 0x00000001 && bodyLen >= 8)
                {
                    link = BitConverter.ToUInt16(all, body);
                }
                else if (type == 0x00000006 && bodyLen >= 20)
                {
                    uint tsHigh = BitConverter.ToUInt32(all, body + 4);
                    uint tsLow = BitConverter.ToUInt32(all, body + 8);
                    int caplen = BitConverter.ToInt32(all, body + 12);
                    if (firstTsSec == 0) firstTsSec = tsHigh;
                    if (caplen > 0 && 20 + caplen <= bodyLen)
                    {
                        ulong micros = ((ulong)tsHigh << 32) | tsLow;
                        var when = DateTimeOffset.FromUnixTimeMilliseconds((long)(micros / 1000)).LocalDateTime.AddTicks((long)(micros % 1000) * 10);
                        Packet(all, body + 20, caplen, link, when, list, keep);
                    }
                }
                else if (type == 0x00000003 && bodyLen >= 4)
                {
                    int orig = BitConverter.ToInt32(all, body);
                    int cap = bodyLen - 4;
                    if (cap > orig) cap = orig;
                    if (cap > 0) Packet(all, body + 4, cap, link, DateTime.Now, list, keep);
                }
                pos += len;
            }
            log("  packets read: " + list.Count);
            return list;
        }

        static void Packet(byte[] all, int off, int len, int link, DateTime when, List<Packet> into, Func<string, int, string, int, bool> keep)
        {
            int ipOff = 0;
            if (link == 1) ipOff = 14;
            else if (link == 113) ipOff = 16;
            int n = len - ipOff;
            if (n < 20 || off + ipOff + 20 > all.Length) return;
            int p = off + ipOff;
            if ((all[p] >> 4) != 4) return;
            int ihl = (all[p] & 0x0F) * 4;
            if (ihl < 20 || n < ihl + 4) return;
            byte proto = all[p + 9];
            var src = all[p + 12] + "." + all[p + 13] + "." + all[p + 14] + "." + all[p + 15];
            var dst = all[p + 16] + "." + all[p + 17] + "." + all[p + 18] + "." + all[p + 19];
            int totalLen = (all[p + 2] << 8) | all[p + 3];
            int payloadEnd = Math.Min(n, totalLen);
            var pk = new Packet { Time = when, SrcIp = src, DstIp = dst };
            if (proto == 6)
            {
                pk.Tcp = true;
                pk.SrcPort = (all[p + ihl] << 8) | all[p + ihl + 1];
                pk.DstPort = (all[p + ihl + 2] << 8) | all[p + ihl + 3];
                pk.Seq = ((uint)all[p + ihl + 4] << 24) | ((uint)all[p + ihl + 5] << 16) |
                         ((uint)all[p + ihl + 6] << 8) | all[p + ihl + 7];
                pk.Flags = all[p + ihl + 13];
                int dataOff = (all[p + ihl + 12] >> 4) * 4;
                int start = p + ihl + dataOff;
                int end = p + payloadEnd;
                if (end > start && start < all.Length)
                {
                    int plen = Math.Min(end, all.Length) - start;
                    if (plen > 0)
                    {
                        pk.Payload = new byte[plen];
                        Buffer.BlockCopy(all, start, pk.Payload, 0, plen);
                    }
                }
            }
            else if (proto == 17)
            {
                pk.Tcp = false;
                pk.SrcPort = (all[p + ihl] << 8) | all[p + ihl + 1];
                pk.DstPort = (all[p + ihl + 2] << 8) | all[p + ihl + 3];
                int start = p + ihl + 8;
                int end = p + payloadEnd;
                if (end > start && start < all.Length)
                {
                    int plen = Math.Min(end, all.Length) - start;
                    if (plen > 0)
                    {
                        pk.Payload = new byte[plen];
                        Buffer.BlockCopy(all, start, pk.Payload, 0, plen);
                    }
                }
            }
            else return;
            if (keep != null && !keep(src, pk.SrcPort, dst, pk.DstPort)) return;
            into.Add(pk);
        }
    }
}
