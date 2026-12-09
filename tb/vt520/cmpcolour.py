#!/usr/bin/env python3
"""VT525 colour check: bench frame (P6, 802 x 480) against run520's cell
colours.  Each cell's pixels must be DAC[fg] or DAC[bg] (fg + 16 also for
blinking cells); a non-blank cell needs both.  The DAC comes from replaying
7FA0/7FA1 writes in run520's register trace.  Rows in low=A-B are the
lower window (index + 40h); bbs=U,L (window style bit, 7FBA/7FBE b0) lets
blinking cells' background take bg + 16 too; ph=0/1 (VID_CTL b3 at the
frame) makes blinking cells exact instead of either shade; dim=1 (row
format b5, Set-Up) gives attribute b7 cells fg + 32 (bg too with bbs).
  cmpcolour.py bench.ppm ref.txt(VT_CF=1) regs.log [rows=26] [y0=32] [rh=16]
               [low=A-B] [bbs=U,L] [ph=0|1] [dim=1]"""
import sys


def ppm(p):
    d = open(p, 'rb').read()
    f = d.split(b'\n', 3)
    w, h = map(int, f[1].split())
    return w, h, f[3]


def dac(log):
    t = [(0, 0, 0)] * 256
    wa = wn = 0
    cur = [0, 0, 0]
    for line in open(log):
        f = line.split()
        if len(f) < 5 or f[2] != 'W':
            continue
        if f[3] == 'A0':
            wa, wn = int(f[4], 16), 0
        elif f[3] == 'A1':
            cur[wn] = int(f[4], 16) & 0x3F
            wn += 1
            if wn == 3:
                t[wa] = tuple((c << 2) | (c >> 4) for c in cur)
                wa, wn = (wa + 1) & 255, 0
    return t


def main():
    kw = dict(v.split('=', 1) for v in sys.argv[1:] if '=' in v)
    a = [v for v in sys.argv[1:] if '=' not in v]
    lo, hi = map(int, kw.get('low', '99-99').split('-'))
    bbs = [int(v) for v in kw.get('bbs', '0,0').split(',')]
    ph = int(kw['ph']) if 'ph' in kw else None
    dim = kw.get('dim') == '1'
    w, h, px = ppm(a[0])
    rows = [l for l in open(a[1]) if l.startswith('CF')]
    pal = dac(a[2])
    nrow = int(a[3]) if len(a) > 3 else 26
    y0 = int(a[4]) if len(a) > 4 else 32
    rh = int(a[5]) if len(a) > 5 else 16
    bad = cells = 0
    for r in range(min(nrow, len(rows))):
        cf = [int(v, 16) for v in rows[r].split()[1:]]
        for x in range(80):
            at, c = cf[x] >> 8, cf[x] & 0xFF
            lw = 1 if lo <= r <= hi else 0
            fg, bg = (c >> 4) | lw << 6, (c & 15) | lw << 6
            if dim and at & 0x80:
                fg, bg = fg | 32, bg | (32 if bbs[lw] else 0)
            ok = {pal[fg], pal[bg]}
            if at & 0x40 and ph is None:
                ok |= {pal[fg | 16]} | ({pal[bg | 16]} if bbs[lw] else set())
            elif at & 0x40 and ph:
                ok = {pal[fg | 16], pal[bg | 16] if bbs[lw] else pal[bg]}
            seen = set()
            for y in range(y0 + r * rh, y0 + (r + 1) * rh):
                for xx in range(1 + x * 10, 11 + x * 10):
                    i = 3 * (y * w + xx)
                    seen.add(tuple(px[i:i + 3]))
            cells += 1
            if not seen <= ok:
                bad += 1
                if bad <= 8:
                    print('row %d col %d at %02X cf %02X: seen %s ok %s' % (r, x, at, c, sorted(seen), sorted(ok)))
    print('%d of %d cells differ' % (bad, cells))


main()
