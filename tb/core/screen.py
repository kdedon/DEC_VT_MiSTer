"""Print the screen text from a VRAM dump (vram.hex): the row table walk of
the raster model, ASCII for codes 0x20-0x7E, '.' otherwise.
  screen.py <vram.hex> [rows]"""
import sys
v = [int(x, 16) for x in open(sys.argv[1]).read().split()]
rows = int(sys.argv[2]) if len(sys.argv) > 2 else 26


def chars(page):
    b = v[page:page + 256]
    out = []
    for seg, n in ((0, 72), (128, 62)):
        for k in range(n):
            base = seg + (k // 2) * 3
            if k % 2 == 0:
                out.append(b[base] | (b[base + 1] & 0xF) << 8)
            else:
                out.append((b[base + 1] >> 4) | (b[base + 2] << 4))
    return out


for r in range(rows):
    a, attr = v[2 * r], v[2 * r + 1]
    if a == 0:
        continue
    cs = chars((a >> 1) << 8)
    s = ''.join(chr(c & 0xFF) if 0x20 <= (c & 0x1FF) < 0x7F else ('.' if c & 0x1FF else ' ') for c in cs[:132])
    print('%2d %02X %02X |%s|' % (r, a, attr, s.rstrip()))
