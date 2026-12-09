"""VT320 RAM dump (vram.hex from tb_core +vt320) -> text screen and font sheet.
  screen320.py <vram.hex> [font.pgm]
Plane A = pool 0000-1FFF, plane B = 2000-3FFF (word address 0000-1FFF).
"""
import sys

v = [int(x, 16) for x in open(sys.argv[1]).read().split()]
A = v[0:0x2000]
B = v[0x2000:0x4000]
for i in range(26):
    lo, hi = A[0x1FE0 + i], B[0x1FE0 + i]
    base = ((hi & 0x1F) << 8) | lo
    chars = ''.join(chr(A[base + c]) if 32 <= A[base + c] < 127 else '.' for c in range(80))
    attrs = ' '.join('%02X' % B[base + c] for c in range(0, 80, 8))
    print('%2d %04X %d |%s| %s' % (i, base, hi >> 6, chars, attrs))
if len(sys.argv) > 2:
    # 80-column glyphs 0-255, 16 per row, 16 x 12 cells, {B,A} bit 15 left
    W, H = 16 * 17, 16 * 13
    img = bytearray(W * H)
    for c in range(256):
        for r in range(12):
            w = (B[c * 16 + r] << 8) | A[c * 16 + r]
            for x in range(16):
                if (w >> (15 - x)) & 1:
                    img[((c // 16) * 13 + r) * W + (c % 16) * 17 + x] = 255
    open(sys.argv[2], 'wb').write(b'P5\n%d %d\n255\n' % (W, H) + bytes(img))
