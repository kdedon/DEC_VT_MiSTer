# Plot a vertical hold trace (CSV from tb_vhold +trace=) as PNG:
# offset in lines per frame (top) and the step per frame (bottom).
# usage: python3 vholdplot.py trace.csv out.png [lines per frame, default 450]
import csv, sys
from PIL import Image, ImageDraw

rows = list(csv.DictReader(open(sys.argv[1])))
T = int(sys.argv[3]) if len(sys.argv) > 3 else 450
W, H, L, R, TOP, GAP = 1400, 760, 70, 20, 40, 60
PH = (H - TOP - GAP - 40) // 2
ink, mute, grid, line, win, lk = (30, 30, 30), (110, 110, 110), (225, 225, 225), (40, 90, 170), (250, 228, 200), (205, 235, 210)
img = Image.new("RGB", (W, H), (255, 255, 255))
d = ImageDraw.Draw(img)
f0, f1 = int(rows[0]["frame"]), int(rows[-1]["frame"])
xs = lambda f: L + (f - f0) * (W - L - R) / max(1, f1 - f0)

def panel(y0, title, val, lo, hi, ticks, brk):
	ys = lambda v: y0 + PH - (v - lo) * PH / (hi - lo)
	for r in rows:
		f = int(r["frame"]); st = int(r["state"])
		c = lk if st == 4 else win if st == 3 and r["window"] == "1" else None
		if c: d.rectangle([xs(f - 0.5), y0, xs(f + 0.5), y0 + PH], fill=c)
	for t in ticks:
		d.line([L, ys(t), W - R, ys(t)], fill=grid)
		d.text((8, ys(t) - 6), str(t), fill=mute)
	d.text((L, y0 - 18), title, fill=ink)
	prev = None
	for r in rows:
		f = int(r["frame"]); v = val(r)
		if v is None: prev = None; continue
		p = (xs(f), ys(v))
		if prev and (not brk or abs(p[1] - prev[1]) < PH / 2): d.line([prev, p], fill=line, width=2)
		d.ellipse([p[0] - 2, p[1] - 2, p[0] + 2, p[1] + 2], fill=line)
		prev = p
	d.line([L, y0 + PH, W - R, y0 + PH], fill=mute)

def off(r):
	o = int(r["off_lines"])
	return o
def step(r):
	if r["state"] != "3": return None
	return int(r["step16"]) / 16

panel(TOP, "offset (lines, picture shifted down; %d = one turn)   shaded: sync pull window (orange), lock+bounce (green)" % T,
      off, 0, T, [0, T // 4, T // 2, 3 * T // 4, T], True)
vmax = max(int(r["speed16"]) for r in rows) / 16
top = int(vmax + 4)
panel(TOP + PH + GAP, "step per frame while rolling (lines)", step, 0, top, [0, top // 4, top // 2, 3 * top // 4, top], False)
for f in range(f0 - f0 % 50 + 50, f1 + 1, 50):
	d.text((xs(f) - 8, H - 30), str(f), fill=mute)
d.text((W // 2 - 20, H - 16), "frame", fill=ink)
img.save(sys.argv[2])
