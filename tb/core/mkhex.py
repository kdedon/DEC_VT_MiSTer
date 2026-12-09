"""bin -> one-byte-per-line hex; 'nvr' builds the reference default NVR.
  mkhex.py <in.bin> <out.hex>
  mkhex.py --nvr <blaze vt420 mod.rs> <out.hex>
  mkhex.py --img <nvr.hex> <out.nvr>    bench NVR dump -> 512-byte S0 image
"""
import re
import sys
if sys.argv[1] == '--img':
    b = bytes(int(x, 16) for x in open(sys.argv[2]).read().split())
    open(sys.argv[3], 'wb').write(b + b'\xff' * (512 - len(b)))
    sys.exit(0)
if sys.argv[1] == '--nvr':
    src = open(sys.argv[2]).read()
    m = re.search(r'let initial_nvr = hex!\((.*?)\);', src, re.S)
    b = bytes.fromhex(''.join(re.findall(r'"([^"]*)"', m.group(1))).replace(' ', ''))
    b = b + b'\xff' * (128 - len(b))
    out = sys.argv[3]
else:
    b = open(sys.argv[1], 'rb').read()
    if len(b) == 512:                     # S0 NVR image: the EEPROM is sector bytes 0-127
        b = b[:128]
    out = sys.argv[2]
open(out, 'w').write('\n'.join('%02X' % v for v in b) + '\n')
