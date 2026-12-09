#!/usr/bin/env python3
# Check the tone output (tb_vt520 +snd=) against expected notes.
#   cmpsnd.py <snd file> <label>,<from ms>,<to ms>,<ms>,<ms tolerance>,<Hz>,<amplitude> ...
# A note is a run of the square wave at one pitch; it ends at silence or a
# pitch change.  Each expectation needs exactly one note starting in its
# window, with the duration, frequency (0.5 %) and peak amplitude; every
# note must match an expectation.
import sys

CLK = 86_666_667

def notes(path):
    ev = [tuple(int(x) for x in l.split()) for l in open(path) if l.strip()]
    out, cur = [], None
    for i, (t, v) in enumerate(ev):
        if cur is not None:
            cur['edges'].append(t)
        if v == 0:
            if cur is not None:
                out.append(cur)
            cur = None
        elif cur is None:
            cur = {'t0': t, 'edges': [t], 'amp': abs(v)}
        else:
            cur['amp'] = max(cur['amp'], abs(v))
    if cur is not None:
        out.append(cur)
    # split on pitch changes (half periods differing by more than 2 %)
    res = []
    for n in out:
        e = n['edges']
        # whole half periods only: the last edge is the cut to silence
        h = [b - a for a, b in zip(e[:-1], e[1:-1])]
        # the first half period of a run may be up to one prescaler tick
        # short, so a run's reference is its second
        start = 0
        for k in range(start + 2, len(h)):
            ref = h[start + 1]
            if abs(h[k] - ref) > 0.02 * ref and k + 1 < len(h) and k >= start + 2:
                res.append((e[start], e[k], h[start:k], n['amp']))
                start = k
        res.append((e[start], e[-1], h[start:], n['amp']))
    return [{'ms': a / CLK * 1e3, 'dur': (b - a) / CLK * 1e3,
             'hz': CLK / (2 * sum(h[1:]) / len(h[1:])) if len(h) > 1 else 0.0, 'amp': amp} for a, b, h, amp in res]

def main():
    got = notes(sys.argv[1])
    used, bad = set(), []
    for spec in sys.argv[2:]:
        lab, t0, t1, dur, dtol, hz, amp = spec.split(',')
        t0, t1, dur, dtol, hz, amp = float(t0), float(t1), float(dur), float(dtol), float(hz), int(amp)
        m = [i for i, n in enumerate(got) if t0 <= n['ms'] <= t1]
        if len(m) != 1:
            bad.append('%s: %d notes in %g-%g ms' % (lab, len(m), t0, t1))
            continue
        used.add(m[0])
        n = got[m[0]]
        ok = abs(n['dur'] - dur) <= dtol and abs(n['hz'] - hz) <= 0.005 * hz and n['amp'] == amp
        print('%-8s %9.2f ms  %7.2f ms  %7.1f Hz  %5d  %s' % (lab, n['ms'], n['dur'], n['hz'], n['amp'], 'ok' if ok else
              'want %g ms, %g Hz, %d' % (dur, hz, amp)))
        if not ok:
            bad.append(lab)
    for i, n in enumerate(got):
        if i not in used:
            print('extra    %9.2f ms  %7.2f ms  %7.1f Hz  %5d' % (n['ms'], n['dur'], n['hz'], n['amp']))
            bad.append('extra note at %.1f ms' % n['ms'])
    print('cmpsnd:', 'FAIL ' + '; '.join(bad) if bad else 'ok')
    sys.exit(1 if bad else 0)

main()
