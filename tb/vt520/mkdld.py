#!/usr/bin/env python3
"""Host text for the DECDLD tests: 8 soft glyphs for 'L'-'S' (Pcn 44,
crossing the firmware's 30h-character block), shown through G0, G1 by SO,
and in reverse video.  Glyph n: line 0 has dot j lit for bit j of n, lines
6-11 a bar in dot 0, line 12 all 8 dots (dldchk.py reads line 0).

usage: mkdld.py out [Pcmw [Pss [Pcmh [rows]]]]   (defaults 0 0 0 3)
rows 2 drops line 12 (12-line cells).
"""
import sys

E = '\033'
N0 = 44


def glyph(n, rows):
    return '/'.join([''.join('~' if (n >> j) & 1 else '?' for j in range(8)),
                     '~???????', '@' * 8][:rows])


def main():
    a = sys.argv[2:] + ['0'] * 3
    rows = int(sys.argv[5]) if len(sys.argv) > 5 else 3
    dld = (E + 'P1;%d;1;%s;%s;2;%s;0{ @' % (N0, a[0], a[1], a[2])
           + ';'.join(glyph(n, rows) for n in range(N0, N0 + 8)) + E + '\\')
    s = (E + '[2J' + E + '[H' + dld + E + '( @' + 'LMNOPQRS' + E + '(B' + ' plain\r\n'
         + E + ')' + ' @' + chr(14) + 'SRQP' + chr(15) + ' G1\r\n'
         + E + '[7m' + E + '( @' + 'LS' + E + '(B' + E + '[m end')
    open(sys.argv[1], 'wb').write(s.encode('latin-1'))


main()
