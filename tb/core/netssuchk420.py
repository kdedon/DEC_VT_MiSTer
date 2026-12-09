#!/usr/bin/env python3
"""Checks for TD/SMP on the VT420 with vt-netd inside tb/core.

  netssuchk420.py DIR

DIR holds netd.log, vram_23000.hex (S2 shown) and vram.hex (end, S1 shown).
Times follow netssu420.keys and netssu420.peer.
"""
import os
import re
import subprocess
import sys

d = sys.argv[1]
fails = 0


def check(ok, what):
    global fails
    print(('ok   ' if ok else 'FAIL ') + what)
    fails += not ok


def first(pat):
    with open(os.path.join(d, 'netd.log')) as f:
        for l in f:
            if pat in l:
                return float(l.split()[0])
    return None


def reads(link):
    out = ''
    with open(os.path.join(d, 'netd.log')) as f:
        for l in f:
            m = re.match(r'\s*[0-9.]+ P< (\S+) \d+ "(.*)"$', l)
            if m and m.group(1) == link:
                out += m.group(2)
    return out


def screen(hexfile):
    scr = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'screen.py')
    return subprocess.run([sys.executable, '-I', scr, os.path.join(d, hexfile)],
                          capture_output=True, text=True).stdout


probe = first('T> DC4 !@AB FS')
det = first('netd: comm1: TD/SMP (vt420)')
ans = first('H< DC4 !AAB FS')
ack = first('T> DC4 =!a@ FS')
check(None not in (probe, det, ans, ack) and probe < ans < ack,
      "terminal's PROBE caught: !@AB %s, TD/SMP %s, !AAB %s, =!a@ %s" % (probe, det, ans, ack))
o1, o2 = first('netd: comm1: session 1 open'), first('netd: comm1: session 2 open')
check(None not in (o1, o2) and o2 < o1, 'sessions open: S1 %s, S2 %s' % (o1, o2))
r1, r2 = reads('comm1.s1'), reads('comm1.s2')
check(r1 == 'a' and r2 == 'x', 'typed: %r on comm1.s1, %r on comm1.s2' % (r1, r2))
check(not reads('comm1'), 'nothing on the plain pty')
s2, s1 = screen('vram_23000.hex'), screen('vram.hex')
check('VT420-one-S1' in s1 and 'VT420-two-S2' not in s1, 'S1 screen at the end: own text only')
check('VT420-two-S2' in s2 and 'VT420-one-S1' not in s2, 'S2 screen at 23 s: own text only')
print('netssuchk420: %s' % ('ok' if not fails else '%d failed' % fails))
sys.exit(1 if fails else 0)
