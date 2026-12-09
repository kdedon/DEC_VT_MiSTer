#!/usr/bin/env python3
"""+netrx1 text for vt420-dld2: 132 columns, then a DECDLD of 3 glyphs
(Pcmw 6, Pss 2) named ' @' at 'L'-'N', shown through G0.  Glyph n: line 0
has dot j lit for bit j of n, lines 6-11 a bar in dot 0 (dldchk.py frame 6 1 3 6).
Short enough for the receive buffer: the bench's Comm2 host ignores XOFF.
"""

N0 = 44


def glyph(n):
    return ''.join('~' if (n >> j) & 1 else '?' for j in range(6)) + '/~?????'


print(r'\e[?3h\eP1;%d;1;6;2;2;0;0{ @' % N0 + ';'.join(glyph(n) for n in range(N0, N0 + 3))
      + r'\e\\e( @LMN\e(B', end='')
