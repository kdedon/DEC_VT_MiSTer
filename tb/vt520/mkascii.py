#!/usr/bin/env python3
"""Host text for the ASCII emulation test: DECTME 5 (WYSE 60/160), then
WYSE sequences: ESC * (clear to NULs), ESC = r c (cursor address, +20h),
ESC G 4 / 8 / 0 (reverse, underline, normal), ESC R (delete line).

usage: mkascii.py out
"""
import sys

E = '\033'


def at(r, c):
    return E + '=' + chr(0x20 + r) + chr(0x20 + c)


s = (E + '[5 ~' + E + '*' + at(2, 10) + 'WYSE 60' + at(3, 10) + E + 'G4' + 'REVERSE' + E + 'G0' + ' normal'
     + at(4, 10) + E + 'G8' + 'UNDER' + E + 'G0' + at(5, 0) + 'line5' + at(1, 70) + 'r1c70'
     + E + 'R' + at(6, 3) + 'end')
open(sys.argv[1], 'wb').write(s.encode('latin-1'))
