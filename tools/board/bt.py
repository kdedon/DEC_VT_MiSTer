#!/usr/bin/env python3
"""Host helpers for scripts/board-release.sh.

  bt.py cfg MODEL [--comm2] [--comm3] OUT    OSD status (DEC_VT_v2.CFG, as Main loads it)
  bt.py mgl RBF NVRPATH OUT                  launcher: rbf, NVR on S0 (no setname: DEC_VT's config)
  bt.py ref FRAME OUT.png                    bench frame in the board's colours
  bt.py cmp SHOT.png REF [DIFF.png]          pixel compare; exit 1 if any differ
  bt.py ppm SHOT.png OUT.ppm                 screenshot as PPM (dldchk.py)
  bt.py same A.png B.png                     exit 0 if the two shots are equal
  bt.py refs W DIR                           the regress run W's last frames as DIR/<check>.png
  bt.py da STREAM ANSWERS                    one DA answer per DA request

Bench frames: tb/core PPM (background, normal, bold in its own palette),
tb/vt520 PGM (levels 0, 85, 170, 255) and the VT525's PPM (RAMDAC colour).
The board shows the same rasters through crt_tint with every effect off
(Border Off, Phosphor Amber): level n to knot n.  PNG references are
board screenshots, used as they are.
"""
import os
import re
import sys

from PIL import Image

# crt_tint amber knots: levels 0, 85, 170, 255
AMBER = [(0x0A, 0x0A, 0x0A), (0x5A, 0x3F, 0x07), (0xAA, 0x75, 0x04), (0xFF, 0xB3, 0x0B)]
# tb/core's frame palette: background, normal (pix 1), bold (pix 2)
CORE = {(10, 10, 10): AMBER[0], (207, 159, 64): AMBER[2], (249, 218, 76): AMBER[3]}

MODELS = {'vt320': 0, 'vt330': 1, 'vt340': 2, 'vt420': 3, 'vt510': 4, 'vt520': 5, 'vt525': 6}


