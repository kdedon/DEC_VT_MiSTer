#!/usr/bin/env python3
# Scanline filters on the scaler at Normal scale (tb_ascal_sl).
#   slfilt.py coef <horiz.txt> <vert.txt> <out>   writes as the menu firmware
#                                                 sends them (256 phases, 10 bit)
#   slfilt.py pic <frame> <model> <out.hex> [sl]  crop of the frame in the
#                                                 border, flat bars at the right;
#                                                 sl 1-3: odd lines darkened as VGA_SL
#   slfilt.py meas <out.hex> <model> <name> [ow]  per-line figures
#   slfilt.py scan <in lines> <out rows> <filter>...  flat field from the taps alone
# Models: geometry at 1080p, crop of the input and its output width.
import sys

MODELS = {
    #        canvas      frame at     crop x0, width -> OW (same ratio as the full width)
    'vt420': ((924, 499), (62, 41), 62, 154, 240),    # 924 -> 1440
    'vt5xx': ((929, 509), (63, 14), 63, 233, 400),    # 929 -> 1595
    'vt340': ((840, 508), (20, 4), 20, 220, 450),     # 840 -> 1718
    'vt320': ((1224, 304), (12, 2), 12, 153, 191),    # 1224 -> 1528
}
BARS = 24          # last 2 x 12 crop columns: full level, half level


def phases(path):
    """Taps per phase, 256 phases, as the firmware reads a filter file."""
    rows, adaptive, scale = [], False, 2
    for line in open(path, encoding='latin-1'):
        s = line.strip()
        if not rows and s.lower() == 'adaptive':
            adaptive = True
            continue
        if not rows and s.lower() == '10bit':
            scale = 1
            continue
        try:
            t = [int(v) for v in s.split(',')]
        except ValueError:
            continue
        if len(t) == 4:
            rows.append([v * scale for v in t])

    def expand(r):
        dup = 256 // len(r)
        assert dup * len(r) == 256, path
        return [p for p in r for _ in range(dup)]
    if adaptive:
        n = len(rows) // 2
        return expand(rows[:n]), expand(rows[n:])
    if len(rows) == 32:
        rows = rows[:16]
    return expand(rows), None


def coef(h, v, out):
    hp, ha = phases(h)
    vp, va = phases(v)
    w = []
    for bank, ph in ((0, hp), (1, vp), (2, ha), (3, va)):
        if ph is None or (bank == 3 and ha is not None):
            continue
        for i, t in enumerate(ph):
            for k in range(4):
                w.append('%d %d' % (bank * 1024 + i * 4 + k, t[k] & 0x3FF))
    open(out, 'w').write('\n'.join(w) + '\n')


