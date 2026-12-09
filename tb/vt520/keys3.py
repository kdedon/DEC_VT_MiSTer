#!/usr/bin/env python3
"""A +keys file (set 2) as run520's -k list (set 3), Set-Up keys only."""
import sys

S3 = {'04': '17', '72': '60', '75': '63', '6B': '61', '74': '6A', '5A': '5A'}
ev = []
for line in open(sys.argv[1]):
    f = line.split()
    if len(f) >= 3 and not line.startswith('#'):
        ev.append('%s:%s%s' % (f[0], '' if f[2] == '1' else '~', S3[f[1].upper()]))
print(','.join(ev))
