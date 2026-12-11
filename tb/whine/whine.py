"""Checks of the tb_whine outputs; writes WAVs and whine.svg.
usage: whine.py <out dir>"""
import math, os, re, struct, sys, wave

D = sys.argv[1]
CLK = 1e12 / (2 * 5769)
FS_R = CLK / 226
FS_P = 48000
LINE = CLK * 5104016 / 2**24 / 1395
LEVELS = {1: -36.1, 2: -26.6, 3: -18.1}   # designed peak dBFS
fails = []


def load(name):
    b = open(os.path.join(D, name), 'rb').read()
    return list(struct.unpack('<%dh' % (len(b) // 2), b))


def goertzel(x, f, fs):
    """amplitude and phase of f in x (Hann window)"""
    n = len(x)
    w = 2 * math.pi * f / fs
    re_ = im = 0.0
    for i, v in enumerate(x):
        h = 0.5 - 0.5 * math.cos(2 * math.pi * i / n)
        re_ += v * h * math.cos(w * i)
        im -= v * h * math.sin(w * i)
    return 2 * math.hypot(re_, im) / (n * 0.5), math.atan2(im, re_)


def freq(x, fs):
    """rising zero crossings, linear interpolation"""
    t = [i - 1 + (-x[i - 1]) / (x[i] - x[i - 1]) for i in range(1, len(x)) if x[i - 1] < 0 <= x[i]]
    return (len(t) - 1) / ((t[-1] - t[0]) / fs)


def db(a):
    return 20 * math.log10(a / 32768) if a > 0 else -999


def check(ok, msg):
    print(('ok   ' if ok else 'FAIL ') + msg)
    if not ok:
        fails.append(msg)


print('line rate %.3f Hz' % LINE)
for lv in range(4):
    r = load('raw%d.bin' % lv)
    p = load('pcm%d.bin' % lv)
    if lv == 0:
        check(not any(r) and not any(p), 'level 0: core output and 48 kHz output all zero')
        continue
    seg = r[int(FS_R * 1.0):int(FS_R * 3.0)]
    f = freq(seg, FS_R)
    check(abs(f / LINE - 1) < 1e-3, 'level %d: frequency %.2f Hz (%+.4f %%)' % (lv, f, 100 * (f / LINE - 1)))
    w = seg[:int(FS_R * 0.2)]
    a1 = goertzel(w, LINE, FS_R)[0]
    hs = [goertzel(w, k * LINE, FS_R)[0] for k in range(2, 6)]
    thd = math.sqrt(sum(h * h for h in hs)) / a1
    check(thd < 0.01, 'level %d: THD %.3f %% (%.1f dB), H2..H5 %s dBc' % (
        lv, 100 * thd, 20 * math.log10(thd), ' '.join('%.0f' % (20 * math.log10(max(h, 1e-9) / a1)) for h in hs)))
    check(abs(db(a1) - LEVELS[lv]) < 1.5, 'level %d: core %.1f dBFS peak (designed %.1f, wobble included)' % (lv, db(a1), LEVELS[lv]))
    ps = p[int(FS_P * 1.0):int(FS_P * 1.2)]
    ap = goertzel(ps, LINE, FS_P)[0]
    print('     level %d: after audio_out (default filter) %.1f dBFS, %+.1f dB' % (lv, db(ap), db(ap) - db(a1)))
    # wobble: peak level per 10 ms block, 0.5 s..3 s
    blk = int(FS_R * 0.01)
    env = []
    for i in range(int(FS_R * 0.5), len(r) - blk, blk):
        b = r[i:i + blk]
        env.append(db(math.sqrt(2 * sum(v * v for v in b) / blk)))
    m = sum(env) / len(env)
    sd = math.sqrt(sum((e - m) ** 2 for e in env) / len(env))
    check(0.15 < sd < 1.0 and max(env) - min(env) < 3.5,
          'level %d: wobble sd %.2f dB, range %+.2f..%+.2f dB' % (lv, sd, min(env) - m, max(env) - m))
    if lv == 3:
        envs = env
    with wave.open(os.path.join(D, 'whine_level%d.wav' % lv), 'wb') as wv:
        wv.setnchannels(1); wv.setsampwidth(2); wv.setframerate(FS_P)
        wv.writeframes(struct.pack('<%dh' % (len(p) - 9600), *p[9600:]))

# ticks: 256x time base, warm-up 0.47 s; reset again at 1.0 s
log = open(os.path.join(D, 'ticks.log')).read()
tl = [int(t) / 1e6 for t in re.findall(r'tick at (\d+) us', log)]
t = [x - 1e-3 for x in tl]       # since the first reset release
warm = 158730 * 256 / CLK
w1 = [x for x in t if x < warm]
w2 = [x for x in t if 1.0 < x < 1.0 + warm]
late = [x for x in t if warm < x < 1.0]
print('     ticks at %s s; warm-up window %.3f s' % (' '.join('%.3f' % x for x in t), warm))
check(len(w1) >= 2 and len(w2) >= 1 and len(late) <= 1,
      'ticks: %d in warm-up, %d after it, %d after the second reset' % (len(w1), len(late), len(w2)))
# tick part alone (tk.bin, same timing as rawt.bin) against the whine's
# nominal peak (4096 at High)
r = load('tk.bin')
FB = [1000 + 250 * k for k in range(77)]       # 1-20 kHz
pw = [0.0] * len(FB)
lvl = []
for x in w1 + w2:
    i0 = int(x * FS_R)
    seg = r[i0:i0 + int(FS_R * 0.005)]
    for k, f in enumerate(FB):
        pw[k] += goertzel(seg, f, FS_R)[0] ** 2
    n1 = int(FS_R * 0.001)
    rms = math.sqrt(sum(v * v for v in seg[:n1]) / n1)
    nz = [i for i, v in enumerate(seg) if abs(v) > 4]
    lvl.append((db(rms * math.sqrt(2)) - db(4096), db(max(abs(v) for v in seg)) - db(4096), (nz[-1] if nz else 0) / FS_R * 1e3))
for d, pk, ln in lvl:
    print('     tick: first ms %.1f dB, peak %.1f dB re whine peak; %.1f ms' % (d, pk, ln))
def band(lo, hi):
    return 10 * math.log10(sum(p for f, p in zip(FB, pw) if lo <= f < hi) / sum(1 for f in FB if lo <= f < hi))
ref = band(6000, 10000)
bands = [(1000, 4000), (4000, 6000), (6000, 10000), (10000, 14000), (14000, 18000)]
print('     tick spectrum, mean power per bin re 6-10 kHz: ' + ', '.join('%d-%d kHz %+.1f dB' % (lo // 1000, hi // 1000, band(lo, hi) - ref) for lo, hi in bands))
check(all(-24 < d < -12 for d, _, _ in lvl), 'ticks about 18 dB under the whine (first ms)')
check(band(1000, 4000) - ref < -3 and band(14000, 18000) - ref < -6, 'ticks: energy centred on 6-10 kHz')
p = load('pcmt.bin')
with wave.open(os.path.join(D, 'whine_ticks_fast.wav'), 'wb') as wv:
    wv.setnchannels(1); wv.setsampwidth(2); wv.setframerate(FS_P)
    wv.writeframes(struct.pack('<%dh' % (len(p) - 9600), *p[9600:]))

# plot: level 3 spectrum at 48 kHz, envelope
p = load('pcm3.bin')[48000:48000 + 4096]
spec = []
for k in range(1, 2048, 4):
    f = k * FS_P / 4096
    spec.append((f, db(goertzel(p, f, FS_P)[0])))
W, H = 640, 240
pts = ' '.join('%.1f,%.1f' % (40 + f / 24000 * (W - 60), 20 + min(-v, 140) / 140 * (H - 40)) for f, v in spec)
ep = ' '.join('%.1f,%.1f' % (40 + i / len(envs) * (W - 60), H + 140 - (e - min(envs)) * 30) for i, e in enumerate(envs))
svg = f'''<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H + 200}" font-family="sans-serif" font-size="11">
<text x="40" y="14">High, 48 kHz output: spectrum 0-24 kHz, 0 to -140 dBFS</text>
<polyline fill="none" stroke="#2a6" points="{pts}"/>
<text x="40" y="{H + 40}">High, peak level per 10 ms, 0.5-3 s (30 px per dB)</text>
<polyline fill="none" stroke="#26a" points="{ep}"/>
</svg>'''
open(os.path.join(D, 'whine.svg'), 'w').write(svg)
print('FAIL' if fails else 'all checks passed')