def setbits(st, hi, lo, v):
    for i in range(hi - lo + 1):
        b = lo + i
        st[b // 8] = (st[b // 8] & ~(1 << (b % 8))) | (((v >> i) & 1) << (b % 8))


def cmd_cfg(a):
    model, out = a[0], a[-1]
    st = bytearray(16)
    setbits(st, 21, 19, MODELS[model])
    setbits(st, 15, 13, 2)                       # Comm1: Network (vt-netd)
    setbits(st, 18, 16, 3 if '--comm2' in a else 0)
    setbits(st, 24, 22, 3 if '--comm3' in a else 0)
    setbits(st, 51, 51, 1)                       # Network lines: Raw (pty)
    setbits(st, 57, 56, 1)                       # Border: Off (the text area)
    # all else 0: Amber, every CRT effect off, LED overlay off, LK201
    open(out, 'wb').write(bytes(st))


def cmd_mgl(a):
    rbf, nvr, out = a
    open(out, 'w').write(
        '<mistergamedescription>\n'
        '\t<rbf>%s</rbf>\n'
        '\t<file delay="1" type="s" index="0" path="%s"/>\n'
        '</mistergamedescription>\n' % (rbf, nvr))


def load(p):
    """RGB rows of a bench frame or screenshot, in board colours."""
    d = open(p, 'rb').read(2)
    im = Image.open(p)
    w, h = im.size
    if d == b'P5':
        lv = {0: AMBER[0], 85: AMBER[1], 170: AMBER[2], 255: AMBER[3]}
        px = list(im.convert('L').getdata())
        bad = set(px) - set(lv)
        if bad:
            raise SystemExit('%s: levels %s not in 0/85/170/255' % (p, sorted(bad)[:4]))
        return w, h, [lv[v] for v in px]
    px = list(im.convert('RGB').getdata())
    if d == b'P6' and set(px) <= set(CORE):
        return w, h, [CORE[v] for v in px]
    return w, h, px


def cmd_ref(a):
    w, h, px = load(a[0])
    im = Image.new('RGB', (w, h))
    im.putdata(px)
    im.save(a[1])


def cmd_cmp(a):
    sw, sh, s = load(a[0])
    rw, rh, r = load(a[1])
    # tb/vt520 dumps a fixed 802 x 480: a shorter raster (VT510, 432 lines)
    # leaves background below it
    if sw == rw and sh < rh and set(r[sw * sh:]) == {AMBER[0]}:
        rh, r = sh, r[:sw * sh]
    if (sw, sh) != (rw, rh):
        print('size %dx%d, reference %dx%d' % (sw, sh, rw, rh))
        return 1
    bad = [i for i in range(len(s)) if s[i] != r[i]]
    if not bad:
        print('0 of %d px differ' % len(s))
        return 0
    xs = [i % sw for i in bad]
    ys = [i // sw for i in bad]
    print('%d of %d px differ, x %d-%d, y %d-%d' % (len(bad), len(s), min(xs), max(xs), min(ys), max(ys)))
    if len(a) > 2:
        im = Image.new('RGB', (sw, sh))
        im.putdata([(255, 0, 0) if s[i] != r[i] else tuple(c // 3 for c in r[i]) for i in range(len(s))])
        im.save(a[2])
    return 1


def cmd_ppm(a):
    Image.open(a[0]).convert('RGB').save(a[1], 'PPM')


def cmd_same(a):
    x, y = Image.open(a[0]).convert('RGB'), Image.open(a[1]).convert('RGB')
    return 0 if x.size == y.size and x.tobytes() == y.tobytes() else 1


def last(d, pat):
    f = sorted(n for n in os.listdir(d) if re.fullmatch(pat, n)) if os.path.isdir(d) else []
    return os.path.join(d, f[-1]) if f else None


# check -> (regress chunk directory, frame); only where the bench's last
# frame is the settled screen the board check ends on
SIMREFS = {
    'boot-vt320': ('vt320', r'frame_\d+\.ppm'),
    'boot-vt510': ('vt510', r'f_end\.pgm'),
    'boot-vt520': ('vt520', r'f_end\.pgm'),
    'boot-vt525': ('vt525', r'f_end\.ppm'),
    'dld-vt420': ('vt420-dld', r'frame_\d+\.ppm'),
    'dld-vt320': ('vt320-dld', r'frame_\d+\.ppm'),
    'dld-vt520': ('vt520-dld', r'f_end\.pgm'),
    'dld-vt525': ('vt525-dld', r'f_end\.ppm'),
    'ascii-vt520': ('vt520-ascii', r'f_16000\.pgm'),
    'baud-vt420': ('vt420-baud', r'frame_\d+\.ppm'),
    'baud-vt320': ('vt320-baud', r'frame_\d+\.ppm'),
}


def cmd_refs(a):
    w, out = a
    os.makedirs(out, exist_ok=True)
    for c, (d, pat) in sorted(SIMREFS.items()):
        f = last(os.path.join(w, d), pat)
        if f:
            cmd_ref([f, os.path.join(out, c + '.png')])
            print('%-12s %s' % (c, f))
        else:
            print('%-12s no frame in %s' % (c, os.path.join(w, d)))


def cmd_da(a):
    s, ans = open(a[0], 'rb').read(), open(a[1], 'rb').read()
    n = len(re.findall(rb'\x1b\[0?c', s))
    got = re.findall(rb'\x1b\[\?[0-9;]*c', ans)
    other = re.sub(rb'\x1b\[\?[0-9;]*c|[\x11\x13]', b'', ans)
    print('%d DA requests, %d answers%s' % (n, len(got), ', other bytes %r' % other[:16] if other else ''))
    return 0 if len(got) == n and len(set(got)) <= 1 and not other else 1


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    f = globals().get('cmd_' + sys.argv[1])
    if not f:
        print(__doc__)
        return 2
    return f(sys.argv[2:]) or 0


if __name__ == '__main__':
    sys.exit(main())
