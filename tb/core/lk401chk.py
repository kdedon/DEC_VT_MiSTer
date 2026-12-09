"""VT420 + LK401 trace check (regress chunk vt420-lk401).

  lk401chk.py <trace.txt>

Every E9 to the keyboard is answered BA, the ID is 02 00, and each key
window (from its KEY down to the next one) carries the keyboard and host
bytes listed in WANT.  With a KBSW line (keyboard swapped) only what
follows it counts.
"""
import sys

ev = []
for line in open(sys.argv[1]):
    p = line.split()
    if len(p) >= 2 and p[1] == 'KBSW':
        ev = []
    if len(p) >= 3 and p[1] in ('KBD<', 'KBD>', 'HOSTTX'):
        ev.append((int(p[0]), p[1], int(p[2], 16)))
    elif len(p) >= 4 and p[1] == 'KEY' and p[2] == 'down':
        ev.append((int(p[0]), 'KEY', p[3]))

err = []
nine = 0
for i, (t, k, v) in enumerate(ev):
    if k == 'KBD<' and v == 0xE9:
        nine += 1
        nxt = next((e for e in ev[i + 1:] if e[1] == 'KBD>'), None)
        if not nxt or nxt[2] != 0xBA:
            err.append('E9 at %d us: answer %s' % (t, nxt and '%02X' % nxt[2]))
    if k == 'KBD<' and v == 0xAB:
        ans = [e[2] for e in ev[i + 1:] if e[1] == 'KBD>'][:2]
        if ans != [0x02, 0x00]:
            err.append('AB at %d us: answer %s' % (t, ans))
if nine == 0:
    err.append('no E9 sent')

# per key press: (cell, keyboard bytes wanted in order, host bytes wanted)
WANT = [('2,4', [0xC2], [0x61]),            # a
        ('8,2', [0xAB], []),                # right Shift
        ('2,4', [0xC2], [0x41]),            # Shift a
        ('5,5', [0xAC], []),                # left Alt Function
        ('4,2', [0xB1], []),                # left Compose
        ('2,4', [0xC2], []),
        ('2,0', [0xCC], [0xE6]),            # a e -> ae ligature (Latin-1 E6)
        ('8,3', [0xAD], []),                # right Compose
        ('2,4', [0xC2], []),
        ('2,0', [0xCC], [0xE6])]
keys = [i for i, e in enumerate(ev) if e[1] == 'KEY']
if len(keys) != len(WANT):
    err.append('%d key presses, want %d' % (len(keys), len(WANT)))
for n, (i, (cell, kb, host)) in enumerate(zip(keys, WANT)):
    end = keys[n + 1] if n + 1 < len(keys) else len(ev)
    win = ev[i + 1:end]
    gk = [e[2] for e in win if e[1] == 'KBD>']
    gh = [e[2] for e in win if e[1] == 'HOSTTX']
    ok = ev[i][2] == cell and gk[:len(kb)] == kb and gh == host
    print('KEY %-4s kbd %-14s host %-10s %s' % (ev[i][2], ' '.join('%02X' % b for b in gk),
          ' '.join('%02X' % b for b in gh), 'ok' if ok else 'FAIL'))
    if not ok:
        err.append('key %d (%s)' % (n, cell))
for e in err:
    print(e)
print('PASS' if not err else 'FAIL %d' % len(err))
sys.exit(1 if err else 0)
