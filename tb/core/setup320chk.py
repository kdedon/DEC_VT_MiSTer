"""VT320 Set-Up keys: each key press gives one LK201 code; Set-Up ends on the
expected highlighted field and hint line.
  setup320chk.py <trace.txt> <vram.hex> <codes hex,...> <field> [<hint>]
"""
import sys

trace, vram, codes, field = sys.argv[1:5]
hint = sys.argv[5] if len(sys.argv) > 5 else None
want = [int(c, 16) for c in codes.split(',')]
ok = True

# one code per press, before the next press
got, cur = [], None
for ln in open(trace):
    f = ln.split()
    if len(f) >= 3 and f[1] == 'KEY' and f[2] == 'down':
        if cur is not None:
            got.append(cur)
        cur = []
    elif len(f) >= 3 and f[1] == 'KBD>' and cur is not None:
        cur.append(int(f[2], 16))
if cur is not None:
    got.append(cur)
for i, w in enumerate(want):
    g = got[i] if i < len(got) else []
    if g[:1] != [w]:
        print('key %d: want %02X, got %s' % (i, w, ' '.join('%02X' % b for b in g)))
        ok = False
if len(got) != len(want):
    print('%d presses, %d codes expected' % (len(got), len(want)))
    ok = False

# screen: highlighted characters have attribute bit 6; title rows (double
# width) are left out
v = [int(x, 16) for x in open(vram).read().split()]
A, B = v[0:0x2000], v[0x2000:0x4000]
hi_txt, rows = '', []
for i in range(26):
    if B[0x1FE0 + i] >> 6:
        continue
    base = ((B[0x1FE0 + i] & 0x1F) << 8) | A[0x1FE0 + i]
    rows.append(''.join(chr(A[base + c]) if 32 <= A[base + c] < 127 else ' ' for c in range(80)))
    hi_txt += ''.join(rows[-1][c] for c in range(80) if B[base + c] & 0x40)
hi_txt = ' '.join(hi_txt.split())
if hi_txt != field:
    print('highlighted %r, want %r' % (hi_txt, field))
    ok = False
if hint and not any(hint in r for r in rows):
    print('no %r on screen' % hint)
    ok = False
print('PASS' if ok else 'FAIL', '%d keys, field %r' % (len(got), hi_txt))
sys.exit(0 if ok else 1)
