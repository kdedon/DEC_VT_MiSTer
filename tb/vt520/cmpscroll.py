#!/usr/bin/env python3
"""Smooth-scroll check: a bench frame (802 x 480) against run520's raster.

run520 draws no smooth-scroll offset, so inside rows top..bot-1 the bench
scanline y must equal run520's line y + shift for one shift in 0..rh-1.
80 columns, 26 rows of 16 lines.  Prints the three best shifts.

usage: cmpscroll.py bench.pgm ref.ppm [top bot]
"""
import os
import sys

sys.argv, args = sys.argv[:1], sys.argv[1:]
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'cmpframe.py')).read()
exec(src.split('def main')[0])

a, r = load_pgm(args[0]), load_pbm(args[1])
top, bot = (int(args[2]), int(args[3])) if len(args) > 3 else (0, 24)
rh, oh, ry0, ty0 = 16, 30, 10, 32
res = []
for s in range(rh):
    bad = 0
    for Y in range(ry0 + top * oh, ry0 + bot * oh):
        row, i = divmod(Y - ry0, oh)
        sy = ty0 + row * rh + i * rh // oh - s
        if sy < ty0 + top * rh:
            continue
        bad += sum(a[sy][1 + x] != r[Y][112 + x] for x in range(800))
    res.append((bad, s))
for bad, s in sorted(res)[:3]:
    print(f'shift {s}: {bad} pixels differ')
