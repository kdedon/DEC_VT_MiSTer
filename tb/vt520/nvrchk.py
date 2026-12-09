"""nvrchk.py SCREEN.txt NVR.hex REF.bin [OUT.bin]: the erased-NVR test (testnvr).

SCREEN (+snap text after power-up) must show "Selftest OK" and no NVR error;
NVR.hex (+nvrout) must equal REF byte for byte.  OUT: NVR.hex as binary."""
import re
import sys

scr = open(sys.argv[1], errors='replace').read()
st = bool(re.search(r'S+e+l+f+t+e+s+t+ +O+K+', scr))
err = 'NVR' in scr.upper().replace(' ', '')
got = bytes(int(l, 16) for l in open(sys.argv[2]) if l.strip() and not l.startswith(('//', '@')))
ref = open(sys.argv[3], 'rb').read()
if len(sys.argv) > 4:
    open(sys.argv[4], 'wb').write(got)
diff = [i for i in range(max(len(got), len(ref))) if got[i:i + 1] != ref[i:i + 1]]
bad = []
if not st:
    bad.append('no Selftest OK')
if err:
    bad.append('NVR message on screen')
if diff:
    bad.append('%d bytes differ from %s, first at 0x%03X' % (len(diff), sys.argv[3], diff[0]))
print('testnvr: ' + ('FAIL ' + '; '.join(bad) if bad else 'ok (Selftest OK, saved image = reference)'))
sys.exit(1 if bad else 0)
