#!/usr/bin/env python3
"""Read the mkdld.py glyphs back from a frame (PGM P5, PPM P6, PBM P4).

Glyph line 0 is searched from the top: at each lit line y, x0 is the
leftmost lit dot of the next rows (the bar in dot 0), and cell i (pitch
dots, dot width dw) must show 44 + i in its dots.  Lit is the
minority colour.

usage: dldchk.py frame [pitch [dw [n [dots]]]]   (defaults 10 1 8 8)
"""
import re
import sys


def load(p):
    d = open(p, 'rb').read()
    # header tokens, then one whitespace byte: pixel bytes may look like whitespace
    m = re.match(rb'(P[456])\s+(\d+)\s+(\d+)\s' + (rb'' if d[:2] == b'P4' else rb'(\d+)\s'), d)
    w, h, px = int(m.group(2)), int(m.group(3)), d[m.end():]
    if d[:2] == b'P4':
        wb = (w + 7) // 8
        return [[(px[y * wb + x // 8] >> (7 - x % 8)) & 1 for x in range(w)] for y in range(h)]
    n = 3 if d[:2] == b'P6' else 1
    return [[int(sum(px[(y * w + x) * n:(y * w + x + 1) * n]) > 64 * n) for x in range(w)] for y in range(h)]


def main():
    im = load(sys.argv[1])
    pitch = int(sys.argv[2]) if len(sys.argv) > 2 else 10
    dw = int(sys.argv[3]) if len(sys.argv) > 3 else 1
    n = int(sys.argv[4]) if len(sys.argv) > 4 else 8
    dots = int(sys.argv[5]) if len(sys.argv) > 5 else 8
    if sum(map(sum, im)) * 2 > len(im) * len(im[0]):
        im = [[1 - v for v in r] for r in im]
    exp = list(range(44, 44 + n))
    first = None
    for y0 in (y for y, r in enumerate(im) if any(r)):
        x0 = min(r.index(1) for r in im[y0:y0 + 40] if any(r))
        got = [sum(1 << j for j in range(dots) if x0 + pitch * i + j * dw < len(im[y0])
                   and im[y0][x0 + pitch * i + j * dw]) for i in range(n)]
        first = first or (y0, x0, got)
        if got == exp:
            break
    ok = got == exp
    if not ok:
        y0, x0, got = first
    print('dldchk: %s (line %d, x %d: %s)' % ('ok' if ok else 'FAIL', y0, x0, ' '.join('%d' % g for g in got)))
    sys.exit(0 if ok else 1)


main()
