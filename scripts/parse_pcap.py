#!/usr/bin/env python3
"""Summarise a pcap into one line per TCP packet carrying game traffic.

Output line format:
  <epoch>.<usec> <C>S|S>C <src>:<sport> <dst>:<dport> len=<payload> op=<opcode> <hex of first 32 bytes>

Silkroad packets begin with a 2-byte little-endian total length, then a
2-byte little-endian opcode.  If the payload is encrypted the opcode field
will look random; the tool still prints it so the reader can judge.
"""
import struct
import sys
import argparse


def read_pcap(path):
    """Return (list of (ts, usec, frame), linktype). Handles classic pcap and pcapng."""
    with open(path, 'rb') as f:
        data = f.read()
    if len(data) < 24:
        return [], 0
    if data[:4] == b'\x0a\x0d\x0d\x0a':
        return read_pcapng(data)
    magic = data[:4]
    if magic == b'\xd4\xc3\xb2\xa1':
        endian = '<'
    elif magic == b'\xa1\xb2\xc3\xd4':
        endian = '>'
    elif magic == b'\x4d\x3c\xb2\xa1':
        endian = '<'
    elif magic == b'\xa1\xb2\x3c\x4d':
        endian = '>'
    else:
        raise SystemExit('unknown pcap magic %r' % magic)
    linktype = struct.unpack(endian + 'I', data[20:24])[0]
    pos = 24
    out = []
    while pos + 16 <= len(data):
        ts, tu, caplen, origlen = struct.unpack(endian + 'IIII', data[pos:pos + 16])
        pos += 16
        if caplen <= 0 or pos + caplen > len(data):
            break
        out.append((ts, tu, data[pos:pos + caplen]))
        pos += caplen
    return out, linktype


def read_pcapng(data):
    pos = 0
    endian = '<'
    linktypes = []
    out = []
    while pos + 12 <= len(data):
        btype = struct.unpack(endian + 'I', data[pos:pos + 4])[0]
        if data[pos:pos + 4] == b'\x0a\x0d\x0d\x0a':
            bom = data[pos + 8:pos + 12]
            if bom == b'\x4d\x3c\x2b\x1a':
                endian = '<'
            elif bom == b'\x1a\x2b\x3c\x4d':
                endian = '>'
            btype = 0x0a0d0d0a
        blen = struct.unpack(endian + 'I', data[pos + 4:pos + 8])[0]
        if blen < 12 or pos + blen > len(data):
            break
        body = data[pos + 8:pos + blen - 4]
        if btype == 1 and len(body) >= 8:
            lt = struct.unpack(endian + 'H', body[0:2])[0]
            linktypes.append(lt)
        elif btype == 6 and len(body) >= 20:
            iface, ts_high, ts_low, caplen, origlen = struct.unpack(endian + 'IIIII', body[0:20])
            ts = ((ts_high << 32) | ts_low) / 1000000.0
            pkt = body[20:20 + caplen]
            out.append((int(ts), int(round((ts - int(ts)) * 1000000)), pkt))
        pos += blen
    lt = linktypes[0] if linktypes else 1
    return out, lt


def tcp_payload(frame, linktype):
    off = 0
    if linktype == 1:  # ethernet
        if len(frame) < 14:
            return None
        etype = (frame[12] << 8) | frame[13]
        off = 14
        while etype in (0x8100, 0x88a8) and len(frame) >= off + 4:
            etype = (frame[off + 2] << 8) | frame[off + 3]
            off += 4
        if etype != 0x0800:
            return None
    elif linktype in (101, 12, 228):  # raw ip
        off = 0
    else:
        off = 0
    if len(frame) < off + 20:
        return None
    ver = frame[off] >> 4
    if ver != 4:
        return None
    ihl = (frame[off] & 0x0f) * 4
    if frame[off + 9] != 6:
        return None
    total = (frame[off + 2] << 8) | frame[off + 3]
    t = off + ihl
    if len(frame) < t + 20:
        return None
    sport = (frame[t] << 8) | frame[t + 1]
    dport = (frame[t + 2] << 8) | frame[t + 3]
    doff = (frame[t + 12] >> 4) * 4
    p = t + doff
    plen = (off + total) - p
    if plen <= 0 or p + plen > len(frame):
        return None
    return sport, dport, frame[p:p + plen]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('pcap')
    ap.add_argument('out')
    ap.add_argument('--from', dest='t0', type=float, default=None)
    ap.add_argument('--to', dest='t1', type=float, default=None)
    ap.add_argument('--max', dest='maxlines', type=int, default=6000)
    ap.add_argument('--ports', default='')
    ap.add_argument('--summary-only', action='store_true')
    args = ap.parse_args()

    want = set(int(p) for p in args.ports.split(',') if p.strip())
    packets, linktype = read_pcap(args.pcap)
    flows = {}
    lines = []
    for ts, tu, frame in packets:
        got = tcp_payload(frame, linktype)
        if not got:
            continue
        sport, dport, payload = got
        key = '%d>%d' % (sport, dport)
        f = flows.setdefault(key, [0, 0])
        f[0] += 1
        f[1] += len(payload)
        if args.summary_only:
            continue
        if want and sport not in want and dport not in want:
            continue
        t = ts + tu / 1000000.0
        if args.t0 is not None and t < args.t0:
            continue
        if args.t1 is not None and t > args.t1:
            continue
        if len(payload) < 2:
            continue
        d = 'C>S' if (dport in want or (not want and dport)) else 'S>C'
        op = struct.unpack('<H', payload[2:4])[0] if len(payload) >= 4 else -1
        length_field = struct.unpack('<H', payload[0:2])[0]
        lines.append('%d.%06d %s %d>%d len=%d declen=%d op=0x%04x %s' % (
            ts, tu, d, sport, dport, len(payload), length_field, op & 0xffff,
            payload[:32].hex()))
        if len(lines) >= args.maxlines:
            lines.append('# truncated at %d lines' % args.maxlines)
            break

    with open(args.out, 'w', encoding='utf-8') as f:
        f.write('# pcap=%s packets=%d linktype=%d\n' % (args.pcap, len(packets), linktype))
        f.write('# flows (port>port count bytes):\n')
        for k in sorted(flows, key=lambda k: -flows[k][1]):
            f.write('#   %s count=%d bytes=%d\n' % (k, flows[k][0], flows[k][1]))
        f.write('# columns: ts dir sport>dport len declen op first32bytes\n')
        for line in lines:
            f.write(line + '\n')
    print('wrote %s lines=%d flows=%d' % (args.out, len(lines), len(flows)))


if __name__ == '__main__':
    main()
