"""Aligned difference of two register write traces (bench vs reference),
ignoring MC and interleaving shifts of up to a few accesses.
  difftrace.py <bench regs.log> <reference regs.log> [max hunks]"""
import difflib
import sys
def load(p):
    r = []
    for ln in open(p):
        f = ln.split()
        if len(f) == 5 and f[2] == 'W':
            r.append((f[0], ' '.join(f[1:]).upper()))
    return r
a, b = load(sys.argv[1]), load(sys.argv[2])
n = min(len(a), len(b))
b = b[:n + 200]
mx = int(sys.argv[3]) if len(sys.argv) > 3 else 10
sm = difflib.SequenceMatcher(None, [x[1] for x in a], [x[1] for x in b], autojunk=False)
k = 0
for op, i1, i2, j1, j2 in sm.get_opcodes():
    if op == 'equal':
        continue
    print(f'{op} bench {i1}-{i2} ref {j1}-{j2}')
    for x in a[i1:i1 + 6]:
        print('  < %s %s' % x)
    for x in b[j1:j1 + 6]:
        print('  > %s %s' % x)
    k += 1
    if k >= mx:
        break
print(f'bench {len(a)} writes, ref {len(b)} (cut)')
