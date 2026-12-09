#!/usr/bin/env python3
# Text intensity check on a bench frame (802 x 480 PGM, 80 columns, 16-line
# rows from line 32) and its +txt dump:
#   cmpdim.py f.pgm f.txt 'text=level' ...
# Every lit pixel in the cells of the first displayed row holding text must
# have the given level (85 dim, 170 normal, 255 bold).
import sys


def pgm(fn):
    d = open(fn, 'rb').read()
    f = d.split(maxsplit=4)
    w, h = int(f[1]), int(f[2])
    return w, d[len(d) - w * h:]


def main():
    w, px = pgm(sys.argv[1])
    rows = [l.split('|')[1] for l in open(sys.argv[2]) if l.count('|') >= 2]
    bad = 0
    for spec in sys.argv[3:]:
        text, lv = spec.rsplit('=', 1)
        lv = int(lv)
        hit = [(r, s.find(text)) for r, s in enumerate(rows) if text in s]
        if not hit:
            print(f'{text!r}: not on screen'); bad += 1; continue
        r, c = hit[0]
        seen = {}
        for y in range(32 + 16 * r, 48 + 16 * r):
            for x in range(10 * c, 10 * (c + len(text))):
                v = px[y * w + x]
                if v: seen[v] = seen.get(v, 0) + 1
        ok = set(seen) == {lv}
        bad += not ok
        print(f'{text!r} row {r}: levels {dict(sorted(seen.items()))}, want {lv}: {"ok" if ok else "FAIL"}')
    sys.exit(1 if bad else 0)


main()
