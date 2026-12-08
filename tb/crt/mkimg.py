#!/usr/bin/env python3
# Bench pictures for tb_crt: one hex word per pixel, row-major.
#   mkimg.py pix  <vt420 frame.ppm, palette-coded> <out.hex>   pix 0/1/2
#   mkimg.py grey <vt420 frame.ppm> <out.hex>                  VT330 level in [23:22]
#   mkimg.py rgb  <image.png|ppm> <out.hex>                    24-bit RGB
#   mkimg.py synth <w>x<h> <out.hex>    random 24-bit words in runs
#   mkimg.py png  <in.ppm> <out.png>
import sys, random
mode, src, dst = sys.argv[1:4]
if mode == 'synth':
    w, h = map(int, src.split('x'))
    rnd = random.Random(1)
    out, v = [], 0
    for i in range(w * h):
        if rnd.random() < 0.3:
            v = rnd.getrandbits(24)
        out.append('%06X' % v)
    open(dst, 'w').write('\n'.join(out) + '\n')
    sys.exit(0)
from PIL import Image
if mode == 'png':
    Image.open(src).save(dst)
    sys.exit(0)
im = Image.open(src).convert('RGB')
w, h = im.size
px = im.load()
if mode in ('pix', 'grey'):
    cols = sorted(set(px[x, y] for y in range(h) for x in range(w)), key=sum)
    code = {c: i for i, c in enumerate(cols)}
out = []
for y in range(h):
    for x in range(w):
        c = px[x, y]
        if mode == 'pix':
            out.append('%X' % code[c])
        elif mode == 'grey':
            n = code[c] + 1 if code[c] else ((x // 40 + y // 40) & 1)
            n = min(n, 3)
            out.append('%06X' % ((n << 22) | ((x * 7 + y * 13) & 0x3FFFFF)))
        else:
            out.append('%02X%02X%02X' % c)
open(dst, 'w').write('\n'.join(out) + '\n')
print(dst, w, h)
