#!/usr/bin/env python3
"""Compare a bench frame (PGM 802 x 480) with run520's raster (PBM 1024 x 800).

run520 scales rows of rh lines to oh = 800 // rows lines (line i of a row
shows glyph line i * rh // oh) and puts 80 cells of 10 dots at x = 112.
The bench frame is resampled the same way, at its text origin (searched
near x 1, y 32), and the two bitmaps are compared.  With -132: run520's
132 cells of 7 dots at x = 48 against the bench's 6-dot cells at x 5 (the
seventh dot, glyph bit 7, is not compared).  With -510: the VT510 bench
frame (text from y 0, or 1 for 10-line rows), 27, 28, 43 or 54 rows,
compared over the rows both have.  -skip=R,R: rows not compared (dim text,
which run520 draws bold).

usage: cmpframe.py [-132] [-510] [-skip=R,R] bench.pgm ref.ppm [rh] [diff.png]
"""
import sys


def load_pgm(p):
    d = open(p, 'rb').read()
    f = d.split(b'\n', 3)
    w, h = map(int, f[1].split())
    px = f[3]
    return [[px[y * w + x] != 0 for x in range(w)] for y in range(h)]


def load_pbm(p):
    d = open(p, 'rb').read()
    f = d.split(b'\n', 2)
    w, h = map(int, f[1].split())
    b = f[2]
    wb = w // 8
    return [[(b[y * wb + x // 8] >> (7 - x % 8)) & 1 == 1 for x in range(w)] for y in range(h)]


def main():
    c132 = '-132' in sys.argv
    if c132:
        sys.argv.remove('-132')
    v510 = '-510' in sys.argv
    if v510:
        sys.argv.remove('-510')
    skip = set()
    for a in [a for a in sys.argv if a.startswith('-skip=')]:
        skip |= {int(r) for r in a[6:].split(',')}
        sys.argv.remove(a)
    if c132:
        xs = [(48 + c * 7 + d, 5 + c * 6 + d) for c in range(132) for d in range(6)]
    else:
        xs = [(112 + i, 1 + i) for i in range(800)]
    a = load_pgm(sys.argv[1])
    r = load_pbm(sys.argv[2])
    rh = int(sys.argv[3]) if len(sys.argv) > 3 else 16
    rows = 26 if rh >= 16 else 42 if rh >= 10 else 53
    oh = min(800 // rows, 32)
    ry0 = (800 - rows * oh) // 2
    ty0 = {26: 32, 42: 30, 53: 28}[rows]
    nrows = rows
    if v510:
        ty0 = 1 if rh == 10 else 0
        nrows = min(rows, 27 if rh >= 16 else 28 if rh >= 13 else 43 if rh >= 10 else 54)
    best = None
    for dy in range(-2, 3):
        for dx in range(-2, 4):
            bad = []
            for Y in range(ry0, ry0 + nrows * oh):
                row, i = divmod(Y - ry0, oh)
                if row in skip:
                    continue
                sy = ty0 + dy + row * rh + i * rh // oh
                for X, sx in xs:
                    sx += dx
                    v = a[sy][sx] if 0 <= sy < 480 and 0 <= sx < 802 else False
                    if v != r[Y][X]:
                        bad.append((X, Y))
            if best is None or len(bad) < len(best[2]):
                best = (dx, dy, bad)
    dx, dy, bad = best
    ink = sum(r[Y][X] for Y in range(800) for X, _ in xs)
    print(f'offset dx {dx} dy {dy}: {len(bad)} pixels differ, reference ink {ink}')
    rows_bad = sorted({(Y - ry0) // oh for _, Y in bad})
    if rows_bad:
        print('rows with differences:', rows_bad)
    if len(sys.argv) > 4 and bad:
        from PIL import Image
        im = Image.new('RGB', (1024, 800))
        for Y in range(800):
            for X in range(1024):
                if r[Y][X]:
                    im.putpixel((X, Y), (90, 90, 90))
        for X, Y in bad:
            im.putpixel((X, Y), (255, 0, 0))
        im.save(sys.argv[4])
    sys.exit(1 if bad else 0)


main()
