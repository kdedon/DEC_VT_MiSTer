#!/usr/bin/env python3
# Scroll region edge test: scrcol.py gen DIR | scrcol.py check DIR
# gen writes DIR/in.pgm (random bitmap rows 0-599), DIR/scr.ev (up scrolls, an
# erase, down scrolls with the Y offset) and DIR/exp.pgm (the expected bitmap);
# check compares DIR/out.pgm.
import random, sys

W, H = 1024, 2048
# (PXMN, PXMX, PYMN, PYMX, left / right scroll boundary, n or None = erase, fill, down)
STEPS = [
    (0x004, 0x324, 0, 480, 0x00, 0xFF, 2, 0x0000, 0),      # the firmware's text scroll
    (0x00C, 0x31A, 16, 200, 0x0F, 0xF0, 5, 0x5A5A, 0),     # partial edge words
    (0x10C, 0x112, 300, 340, 0xC3, 0xFF, None, 0x3C96, 0), # erase, both edges in one word
    (0x004, 0x324, 0, 480, 0x00, 0xFF, 20, 0x0000, 1),     # the firmware's insert line
    (0x00C, 0x31A, 16, 200, 0x0F, 0xF0, 7, 0x5A5A, 1),     # down, edge words, offset wraps
    (0x00C, 0x31A, 100, 470, 0x0F, 0xF0, 3, 0x0F0F, 0),    # up with an offset (device rows)
]
XL, YL = 0x340, 0x20A
INIT = """C 72 7F
C 72 7F
C 72 FF
W 0001 0000
W 0002 0000
W 0010 0000
W 0011 01E0
W 0012 01F4
W 0013 0000
W 002F 3FFF
W 0030 3FFF
W 0035 014D
W 0036 0340
W 0037 020A
W 0038 2010
W 0039 003E
W 003A 3888
W 003B 49CE
W 003C 29DC
W 003D 31FC
W 003E 0000
W 003F 00A0
W 0031 11F3
W 0032 21F4
W 0033 31FA
W 0034 020D
W 0007 0060
W 0008 0182"""


def region(xmn, xmx, lsb, rsb):
    """Pixels the Vipers change: words PXMN >> 3 .. (PXMX - 1) >> 3, edge words by mask."""
    x0, x1 = xmn & ~7, ((xmx + 7) & ~7) if xmx > xmn else xmn & ~7
    out = []
    for x in range(x0, x1):
        g, b = x >> 3, x & 7
        if g == xmn >> 3:
            on = not (lsb >> b) & 1
        elif g == xmx >> 3:
            on = not (rsb >> b) & 1
        else:
            on = True
        if on:
            out.append(x)
    return out


def gen(d):
    rnd = random.Random(340)
    bm = bytearray(W * H)
    for i in range(600 * W):
        bm[i] = rnd.randrange(16)
    open(d + "/in.pgm", "wb").write(b"P5\n1024 2048\n255\n" + bytes(p * 17 for p in bm))
    ev, t, of = [], 1000, 0

    def dev(x, y):
        return ((y + of) % YL if y < YL and x < XL else y) * W + x
    for l in INIT.split("\n"):
        ev.append("%d %s" % (t, l)); t += 20
    for xmn, xmx, ymn, ymx, lsb, rsb, n, fill, dn in STEPS:
        t += 100
        for r, v in ((0x8B, fill), (0x8C, 0x8C00 | lsb), (0x8D, 0x8D00 | rsb)):
            ev += ["%d W 0007 %04X" % (t, v), "%d W 0008 01%02X" % (t + 10, r)]; t += 20
        for r, v in ((0x0E, xmn), (0x0F, xmx), (0x10, ymn), (0x11, ymx)):
            ev.append("%d W %04X %04X" % (t, r, v)); t += 20
        if dn:
            of = (of - n) % YL
            ev.append("%d W 0013 %04X" % (t, of)); t += 20
        ev.append("%d W 0014 %04X" % (t, 0x2000 if n is None else n | dn << 12)); t += 20
        t += 150000 if dn else 40000                   # the scroll runs at vblank
        ev.append("%d R 0003 0000" % t)
        xs = region(xmn, xmx, lsb, rsb)
        if dn:
            # everything but the region moves up in memory rows; the region top fills
            ins = set(xs)
            for y in range(YL - n):
                for x in range(XL):
                    if not (ymn <= y < ymx and x in ins):
                        bm[dev(x, y)] = bm[dev(x, y + n)]
            ymx = min(ymx, ymn + n)
        elif n is not None:
            for y in range(ymn, ymx - n):
                for x in xs:
                    bm[dev(x, y)] = bm[dev(x, y + n)]
            ymn = ymx - n
        for y in range(ymn, ymx):
            for x in xs:
                bm[dev(x, y)] = 15 if (fill >> (x & 15)) & 1 else 0
    open(d + "/scr.ev", "w").write("\n".join(ev) + "\n")
    open(d + "/exp.pgm", "wb").write(b"P5\n1024 2048\n255\n" + bytes(p * 17 for p in bm))


def check(d):
    a, b = open(d + "/exp.pgm", "rb").read(), open(d + "/out.pgm", "rb").read()
    o = len(a) - W * H
    bad = [((i - o) % W, (i - o) // W) for i in range(o, len(a)) if a[i] != b[i]]
    for x, y in bad[:10]:
        print("x %d y %d: expected %X, got %X" % (x, y, a[o + y * W + x] // 17, b[o + y * W + x] // 17))
    print("%d pixels differ" % len(bad))
    print("SCROLL PASS" if not bad else "SCROLL FAIL")
    sys.exit(1 if bad else 0)


(gen if sys.argv[1] == "gen" else check)(sys.argv[2])
