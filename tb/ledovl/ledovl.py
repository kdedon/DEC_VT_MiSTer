# Panels from the bench runs: every run must give the same panel per light
# pattern and scale, and the panel in units must not depend on the scale;
# writes each PPM as a 4x PNG.
import re, sys, zlib, struct, pathlib

out = pathlib.Path(sys.argv[1])
hashes, runs = {}, {}
for m in re.finditer(r"panel (\d+)x(\d+) leds (\d{4}) scale (\dx\d) hash (\w+) pc (\d)", (out / "run.log").read_text()):
    hashes.setdefault((m[6], m[3]), set()).add(m[5])
    runs.setdefault((m[6], m[3], m[4]), set()).add(m[5])
for (pc, leds, s), hs in sorted(runs.items()):
    print(f"pc {pc} leds {leds} scale {s}: {len(hs)} distinct panel(s)", "ok" if len(hs) == 1 else "FAIL")
if sorted({k[2] for k in runs}) != ["1x1", "2x1", "2x2"]:
    print("FAIL scales", sorted({k[2] for k in runs}))
for (pc, leds), hs in sorted(hashes.items()):
    print(f"pc {pc} leds {leds}, all scales: {len(hs)} distinct panel(s)", "ok" if len(hs) == 1 else "FAIL")
want = [("0", "0000"), ("0", "0101"), ("0", "1111"),
        ("1", "0000"), ("1", "0001"), ("1", "0010"), ("1", "0100"), ("1", "1111")]
if sorted(hashes) != want:
    print("FAIL patterns", sorted(hashes))

def png(path, w, h, rows):
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    raw = b"".join(b"\0" + r for r in rows)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))

Z = 4
for p in sorted(out.glob("*.ppm")):
    d = p.read_bytes()
    _, dims, _, px = d.split(b"\n", 3)
    w, h = map(int, dims.split())
    rows = []
    for y in range(h):
        line = px[y * w * 3:(y + 1) * w * 3]
        big = b"".join(line[x * 3:x * 3 + 3] * Z for x in range(w))
        rows += [big] * Z
    p.with_suffix(".png").write_bytes(png(p, w * Z, h * Z, rows))
print(len(list(out.glob("*.png"))), "PNGs in", out)
