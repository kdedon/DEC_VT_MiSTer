"""Blitter commands (each C9 write with the last C0-CF values) of two traces.
  blitcmp.py <bench regs.log> <reference regs.log>"""
import sys, collections
def blits(p):
    r = {}; out = []
    for ln in open(p):
        f = ln.split()
        if len(f) != 5 or f[2].upper() != 'W': continue
        a = f[3].upper(); v = f[4].upper()
        if 'C0' <= a <= 'CF' and a != 'C9': r[a] = v
        if a == 'C9': out.append(v + ':' + ','.join(r.get('C%X' % i, '--') for i in range(16) if i != 9))
    return out
a, b = blits(sys.argv[1]), blits(sys.argv[2])
print(len(a), len(b))
ca, cb = collections.Counter(a), collections.Counter(b)
print('only bench', sum((ca - cb).values()), 'only ref', sum((cb - ca).values()))
for k, v in list((ca - cb).items())[:5]: print('<', v, k)
for k, v in list((cb - ca).items())[:5]: print('>', v, k)
i = next((k for k in range(min(len(a), len(b))) if a[k] != b[k]), None); print('first diff index', i)