def pic(frame, model, out, sl='0'):
    from PIL import Image
    (cw, ch), (fx, fy), x0, iw, _ = MODELS[model]
    im = Image.open(frame).convert('RGB')
    lo = min(im.getextrema()[c][0] for c in range(3))
    hi = max(im.getextrema()[c][1] for c in range(3))
    px = im.load()
    full = max(((px[x, y], sum(px[x, y])) for x in range(im.width) for y in range(im.height)),
               key=lambda p: p[1])[0]
    if hi < 200:
        full = tuple(min(255, (c - lo) * 255 // (hi - lo)) for c in full)
    half = tuple(c // 2 for c in full)
    rows = []
    for y in range(ch):
        for x in range(x0, x0 + iw):
            c = x - x0
            if c >= iw - BARS:
                p = full if c < iw - BARS // 2 else half
            elif 0 <= x - fx < im.width and 0 <= y - fy < im.height:
                p = px[x - fx, y - fy]
                if hi < 200:
                    p = tuple(min(255, max(0, (v - lo) * 255 // (hi - lo))) for v in p)
            else:
                p = (0, 0, 0)
            if int(sl) and y & 1:
                # framework line darkening: 75, 50, 25 %
                p = tuple((v >> 1) + (v >> 2) if sl == '1' else v >> int(sl) - 1 for v in p)
            rows.append('%02X%02X%02X' % p)
    open(out, 'w').write('\n'.join(rows) + '\n')


def lum(p):
    return (p >> 16 & 255) * 0.299 + (p >> 8 & 255) * 0.587 + (p & 255) * 0.114


def meas(path, model, name, ow=None):
    (cw, ch), _, _, iw, ow0 = MODELS[model]
    ow = int(ow or ow0)
    v = [int(s, 16) for s in open(path).read().split()]
    oh = len(v) // ow
    img = [v[y * ow:(y + 1) * ow] for y in range(oh)]
    out = [name]
    for tag, c0, c1 in (('full', iw - BARS, iw - BARS // 2), ('half', iw - BARS // 2, iw)):
        a = int(c0 * ow / iw) + 2
        b = int(c1 * ow / iw) - 2
        col = [sum(lum(img[y][x]) for x in range(a, b)) / (b - a) for y in range(oh)]
        # rows of source line n: centre of the row in source lines rounds to n
        lines = [[] for _ in range(ch)]
        for y in range(oh):
            n = min(ch - 1, max(0, round((y + 0.5) * ch / oh - 0.5)))
            lines[n].append(col[y])
        ls = lines[2:-2]
        peak = [max(l) for l in ls]
        mean = [sum(l) / len(l) for l in ls]
        dark = [min(l) for l in ls]
        mp = sum(peak) / len(peak)
        mm = sum(mean) / len(mean)
        out.append('%s peak %.0f (%.0f-%.0f) mean %.0f (%.0f-%.0f, ripple %.0f%%) dark/peak %.2f (%.2f-%.2f)' % (
            tag, mp, min(peak), max(peak), mm, min(mean), max(mean),
            100 * (max(mean) - min(mean)) / mm,
            sum(dark) / sum(peak), min(d / p for d, p in zip(dark, peak)), max(d / p for d, p in zip(dark, peak))))
    print(' | '.join(out))
    from PIL import Image
    im = Image.new('RGB', (ow, oh))
    im.putdata([(p >> 16, p >> 8 & 255, p & 255) for p in v[:ow * oh]])
    im.save(path.rsplit('.', 1)[0] + '.png')


def flat(path, ih, oh, level=255):
    """Rows of a flat field at level, from the taps alone: phase of output
    row y is the fraction of (y + 1/2) ih / oh - 1/2.  Returns the same
    figures as meas for the full bar."""
    ph, ad = phases(path)
    rows = []
    for y in range(oh):
        s = (y + 0.5) * ih / oh - 0.5
        k = int((s - int(s // 1)) * 256) & 255
        t = ph[k]
        if ad:
            t = [(a * (256 - level) + b * level) / 256 for a, b in zip(t, ad[k])]
        rows.append(min(255, level * sum(t) / 256))
    lines = [[] for _ in range(ih)]
    for y in range(oh):
        lines[min(ih - 1, max(0, round((y + 0.5) * ih / oh - 0.5)))].append(rows[y])
    ls = lines[2:-2]
    peak = [max(l) for l in ls]
    mean = [sum(l) / len(l) for l in ls]
    dark = [min(l) for l in ls]
    mm = sum(mean) / len(mean)
    return (sum(peak) / len(peak), min(peak), max(peak), mm, 100 * (max(mean) - min(mean)) / mm,
            sum(dark) / sum(peak))


def scan(ih, oh, *files):
    for f in files:
        r = flat(f, int(ih), int(oh))
        h = flat(f, int(ih), int(oh), 128)
        print('%-40s peak %3.0f (%3.0f-%3.0f) mean %3.0f ripple %3.0f%% dark/peak %.2f | half: mean %3.0f ripple %3.0f%% dark/peak %.2f' % (
            f.rsplit('/', 1)[-1][:40], *r, h[3], h[4], h[5]))


if __name__ == '__main__':
    if sys.argv[1] == 'scan':
        scan(*sys.argv[2:])
        sys.exit(0)
    cmd = sys.argv[1]
    if cmd == 'coef':
        coef(*sys.argv[2:5])
    elif cmd == 'pic':
        pic(*sys.argv[2:6])
    elif cmd == 'meas':
        meas(*sys.argv[2:6])
