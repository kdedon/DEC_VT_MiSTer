#!/usr/bin/env python3
"""Smooth-scroll monotonicity check on a tb_core +scrolllog file.

Each frame lists its rows (first active line, VRAM page, first glyph line,
height).  A page's glyph line 0 sits at line - first glyph line.  From one
frame to the next a page that stays on screen may hold still or move up;
moving down, or up by more than MAXSTEP lines, is a glitch (a page that
scrolled off the top and was reused at the bottom moves down by most of the
screen and is skipped).

  scrollcheck.py LOG [--from US] [--maxstep N] [--min-steps N]
Frames before --from (machine us) are skipped.  Exit 1 on a glitch, or when
fewer than --min-steps upward moves were seen.
"""
import sys


def frames(path):
    cur = None
    for ln in open(path):
        p = ln.split()
        if not p:
            continue
        if p[0] == 'F':
            if cur is not None:
                yield cur
            cur = {'us': int(p[1]), 'rows': [], 'ev': []}
        elif cur is None:
            continue
        elif p[0] == 'R':
            cur['rows'].append((int(p[1]), int(p[2], 16), int(p[3]), int(p[4]), int(p[5])))
        else:
            cur['ev'].append(ln.rstrip())
    if cur is not None:
        yield cur


def tops(fr):
    seen, dup = {}, set()
    for line, page, start, h, st in fr['rows']:
        if st:
            continue
        if page in seen:
            dup.add(page)
        seen[page] = line - start
    for p in dup:
        del seen[p]
    return seen


def main():
    a = sys.argv[1:]
    path = a[0]
    maxstep = int(a[a.index('--maxstep') + 1]) if '--maxstep' in a else 4
    min_steps = int(a[a.index('--min-steps') + 1]) if '--min-steps' in a else 1
    t0 = int(a[a.index('--from') + 1]) if '--from' in a else 0
    prev = None
    bad = moves = n = 0
    hist = {}
    for fr in frames(path):
        if fr['us'] < t0:
            continue
        n += 1
        t = tops(fr)
        if prev is not None:
            dys = {}
            for p, y in t.items():
                if p in prev[1]:
                    dy = y - prev[1][p]
                    if dy > 200 or dy < -200:
                        continue       # reused page
                    dys[p] = dy
            vals = set(dys.values())
            for v in vals:
                hist[v] = hist.get(v, 0) + 1
            up = [v for v in vals if v < 0]
            if up and all(-maxstep <= v < 0 for v in vals if v != 0):
                moves += 1
            glitch = [v for v in vals if v > 0 or v < -maxstep]
            if glitch:
                bad += 1
                if bad <= 10:
                    print('GLITCH frame %d at %d us: moves %s (prev frame at %d us)' %
                          (n, fr['us'], sorted(vals), prev[0]['us']))
                    for e in prev[0]['ev']:
                        print('   prev:', e)
                    for e in fr['ev']:
                        print('   this:', e)
        prev = (fr, t)
    print('%d frames, %d upward steps, %d glitch frames; per-frame moves %s' %
          (n, moves, bad, dict(sorted(hist.items()))))
    if bad or moves < min_steps:
        print('FAIL')
        sys.exit(1)
    print('PASS')


main()
