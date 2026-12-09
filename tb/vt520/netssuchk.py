#!/usr/bin/env python3
"""Checks for the TD/SMP run with vt-netd (make netref / netssu).

  netssuchk.py LOG PREFIX

LOG is netd_host.cpp's log, PREFIX the screen dumps (<PREFIX>_<ms>.txt).
Times follow netssu.keys and netssu.peer.
"""
import re
import sys

log, pre = sys.argv[1], sys.argv[2]
fails = 0


def check(ok, what):
    global fails
    print(('ok   ' if ok else 'FAIL ') + what)
    fails += not ok


def screen(ms):
    try:
        with open('%s_%s.txt' % (pre, ms)) as f:
            return [l.rstrip('\n').split('|', 1)[-1].rstrip().rstrip('|') for l in f][:26]
    except OSError:
        return None


ev = []                      # (ms, text) of the lines that matter
data_a = 0                   # host data bytes to wire ID A during the burst
burst_t = ris_t = None
reads = {}
line_re = re.compile(r'^\s*([0-9.]+) (.*)$')
with open(log) as f:
    for l in f:
        m = line_re.match(l)
        if not m:
            continue
        t, x = float(m.group(1)), m.group(2)
        if x.startswith('H< data A ') and burst_t is not None and ris_t is None:
            data_a += int(x.split()[3])
            continue
        if x.startswith('H< data') or x.startswith('T> DC4 +'):
            continue
        if x.startswith('P< '):
            k = x.split()
            reads.setdefault(k[1], []).append((t, x.split('"')[1]))
        if x.startswith('P> comm1.s1 burst'):
            burst_t = t
        if x.startswith('P> comm1.s1 text <1B>c'):
            ris_t = t
        ev.append((t, x))


def first(pat, after=0.0, before=1e12):
    for t, x in ev:
        if after <= t < before and pat in x:
            return t
    return None


# 1. Power-up: the closing XON, DSR 85 -> 87, PROBE -> !AAD, enabled
xon = first('T> XON')
st87 = first('netd: comm1: session status 87')
probe = first('H< DC4 !@AB FS')
aad = first('T> DC4 !AAD FS')
en = first('netd: comm1: sessions enabled')
check(None not in (xon, st87, probe, aad, en) and xon < st87 <= probe < aad < en,
      'power-up: XON %s, status 87 %s, PROBE %s, !AAD %s, enabled %s' % (xon, st87, probe, aad, en))

# 2. Sessions: opened by Caps Lock + keypad, one letter typed in each
want = {1: 'a', 2: 'b', 3: 'c', 4: 'd'}
for s in range(1, 5):
    o = first('netd: comm1: session %d open' % s)
    got = ''.join(d for _, d in reads.get('comm1.s%d' % s, []) if _ < (burst_t or 1e12))
    check(o is not None and got == want[s], 'S%d: open at %s, typed %r on comm1.s%d' % (s, o, got, s))
check(not reads.get('comm1'), 'nothing on the plain pty: %r' % reads.get('comm1', [])[:3])

# 3. Each session's text in its own session
for ms, s in ((18300, 4), (19200, 3), (20100, 2), (21000, 1)):
    sc = screen(ms)
    if sc is None:
        check(False, 'screen %d missing' % ms)
        continue
    txt = '\n'.join(sc[:24])
    names = {1: 'one-to-S1', 2: 'two-to-S2', 3: 'three-to-S3', 4: 'four-to-S4'}
    others = [n for k, n in names.items() if k != s and n in txt]
    check(names[s] in txt and not others, 'S%d shown at %d ms: %s, others %s' % (s, ms, names[s] in txt, others))

# 4. 4 KB burst into S1: all of it sent, the end on screen, no overrun
sc = screen(25900) or []
txt = '\n'.join(sc)
check(data_a == 4096, 'burst: %d bytes to S1 on the line' % data_a)
check('comm1.s1   0063' in txt and 'comm1.s1   0062' in txt, 'burst: last lines on screen')
bad = [l for l in sc if 'verrun' in l]
check(not bad and not first('overrun'), 'no overrun: %s' % bad)

# 5. Normal running (Set-Up in and out included): no XON/XOFF, no re-probe
sc = screen(26800) or []
check(any('Set-Up' in l for l in sc), 'Set-Up shown at 26.8 s')
stray = [(t, x) for t, x in ev if en and en < t < (ris_t or 1e12) and
         (x in ('T> XON', 'T> XOFF') or 'sessions down' in x or '!@AB' in x)]
check(not stray, 'no stray XON/XOFF or re-probe before RIS: %s' % stray[:4])

# 6. RIS: the closing XON brings a new PROBE and !AAD
rx = first('T> XON', ris_t or 1e12)
rp = first('H< DC4 !@AB FS', rx or 1e12)
ra = first('T> DC4 !AAD FS', rp or 1e12)
re_en = first('netd: comm1: sessions enabled', ra or 1e12)
check(None not in (ris_t, rx, rp, ra, re_en),
      'RIS at %s: XON %s, PROBE %s, !AAD %s, enabled %s' % (ris_t, rx, rp, ra, re_en))

print('netssuchk: %s' % ('ok' if not fails else '%d failed' % fails))
sys.exit(1 if fails else 0)
