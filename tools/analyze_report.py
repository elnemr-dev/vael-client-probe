#!/usr/bin/env python3
"""Reads an EsroRecord report and works out, per opcode, which payload bytes vary,
then prints the ordered loop with gaps. Input: the report text file."""
import sys, re, collections

line_re = re.compile(r'^\s*#(\d+)\s+(out|in)\s+([\d.]+)s\s+len\s+(\d+)\s+op 0x([0-9a-f]{4})\s*(.*)$')

def parse(path):
    frames = []
    for raw in open(path, encoding='utf-8', errors='replace'):
        m = line_re.match(raw.rstrip('\n'))
        if not m: continue
        idx, direction, at, ln, op, rest = m.groups()
        if 'REDACTED' in rest:
            hexpart = ''
        else:
            hexpart = rest.split('  strings:')[0].strip()
        data = bytes.fromhex(hexpart.replace(' ...', '')) if hexpart and re.fullmatch(r'[0-9a-f ]+', hexpart) else b''
        frames.append(dict(i=int(idx), dir=direction.strip(), at=float(at), len=int(ln), op=int(op,16), data=data))
    return frames

def analyse(frames, op):
    sel = [f for f in frames if f['op'] == op and f['data']]
    if not sel: return None
    n = min(len(f['data']) for f in sel)
    varying, fixed = [], []
    for i in range(n):
        vals = {f['data'][i] for f in sel}
        (varying if len(vals) > 1 else fixed).append(i)
    return dict(count=len(sel), sample=sel[0], n=n, varying=varying, fixed=fixed,
                first=sel[0]['data'][:n], dirs=collections.Counter(f['dir'] for f in sel))

def u32(b, o): return int.from_bytes(b[o:o+4], 'little') if len(b) >= o+4 else None

def main(path):
    frames = parse(path)
    print('frames parsed:', len(frames))
    ops = collections.Counter(f['op'] for f in frames)
    print('\nopcode counts:')
    for op, c in ops.most_common(20):
        print('  0x%04x %5d' % (op, c))
    for op in (0x7074, 0x7045, 0x7021, 0xb074, 0xb045, 0xb070, 0xb071, 0x3056, 0x3016, 0x3015, 0xb021):
        a = analyse(frames, op)
        if not a:
            continue
        print('\n=== 0x%04x  %d frames (%s)' % (op, a['count'], dict(a['dirs'])))
        print('   first :', a['first'].hex(' '))
        print('   varies at bytes:', a['varying'] if a['varying'] else 'none')
        if op in (0x7074,):
            print('   skill u32 @2 :', hex(u32(a['first'], 2)), ' target u32 @6 :', hex(u32(a['first'], 6)))
            skills = {u32(f['data'], 2) for f in frames if f['op'] == op and len(f['data']) >= 6}
            targets = {u32(f['data'], 6) for f in frames if f['op'] == op and len(f['data']) >= 10}
            print('   distinct skills:', sorted(hex(s) for s in skills if s is not None))
            print('   distinct targets:', sorted(hex(t) for t in targets if t is not None))
        if op == 0x7045:
            vals = [u32(f['data'], 0) for f in frames if f['op'] == op and len(f['data']) >= 4]
            print('   entity ids:', [hex(v) for v in vals[:12]], '...' if len(vals) > 12 else '')
    # the ordered loop around the first attack
    print('\n=== the first attack and what surrounds it')
    idxs = [k for k, f in enumerate(frames) if f['op'] == 0x7074]
    if idxs:
        start = max(0, idxs[0] - 6)
        for f in frames[start:idxs[0] + 8]:
            print('  #%04d %s %7.3fs op 0x%04x %s' % (f['i'], f['dir'], f['at'], f['op'], f['data'][:16].hex(' ')))

if __name__ == '__main__':
    main(sys.argv[1])
