"""First difference between two register traces (bench vs reference).
  cmptrace.py <bench regs.log> <reference regs.log> [context] [W]
W: writes only (polling loops differ in length with timing).
Lines: "MC bank:pc W|R reg data"; compared without the MC field."""
import sys
wo = len(sys.argv) > 4 and sys.argv[4] == 'W'
def load(p):
    out = []
    for ln in open(p):
        f = ln.split()
        if len(f) == 5 and (not wo or f[2] == 'W'):
            out.append((int(f[0]), ' '.join(f[1:]).upper()))
    return out
a, b = load(sys.argv[1]), load(sys.argv[2])
ctx = int(sys.argv[3]) if len(sys.argv) > 3 else 8
n = min(len(a), len(b))
i = next((k for k in range(n) if a[k][1] != b[k][1]), n)
print(f'{i} matching accesses of {len(a)} / {len(b)}; MC offset at the last match: '
      f'{(a[i-1][0] - b[i-1][0]) if i else 0}')
for k in range(max(0, i - ctx), min(i + ctx, max(len(a), len(b)))):
    x = '%d %s' % a[k] if k < len(a) else ''
    y = '%d %s' % b[k] if k < len(b) else ''
    print(('>> ' if k == i else '   ') + f'{x:34} | {y}')
