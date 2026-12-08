#!/usr/bin/env python3
# Code map of a frame for the HDR highlights check: each pixel coloured by
# its largest channel (grey below 192, yellow 192-223, red 224-255), and a
# histogram of the largest channel printed in those three ranges.
import sys
from PIL import Image

src, dst = sys.argv[1:3]
im = Image.open(src).convert('RGB')
out = Image.new('RGB', im.size)
bins = [0, 0, 0]
px = []
for r, g, b in im.getdata():
    m = max(r, g, b)
    if m < 192:
        bins[0] += 1
        px.append((m // 2, m // 2, m // 2))
    elif m < 224:
        bins[1] += 1
        px.append((255, 220, 0))
    else:
        bins[2] += 1
        px.append((255, 0, 0))
out.putdata(px)
out.save(dst)
n = sum(bins)
print(f'{dst}: max channel <192 {bins[0]} ({100 * bins[0] / n:.2f} %), '
      f'192-223 {bins[1]} ({100 * bins[1] / n:.2f} %), '
      f'224-255 {bins[2]} ({100 * bins[2] / n:.2f} %), '
      f'max {max(max(p) for p in im.getdata())}')
