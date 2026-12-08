#!/usr/bin/env python3
"""Model of the MiSTer HDMI scaler (sys/ascal.vhd) for one core frame.

Geometry follows sys/video_freak.sv (Scale 0..3) and the framework's fit
to the display height; sampling follows ascal: 4 taps p0..p3 around the
output pixel centre, 256 phases, nearest (filter off) or the polyphase
coefficients of a MiSTer filter file. The two axes are separable, so
the frame is scaled row by row and streamed out. Python 3 with Pillow.

  scaler_model.py IN.png [OUT.png] --arx 665 --ary 463 --scale 0 \\
      --hdmi 1920x1080 --hfilter FILE|nearest|area:W [--vfilter ...]
  scaler_model.py --mkfilter W OUT.txt TITLE   (W = 0: nearest)

Prints one line of stroke metrics. Every run of lit pixels in a source
row (a vertical stroke) or column (a horizontal stroke) is scaled alone
on its axis; per source width it gives the scaled width at half level
(min-max), the CV of the peak, of the mass (summed level) and of the
light (mass after gamma 2.2), and the mean count of grey (15-85 %)
pixels per stroke.
"""
import argparse
import math
import statistics
import sys

from PIL import Image

NPH = 256


def load_filter(spec):
    """List of NPH (t0, t1, t2, t3) weights, or None for nearest."""
    if spec in (None, "nearest"):
        return None
    if spec.startswith("area:"):
        # box sampling at 1/w output pixels per input pixel: the weight of
        # p2 rises linearly over w around the midpoint between p1 and p2
        w = float(spec[5:])
        t = []
        for i in range(NPH):
            b = min(1.0, max(0.0, ((i + 0.5) / NPH - 0.5) / w + 0.5))
            t.append((0.0, 1.0 - b, b, 0.0))
        return t
    rows, scale = [], 2
    for line in open(spec):
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        if not rows and s.lower() == "10bit":
            scale = 1
            continue
        if not rows and s.lower() == "adaptive":
            raise SystemExit("adaptive filters are not modelled")
        rows.append(tuple(int(x) * scale / 256.0 for x in s.split(",")[:4]))
    if not rows or NPH % len(rows):
        raise SystemExit("bad filter " + spec)
    return [r for r in rows for _ in range(NPH // len(rows))]


def taps_1d(n_in, n_out, flt):
    """Per output pixel: ((i0, i1, i2, i3), (w0, w1, w2, w3))."""
    res = []
    for j in range(n_out):
        x = (j + 0.5) * n_in / n_out - 0.5
        i1 = math.floor(x)
        ph = min(NPH - 1, int((x - i1) * NPH))
        idx = tuple(min(n_in - 1, max(0, i1 + d)) for d in (-1, 0, 1, 2))
        if flt is None:
            w = (0.0, 1.0, 0.0, 0.0) if ph < NPH // 2 else (0.0, 0.0, 1.0, 0.0)
        else:
            w = flt[ph]
        res.append((idx, w))
    return res


def apply_1d(v, taps):
    out = []
    for (a, b, c, d), (wa, wb, wc, wd) in taps:
        x = v[a] * wa + v[b] * wb + v[c] * wc + v[d] * wd
        out.append(0.0 if x < 0 else 255.0 if x > 255 else x)
    return out


def out_size(iw, ih, arx, ary, scale, W, H):
    """Picture size on the display (video_freak.sv video_scale_int)."""
    if scale == 0 or H // ih == 0:
        oh = H
        ow = H * arx // ary
        if ow > W:
            ow, oh = W, W * ary // arx
        return ow, oh
    oh = ih * (H // ih)
    htarget = oh * arx // ary
    if scale == 1:
        return min(htarget, W), oh
    hint = iw * max(1, htarget // iw)
    if hint > W:
        k = max(1, W // iw)
        hint, oh = iw * k, ih * k
    wres = hint if hint == htarget else hint + iw
    if scale == 2:
        return hint, oh
    return (hint if wres > W else wres), oh


def runs(line, thr):
    rr, a = [], None
    for i, v in enumerate(line):
        if v > thr and a is None:
            a = i
        elif v <= thr and a is not None:
            rr.append((a, i))
            a = None
    if a is not None:
        rr.append((a, len(line)))
    return rr


def lin_(v):
    # display light of an sRGB-coded level (gamma 2.2)
    return (max(0.0, v) / 255.0) ** 2.2


def blur(v, k):
    """Symmetric 3-tap kernel (a, 1 - 2a, a) along a line."""
    if not k:
        return v
    n = len(v)
    return [k * v[max(0, i - 1)] + (1 - 2 * k) * v[i] + k * v[min(n - 1, i + 1)] for i in range(n)]


def stroke_stats(lines, taps, s, bg, acc, pre=0.0):
    """Profiles of the runs of each source line, scaled on its own axis."""
    for line in lines:
        top = max(line)
        if top < bg + 20:
            continue
        rr = runs(line, bg + 0.5 * (top - bg))
        out = apply_1d(blur(line, pre), taps)
        for k, (a, b) in enumerate(rr):
            lv = sum(line[a:b]) / (b - a) - bg
            lo = (rr[k - 1][1] + a) / 2 if k else a - 2
            hi = (b + rr[k + 1][0]) / 2 if k + 1 < len(rr) else b + 2
            x0, x1 = max(0, math.floor(lo * s)), min(len(out), math.ceil(hi * s))
            p = [(o - bg) / lv for o in out[x0:x1]]
            lin = sum(max(0.0, lin_(o) - lin_(bg)) for o in out[x0:x1]) / (lin_(bg + lv) - lin_(bg))
            acc.setdefault(b - a, []).append((sum(1 for q in p if q >= 0.5), max(p),
                                              sum(min(1.0, max(0.0, q)) for q in p),
                                              sum(1 for q in p if 0.15 < q < 0.85), lin))


def summary(acc, s):
    res = {}
    for wd in sorted(acc):
        a = acc[wd]
        if len(a) < 20:
            continue
        col = list(zip(*a))
        res[wd] = dict(n=len(a), ideal=wd * s, w50=statistics.fmean(col[0]), w50sd=statistics.pstdev(col[0]),
                       wmin=min(col[0]), wmax=max(col[0]),
                       peakcv=statistics.pstdev(col[1]) / statistics.fmean(col[1]),
                       masscv=statistics.pstdev(col[2]) / statistics.fmean(col[2]),
                       grey=statistics.fmean(col[3]),
                       lincv=statistics.pstdev(col[4]) / statistics.fmean(col[4]))
    return res


def write_filter(path, w, title):
    """64-phase MiSTer filter file: the area ramp of width w."""
    with open(path, "w") as f:
        how = "p2 rises linearly over %.2f input pixels around the midpoint" % w if w else "nearest"
        f.write("# %s\n# 64 phases: %s\n# Made by tools/scaler_model.py --mkfilter\n" % (title, how))
        for i in range(64):
            if w:
                b = min(1.0, max(0.0, ((i + 0.5) / 64 - 0.5) / w + 0.5))
            else:
                b = 0.0 if i < 32 else 1.0
            t2 = int(round(128 * b))
            f.write("%4d,%4d,%4d,%4d\n" % (0, 128 - t2, t2, 0))


def main():
    if len(sys.argv) == 5 and sys.argv[1] == "--mkfilter":
        write_filter(sys.argv[3], float(sys.argv[2]), sys.argv[4])
        return
    ap = argparse.ArgumentParser()
    ap.add_argument("inp")
    ap.add_argument("out", nargs="?")
    ap.add_argument("--arx", type=int, required=True)
    ap.add_argument("--ary", type=int, required=True)
    ap.add_argument("--scale", type=int, default=0, help="0 normal, 1 V-integer, 2 narrower, 3 wider HV-integer")
    ap.add_argument("--hdmi", default="1920x1080")
    ap.add_argument("--hfilter", default="nearest")
    ap.add_argument("--vfilter", default=None, help="default: the horizontal filter")
    ap.add_argument("--label", default="")
    ap.add_argument("--hpre", type=float, default=0.0, help="in-core horizontal blur (a, 1-2a, a) before the scaler")
    ap.add_argument("--vpre", type=float, default=0.0, help="the same, vertical")
    a = ap.parse_args()
    W, H = (int(x) for x in a.hdmi.split("x"))
    with Image.open(a.inp) as im:
        im = im.convert("RGB")
        iw, ih = im.size
        px = list(im.getdata())
    chans = [[[px[y * iw + x][c] for x in range(iw)] for y in range(ih)] for c in range(3)]
    del px
    hf = load_filter(a.hfilter)
    vf = hf if a.vfilter is None else load_filter(a.vfilter)
    ow, oh = out_size(iw, ih, a.arx, a.ary, a.scale, W, H)
    ht, vt = taps_1d(iw, ow, hf), taps_1d(ih, oh, vf)
    if a.out:
        hrows = [[apply_1d(blur(row, a.hpre), ht) for row in ch] for ch in chans]
        if a.vpre:
            hrows = [[list(c) for c in zip(*[blur(list(col), a.vpre) for col in zip(*ch)])] for ch in hrows]  # ih rows of ow, per channel
        buf = bytearray(W * H * 3)
        x0, y0 = (W - ow) // 2, (H - oh) // 2
        for y, ((i0, i1, i2, i3), (w0, w1, w2, w3)) in enumerate(vt):
            base = ((y0 + y) * W + x0) * 3
            for c in range(3):
                r0, r1, r2, r3 = hrows[c][i0], hrows[c][i1], hrows[c][i2], hrows[c][i3]
                buf[base + c:base + 3 * ow:3] = bytes(
                    min(255, max(0, int(r0[x] * w0 + r1[x] * w1 + r2[x] * w2 + r3[x] * w3 + 0.5))) for x in range(ow))
        Image.frombytes("RGB", (W, H), bytes(buf)).save(a.out)
        del hrows
    lum = [[max(chans[0][y][x], chans[1][y][x], chans[2][y][x]) for x in range(iw)] for y in range(ih)]
    bg = statistics.median(v for row in lum for v in row)
    accv, acch = {}, {}
    stroke_stats(lum, ht, ow / iw, bg, accv, a.hpre)
    stroke_stats([list(c) for c in zip(*lum)], vt, oh / ih, bg, acch, a.vpre)
    sv, sh = summary(accv, ow / iw), summary(acch, oh / ih)

    def fmt(d):
        return " ".join("w%d[%.2f]:%d-%d pk%.1f%% m%.1f%% L%.1f%% g%.2f" % (
            k, v["ideal"], v["wmin"], v["wmax"], 100 * v["peakcv"], 100 * v["masscv"], 100 * v["lincv"], v["grey"])
            for k, v in d.items() if k <= 3)
    print("%s %dx%d -> %dx%d (sx %.3f sy %.3f, aspect %.4f vs %.4f) | V-strokes %s | H-strokes %s" % (
        a.label, iw, ih, ow, oh, ow / iw, oh / ih, ow / oh, a.arx / a.ary, fmt(sv), fmt(sh)), flush=True)


if __name__ == "__main__":
    main()
