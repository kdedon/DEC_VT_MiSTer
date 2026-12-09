"""Checks a core-netflow run: the terminal sent XOFF, vt-netd put nothing in
the RX ring after the poll that saw an XOFF until the next XON, the ring
carried a prefix of the flood and the DUART received exactly those bytes,
and the screen holds no error character.
  netflowchk.py <run dir> <flood copy> <min bytes>"""
import os
import re
import subprocess
import sys

d, copy, need = sys.argv[1], sys.argv[2], int(sys.argv[3])
data = open(copy, 'rb').read()
ok = True

xoffs = xons = after = 0
stopped = False
stop_ms = None
ring = bytearray()
for ln in open(os.path.join(d, 'run.log'), errors='replace'):
    m = re.match(r'NETPEER [\d.]+ ms: port 0 (TX|RX) ([0-9A-F]{2})$', ln.strip())
    if not m:
        continue
    ms = ln.split()[1]
    if m.group(1) == 'TX' and m.group(2) == '13':
        xoffs += 1
        stopped = True
        stop_ms = ms
    elif m.group(1) == 'TX' and m.group(2) == '11':
        xons += 1
        stopped = False
    elif m.group(1) == 'RX':
        ring.append(int(m.group(2), 16))
        # one poll sees many vt-netd passes: bytes in the XOFF's poll may precede it
        if stopped and ms != stop_ms:
            after += 1
print('terminal: %d XOFF, %d XON; ring bytes put in while stopped: %d' % (xoffs, xons, after))
if not xoffs or after:
    ok = False

rx = bytes(int(m.group(1), 16) for m in re.finditer(r'DUART A RX ([0-9A-Fa-f]{2})', open(os.path.join(d, 'trace.txt')).read()))
k = len(ring)
pre = bytes(ring) == data[:k] and rx[-k:] == data[:k]
print('ring and DUART A carried %d of %d flood bytes, %s' % (k, len(data), 'in order, none lost' if pre else 'NOT the flood'))
if not pre or k < need:
    ok = False

scr = subprocess.run([sys.executable, '-I', os.path.join(os.path.dirname(__file__), 'screen.py'),
                      os.path.join(d, 'vram.hex')], capture_output=True, text=True).stdout
open(os.path.join(d, 'screen.txt'), 'w').write(scr)
bad = [ln for ln in scr.splitlines() if '.' in ln.split('|', 1)[-1]]
lines = re.findall(r'L(\d{5})', scr)
print('screen: %d flood lines (last %s), %d with error characters' % (len(lines), lines[-1] if lines else '-', len(bad)))
for ln in bad:
    print('  ' + ln)
seq = [int(x) for x in lines]
if seq != list(range(seq[0], seq[0] + len(seq))) if seq else True:
    print('screen: flood lines not consecutive')
    ok = False
if bad or not lines:
    ok = False
print('PASS' if ok else 'FAIL')
sys.exit(0 if ok else 1)
