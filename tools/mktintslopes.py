#!/usr/bin/env python3
"""Regenerate the slope table in rtl/shell/crt/crt_tint.sv from its knots().

Run after changing the knot table:  tools/mktintslopes.py
"""
import pathlib
import re
import sys

SV = pathlib.Path(__file__).resolve().parent.parent / "rtl/shell/crt/crt_tint.sv"
BEGIN = "\t\t\t// BEGIN mktintslopes.py\n"
END = "\t\t\t// END mktintslopes.py\n"
W = 19
MASK = (1 << W) - 1


def knots(src):
    """{grey, phos} -> [knot 0 .. knot 3] as (r, g, b) byte tuples."""
    body = re.search(r"function automatic logic \[95:0\] knots.*?endfunction", src, re.S).group(0)
    table = {}
    for sel, val in re.findall(r"(3'b\d_\d\d|default)\s*:\s*knots\s*=\s*\{([^}]*)\}", body):
        ks = [int(v.split("'h")[1], 16) for v in val.split(",")][::-1]
        key = 7 if sel == "default" else int(sel[3:].replace("_", ""), 2)
        table[key] = [((k >> 16) & 255, (k >> 8) & 255, k & 255) for k in ks]
    assert sorted(table) == list(range(8)), table.keys()
    return table


def q34(k):
    return ((k + 2 * k + 2) >> 2) & 255


def slopes(kt, x):
    """12 slopes, index s * 3 + c, c 0 = blue (bits 7:0), for {hdr, grey, phos} = x."""
    hdr = x >> 3
    k = kt[x & 7]
    kn = [tuple(q34(v) if hdr else v for v in kk) for kk in k] + [k[3]]
    out = []
    for s in range(4):
        for c in range(3):
            ch = 2 - c
            d = kn[s + 1][ch] - kn[s][ch]
            out.append(((d << 10) if hdr else (d * 772)) & MASK)
    return out


def main():
    src = SV.read_text()
    kt = knots(src)
    lines = [BEGIN]
    for x in range(16):
        sel = "default" if x == 15 else f"4'h{x:X}"
        vals = ", ".join(f"19'h{v:05X}" for v in reversed(slopes(kt, x)))
        lines.append(f"\t\t\t{sel + ':':8} sl <= {{{vals}}};\n")
    lines.append(END)
    a, b = src.index(BEGIN), src.index(END) + len(END)
    new = src[:a] + "".join(lines) + src[b:]
    if new != src:
        SV.write_text(new)
        print(f"updated {SV}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
