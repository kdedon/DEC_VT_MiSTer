#!/usr/bin/env python3
"""Burn-in images for the DEC_VT core (OSD: Mount burn image, S1).

The file is one byte per pixel at the model's active size, row-major, each
line padded with zeros to a multiple of 8 bytes; the core keeps the top
nibble (burn 0..15).  Output ending in .pgm is a PGM (P5) whose header is
padded to exactly 512 bytes, so any image viewer opens it and the core skips
sector 0; any other name is raw.

  mkburn.py image IN OUT --model vt420 [--gamma G] [--strength S] [--threshold T] [--invert]
      any image PIL reads, resized to the active area, to grey
  mkburn.py text IN.txt OUT --model vt420 [--blur R] [--strength S] [--font TTF]
      80 x 24 text (25th line = status line) in the model's cell grid,
      dots widened by one pixel as on the DEC tubes, then blurred

Models (active size, text cell): vt420 800x417 10x16, vt510/vt520
802x480 10x19, vt330 800x500 10x20, vt320 1200x300 15x12.  The glyphs are
a bitmap rendering of a monospaced TTF (DejaVu Sans Mono by default), not
the DEC character ROM.
"""
import argparse, sys
from PIL import Image, ImageDraw, ImageFilter, ImageFont

MODELS = {
    'vt420': (800, 417, 10, 16),
    'vt510': (802, 480, 10, 19),
    'vt520': (802, 480, 10, 19),
    'vt330': (800, 500, 10, 20),
    'vt320': (1200, 300, 15, 12),
}
FONTS = ['/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf', 'DejaVuSansMono.ttf']


def load_font(path, ch):
    for p in ([path] if path else FONTS):
        try:
            return ImageFont.truetype(p, ch)
        except OSError:
            pass
    if path:
        sys.exit('font not found: ' + path)
    return ImageFont.load_default()


def render_text(lines, w, h, cw, ch, font_path):
    """Text on a w x h canvas, one cell of cw x ch per character: 0 or 255."""
    font = load_font(font_path, ch)
    # scale the glyph box to fill the cell height (ascender to descender)
    asc, desc = font.getmetrics()
    size = max(6, round(ch * ch / (asc + desc)))
    font = load_font(font_path, size)
    asc, desc = font.getmetrics()
    cell = Image.new('L', (cw * 4, (asc + desc) * 2))
    out = Image.new('L', (w, h))
    for r, line in enumerate(lines[:25]):
        for c, chr_ in enumerate(line[:w // cw]):
            if chr_ == ' ':
                continue
            cell.paste(0, (0, 0, cell.width, cell.height))
            ImageDraw.Draw(cell).text((0, 0), chr_, font=font, fill=255)
            gw = font.getbbox(chr_)
            # centre the glyph's ink horizontally, keep the baseline
            x0 = (cw - (gw[2] - gw[0])) // 2 - gw[0]
            g = cell.crop((0, 0, cw * 2, ch)).point(lambda v: 255 if v >= 80 else 0)
            out.paste(g, (c * cw + x0, r * ch), g)
    # dot stretching: each lit dot also lights the next one
    px = out.load()
    for y in range(h):
        for x in range(w - 1, 0, -1):
            if px[x - 1, y]:
                px[x, y] = 255
    return out


def finish(img, w, out, strength, gamma):
    stride = (w + 7) // 8 * 8
    lut = [min(255, round(255 * strength * (v / 255) ** gamma)) for v in range(256)]
    img = img.point(lut)
    data = bytearray()
    for y in range(img.height):
        row = img.crop((0, y, img.width, y + 1)).tobytes()
        data += row + bytes(stride - len(row))
    if out.lower().endswith('.pgm'):
        hdr0 = b'P5\n'
        hdr1 = b'%d %d\n255\n' % (stride, img.height)
        pad = 512 - len(hdr0) - len(hdr1) - 3
        hdr = hdr0 + b'# ' + b'-' * pad + b'\n' + hdr1
        assert len(hdr) == 512
        data = hdr + data
    open(out, 'wb').write(data)
    lit = sum(1 for b in data[-stride * img.height:] if b >= 16)
    print('%s: %d x %d (line %d bytes), %d pixels burnt' % (out, img.width, img.height, stride, lit))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('mode', choices=['image', 'text'])
    ap.add_argument('src')
    ap.add_argument('out')
    ap.add_argument('--model', default='vt420', choices=sorted(MODELS))
    ap.add_argument('--strength', type=float, default=1.0, help='scale of the burn, 0..1 (default 1)')
    ap.add_argument('--gamma', type=float, default=1.0, help='grey^gamma (default 1)')
    ap.add_argument('--threshold', type=int, help='image: grey >= T burns fully, else not at all')
    ap.add_argument('--invert', action='store_true', help='image: dark areas burn')
    ap.add_argument('--blur', type=float, default=1.2, help='text: Gaussian radius in pixels (default 1.2; 0 = sharp)')
    ap.add_argument('--font', help='text: TTF file for the glyphs')
    a = ap.parse_args()
    w, h, cw, ch = MODELS[a.model]
    if a.mode == 'image':
        img = Image.open(a.src).convert('L').resize((w, h), Image.LANCZOS)
        if a.invert:
            img = img.point(lambda v: 255 - v)
        if a.threshold is not None:
            img = img.point(lambda v: 255 if v >= a.threshold else 0)
    else:
        lines = open(a.src, encoding='ascii', errors='replace').read().expandtabs(8).split('\n')
        img = render_text(lines, w, h, cw, ch, a.font)
        if a.blur > 0:
            img = img.filter(ImageFilter.GaussianBlur(a.blur))
    finish(img, w, a.out, a.strength, a.gamma)


if __name__ == '__main__':
    main()
