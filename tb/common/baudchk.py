#!/usr/bin/env python3
"""Line-rate bench report from a host log.

  baudchk.py STREAM SECTIONS LOG BAUD [--screen TXT --expect TXT]

STREAM is mkbaud.py's output, SECTIONS its stdout, LOG lines
"<us> RX <hex>" (host to terminal) and "<us> TX <hex>[ FE]" (terminal to
host), or tb_core's trace (HOSTRX, HOSTTX).  Each section ends in a
DA request; the k-th DA answer closes the k-th section.  With fewer
answers than sections, each answer (from the last) closes the latest
earlier section whose DA was sent before the answer began.  Per section: bytes, time from its first byte to the answer,
the line-rate bound (10 bits per byte), chars/s and XOFFs.  Sections
sweepN and <name>@N run at the rate of DECSCS code N; their time includes
the bench's pauses.

Exit 1 when a DA answer is missing or malformed, a byte had a framing
error, or (with --screen) the final page differs.
"""
import argparse
import sys

DECSCS = {1: 300, 2: 600, 3: 1200, 4: 2400, 5: 4800, 6: 9600, 7: 19200, 8: 38400, 9: 57600,
          10: 76800, 11: 115200}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('stream')
    ap.add_argument('sections')
    ap.add_argument('log')
    ap.add_argument('baud', type=int)
    ap.add_argument('--screen')
    ap.add_argument('--expect')
    a = ap.parse_args()

    raw = open(a.stream, 'rb').read()
    # stream offset -> index among sent bytes (FFh n pauses are not sent)
    idx, sent, i = {}, 0, 0
    while i < len(raw):
        if raw[i] == 0xFF:
            i += 2
            continue
        idx[i] = sent
        sent += 1
        i += 1
    secs = []
    for ln in open(a.sections):
        n, s, e = ln.split()
        s, e = int(s), int(e)
        ks = [idx[j] for j in range(s, e + 1) if j in idx]
        secs.append((n, ks[0], ks[-1]))

    rx, tx, fe = [], [], 0
    for ln in open(a.log):
        f = ln.split()
        if len(f) < 3 or f[1] not in ('RX', 'TX', 'HOSTRX', 'HOSTTX'):
            continue
        t, d, v = int(f[0]), f[1][-2:], int(f[2], 16)
        if d == 'RX':
            rx.append(t)
        elif d == 'TX':
            tx.append((t, v))
            fe += len(f) > 3
    # tokens from the terminal; XON/XOFF may come inside an answer
    xoff = [t for t, v in tx if v == 0x13]
    tx = [(t, v) for t, v in tx if v not in (0x11, 0x13)]
    das, i = [], 0
    while i < len(tx):
        t, v = tx[i]
        if v == 0x1B and i + 1 < len(tx) and tx[i + 1][1] == 0x5B:
            j = i + 2
            s = ''
            while j < len(tx) and not (0x40 <= tx[j][1] <= 0x7E):
                s += chr(tx[j][1])
                j += 1
            if j < len(tx):
                das.append((tx[j][0], s + chr(tx[j][1]), t))
            i = j
        i += 1
    ok = fe == 0
    print('host sent %d of %d bytes; terminal sent %d bytes, %d DA answers, %d XOFF, %d framing errors'
          % (len(rx), sent, len(tx), len(das), len(xoff), fe))
    print('%-10s %6s %10s %10s %9s %7s %8s %5s  %s' % ('section', 'bytes', 'start us', 'time ms', 'bound ms',
                                                    'ratio', 'char/s', 'XOFF', 'answer'))
    # section -> answer
    own = {k: k for k in range(min(len(das), len(secs)))}
    if len(das) < len(secs):
        own, k = {}, len(secs)
        for j in range(len(das) - 1, -1, -1):
            k -= 1
            while k >= 0 and (secs[k][2] >= len(rx) or rx[secs[k][2]] >= das[j][2]):
                k -= 1
            if k < 0:
                break
            own[k] = j
    for k, (n, s, e) in enumerate(secs):
        if e >= len(rx):
            print('%-8s not sent' % n)
            ok = False
            continue
        if '@' in n:
            baud = DECSCS[int(n.split('@')[1])]
        elif n.startswith('sweep'):
            baud = DECSCS[int(n[5:])]
        else:
            baud = a.baud
        nb = e - s + 1
        t0 = rx[s]
        if k not in own:
            print('%-10s %6d %10d   no DA answer' % (n, nb, t0))
            ok = False
            continue
        t1, ans, _ = das[own[k]]
        good = ans.startswith('?') and ans.endswith('c')
        ok &= good
        dt = (t1 - t0) / 1000.0
        bound = nb * 10 * 1000.0 / baud
        nx = sum(1 for x in xoff if t0 <= x <= t1)
        print('%-10s %6d %10d %10.1f %9.1f %7.2f %8.0f %5d  %s%s' % (n, nb, t0, dt, bound, dt / bound,
              nb / dt * 1000 if dt > 0 else 0, nx, ans, '' if good else '  BAD'))
    if a.screen:
        # bench text dumps: the row's text after the first '|' (up to the next)
        # Some screen dumps print blanks as '.'; the page has none.
        got = [(l.split('|')[1] if '|' in l else l).replace('.', ' ').rstrip() for l in open(a.screen).read().splitlines()]
        exp = [l.replace('.', ' ').rstrip() for l in open(a.expect).read().splitlines()]
        bad = [r for r in range(len(exp)) if r >= len(got) or got[r] != exp[r]]
        print('final page: %s' % ('matches' if not bad else 'rows differ: %s' % bad[:8]))
        for r in bad[:3]:
            print('  row %d got %r' % (r, got[r] if r < len(got) else None))
            print('  row %d exp %r' % (r, exp[r]))
        ok &= not bad
    print('PASS' if ok else 'FAIL')
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
