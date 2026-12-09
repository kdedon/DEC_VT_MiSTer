#!/usr/bin/env python3
"""Compare a bench bus trace with the C model's BUSLOG, stream by stream.

  cmpbus.py REF RTL [--t1 US] [--ctx N] [--mask ADDR:MASK ...]

Streams: A, B (each CPU's events in order), KT, KR, LW.  Viper writes (VW) are
dropped; consecutive identical reads (AR/XR, same pc, addr and value) count
as one; the pc of KT events is not compared.  Only reference events up to the bench trace's end (or --t1) are
compared.  Prints, per stream, the events matched, the time skew of matched
events (bench - model, us) and the first divergence with context.
"""
import argparse
import gzip
import sys


def load(path, t1, masks):
    op = gzip.open if path.endswith('.gz') else open
    streams = {}
    with op(path, 'rt') as f:
        for line in f:
            p = line.upper().split()
            if len(p) != 6 or p[3] == 'VW':
                continue
            t = int(p[0])
            if t1 is not None and t > t1:
                break
            # KT is its own stream: its time is the end of the character, not A's code
            key = p[1] if p[1] != '-' and p[3] != 'KT' else p[3]
            # KT is logged when the byte has gone out: its pc is wherever A was
            ev = ('-' if p[3] == 'KT' else p[2], p[3], p[4], p[5])
            if p[3] in ('XR', 'AR') and p[4].upper() in masks:
                ev = ev[:3] + ('%0*X' % (len(p[5]), int(p[5], 16) & masks[p[4].upper()]),)
            s = streams.setdefault(key, [])
            if s and ev[1] in ('AR', 'XR') and s[-1][1] == ev:
                continue
            s.append((t, ev))
    return streams


def last_time(path):
    op = gzip.open if path.endswith('.gz') else open
    t = 0
    with op(path, 'rt') as f:
        for line in f:
            p = line.split()
            if p:
                t = int(p[0])
    return t


def show(tag, s, i, n):
    for k in range(max(0, i - n), min(len(s), i + n + 1)):
        t, e = s[k]
        print('   %s%s %10d %s' % (tag, '>' if k == i else ' ', t, ' '.join(e)))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('ref')
    ap.add_argument('rtl')
    ap.add_argument('--t1', type=int)
    ap.add_argument('--ctx', type=int, default=3)
    ap.add_argument('--mask', action='append', default=[],
                    help='ADDR:MASK, AND the value of XR ADDR with MASK in both traces')
    a = ap.parse_args()
    t1 = a.t1 if a.t1 is not None else last_time(a.rtl)
    masks = {m.split(':')[0].upper(): int(m.split(':')[1], 16) for m in a.mask}
    ref = load(a.ref, t1, masks)
    rtl = load(a.rtl, t1, masks)
    ok = True
    for key in sorted(set(ref) | set(rtl)):
        r, b = ref.get(key, []), rtl.get(key, [])
        n = 0
        while n < len(r) and n < len(b) and r[n][1] == b[n][1]:
            n += 1
        dts = sorted(b[k][0] - r[k][0] for k in range(n))
        skew = ' skew %+d..%+d med %+d' % (dts[0], dts[-1], dts[len(dts) // 2]) if dts else ''
        same = n == len(r) == len(b)
        print('%-2s %6d/%-6d ref, %6d bench%s%s' % (key, n, len(r), len(b), skew,
                                                   '' if same else '  DIVERGES'))
        if not same:
            # a missing event at the very end may still be on its way
            rest = r[n:] if n == len(b) else b[n:] if n == len(r) else None
            if rest and rest[0][0] > t1 - 20000:
                print('   (%d more within 20 ms of the end)' % len(rest))
                continue
            ok = False
            show('ref  ', r, n, a.ctx)
            show('bench', b, n, a.ctx)
    print('compared to t=%d us: %s' % (t1, 'MATCH' if ok else 'DIVERGE'))
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
