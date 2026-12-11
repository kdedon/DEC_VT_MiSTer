# CRT effects: implementation

How the core imitates a CRT tube: afterglow, glow, noise, glass, curvature,
burn-in, loss of vertical hold and the visible border. This page describes
the RTL in `rtl/shell/crt/` stage by stage, for readers of the code and for
anyone checking how an effect is computed. For what the OSD options look
like, see [crt-guide.md](crt-guide.md).

## Overview

```
model video -> crt_window -> crt_vhold -> crt_fx -> crt_aspect/video_freak -> VGA_*
                (DEC_VT.sv)  (DEC_VT.sv)
```

| Block | Role |
|---|---|
| `crt_window` | widens the active picture to the part of the raster the tube showed; Invert |
| `crt_vhold` | now and then lets the picture roll (vertical hold) |
| `crt_fx` | the look of the tube: nine stages, below |
| `crt_aspect` | tells the scaler the picture's physical shape |

Common rules:

- Everything runs on `clk_sys` with the pixel enable `ce_pix` (at least 2
  clocks per pixel).
- Every stage is registered under `ce_pix` and has a fixed latency.
- With all effects off the output equals the input, delayed.

Number formats: "8.2" and "8.4" are fixed point with 8 integer bits and 2
or 4 fraction bits per colour channel. Option values are listed in OSD
order, e.g. "Low, Mid, High".

## crt_fx chain

| # | Module | Does | Latency (pixels) |
|---|---|---|---|
| 1 | `crt_lum` | mono pixel codes 0/1/2/3 (background, normal, bold, dim) to luminance 0/170/255/85; VT330 grey n to 85n; colour (VT340, VT525) passes | 1 |
| 2 | `crt_persist` | afterglow, burn-in, HDR flash | 5 |
| 3 | `crt_glow` | glow, HDR local limit | 1 line + 12 |
| 4 | `crt_noise` | pixel noise, flicker, glow noise | 5 |
| 5 | `crt_tint` | phosphor colour (mono), HDR scale | 3 |
| 6 | `crt_glass` | floor, vignette, roll band, burn ghost; out 8.2 | 15 |
| 7 | `crt_warp` | curvature, wobble, breathing, edge ripple; coverage, edge fade, corners as a mask m; out 8.4 | 12 lines + 27 |
| 8 | `crt_mask` | RGB x m / 256, rounded, 8.4 | 2 |
| 9 | `crt_dither` | to 8 bits: TPDF dither or rounding | 2 |

Whole chain: 13 lines + 71 pixels.

- Line buffers are addressed by the pixel count since the rising edge of
  hs, so de, hs and vs travel with the picture and any line up to 2048
  pixels works.
- Blanking leaves the chain black.

### crt_lum, crt_tint

`crt_tint` turns mono luminance into RGB. Each phosphor has four colour
knots, at luminance 0, 85, 170 and 255:

| Knot | Colour |
|---|---|
| 0 | background 0A0A0A |
| 85 | midpoint of background and normal |
| 170 | normal |
| 255 | bold |

- VT330 grey level n uses the phosphor at 85n (n/3 of full).
- Between knots: `knot + round(d * t * 772 / 65536)`, exact at every knot
  for |d| <= 255.
- Glow lifts luminance between knots, so halos follow the phosphor's
  colour curve.
- Colour passes.

### crt_persist

Afterglow and burn-in, mono only: colour models make no DDR3 access.

**Levels.** Each pixel has a 4-bit level on a log scale.

| Level | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 | 12 | 13 | 14 | 15 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Brightness | 0 | 4 | 10 | 18 | 28 | 40 | 55 | 72 | 92 | 114 | 140 | 170 | 188 | 208 | 230 | 255 |

Normal text is level 11, bold 15, VT330 grey 1 is 7.

**Per pixel**, with old level L:

- decayed D = max(L - step, 0);
- target T = the highest level not brighter than the luminance;
- shown: max(luminance, bright(D));
- stored: max(D, T).

| Persistence | Step per frame | Normal text dark after about |
|---|---|---|
| Short | 2 | 6 frames |
| Medium | 1 | 11 frames |
| Long | 1 every second frame | 22 frames |

**Store.** One byte per pixel in DDR3: level in bits 3:0, burn in bits 7:4.

- Line y (0..1023) is 2048 bytes at byte 0x30600000 + 2048 y (word
  0x060C0000 + 256 y).
- The store is tied to the text area: the first text pixel is store pixel
  80 of line 64, whatever the border (up to 80 pixels, 64 lines before it).
  The position is measured from the text flag each frame.
- Lines are fetched and written from their first store word.

**Line engine.** Two ping-pong buffers of 2 x 256 x 64 bits.

- At the end of active line y: write back line y from bank y&1, then fetch
  line y + 2 into bank y&1. At vs: fetch lines 0 and 1.
- Bursts up to 128 words.
- A line whose fetch is late is shown without afterglow and not written
  back; nothing waits for DDR3.
- VT420 at 70 Hz: about 23 MB/s each way.
- The first frame after persistence turns on, or after the width or line
  count changes, ignores the stored levels.
- Settings are read at vs.

**Burn-in.** Burn b (0..15) darkens a pixel:
shown = max(luminance, afterglow) x (256 - b K / 16) / 256,
K = 27, 55, 96 (Low, Mid, High).

- `burn_o` carries b through the glow to `crt_glass` for the ghost.
- The engine runs when persistence or burn is on; with persistence off it
  only fetches.
- Stored burn counts only after an image has loaded since power-up
  (`bvalid`).

**Burn image load** (`crt_burnld`, S1, read-only):

- Per request the next sector goes into a 64 x 32 MLAB buffer (top nibble
  of each byte).
- At the next frame start persistence and burn turn off and the active
  area is written line by line, ceil(w / 8) words per line, level nibbles
  0. Sectors past the file end are zeros.
- Eject (size 0) invalidates the burn.
- Nothing is written back to the SD card.

**Burn file.** One byte per pixel, row-major, the model's text size. Lines
are padded with zeros to a multiple of 8 bytes (VT5xx 802 to 808). Either
raw `.BRN`, or PGM P5 with a 512-byte header (sector 0 is skipped when the
file starts with "P5").

| Model | Size |
|---|---|
| VT320 | 1200 x 300 |
| VT330 | 800 x 500 |
| VT420 | 800 x 417 |
| VT510/VT520 | 802 x 480 |

`tools/mkburn.py image|text ... --model <m>` makes them; examples are in
`tools/burn-examples/`.

### crt_glow

Per channel:

- Blur 1-4-6-4-1 horizontally (taps 2 apart on the VT320) x 1-2-1
  vertically.
- The blur is scaled 0, 1/2, 3/4, 1 and added to the sharp pixel,
  saturating; nothing in blanking.
- Glow style Bloom adds the blur. Halo adds max(0, blur - sharp), so a
  flat area keeps its level (kernel sums are multiples of 16 and 4) and
  the result never exceeds the blur.
- Line buffers: 2048 x 55 and 2048 x 24 bits.

### crt_noise

A 16-bit XNOR LFSR per pixel, on luminance (mono) or each channel.

| Noise | Rule |
|---|---|
| Glow noise | the light the glow added moves by 1/4, 3/8, 1/2 of itself, on/off and sign random; a quarter of that where the halo is 112 or more |
| Pixel noise | lit pixels x (256 + (nibble - 8) x 1/1.5/2)/256; a quarter in bright runs (3 pixels >= 224); 0 and blanking untouched |
| Flicker | 64-frame triangle, +-1/2/3 of 256 |

### crt_glass

The faceplate and the room light on it.

- Position x/y and the active size come from de; 2^20/w and 2^20/h are
  computed by `crt_rcp` each frame.
- r^2 is normalised per axis: 1 at an edge centre, 2 in a corner.
- Floor: G = 10, 18, 28 x (1 - 15/64 r^2).
- Vignette: 1 - r^2/64, /32, /16.
- Screen blend: p + G (1 - p), p = picture x vignette.
- Roll band: a 66-line triangle, up to 8 levels, one line down per frame.
- Burn ghost: per channel G (1 - g a), g = ghost x 26, 51, 90 / 65536,
  a = 1/2, 1, 2 for R, G, B.
- The output keeps two fraction bits.

### crt_warp, crt_lines, crt_mask, crt_dither

The warp writes the picture into a 24-line ring and reads each output pixel
from its source position, bilinear in x and y (1/64 pixel). Output timing
is the input 12 lines later, so the source may be 11 lines either side.
`crt_lines` rebuilds de/hs/vs for that delay from the level at hs and the
first two changes per line.

**Curvature.** Source = p (a + b r^2), p from the centre, a = 1/(1+k),
b = k/(1+k), k = 1/64, 1/32, 1/24. k = 1/24 moves a corner 10 lines at 500
lines: that sets the 24-line ring.

**Breathing.** x is scaled by 1 - e. e = last frame's mean of
max(R, G, B) of the tint output x 1/64, 1/32, 1/16, with an 8-frame lag.

**Wobble.** Every third frame two random lines move 3/16, 6/16, 10/16
pixel.

**Edge ripple.** Per line an error e enters the horizontal scale together
with breathing's (scale 1 - breathing - e).

- A spike puts x = +-(A/2 .. A) into
  e(n) = x(n) + 5/8 e(n-1) - 3/8 e(n-2); A = 0.5, 1, 2 % of the width.
- e is cleared 15 lines after the last spike.
- A 32-bit LFSR at each line end starts a spike with probability 16, 48,
  144 in 2^20. One in four starts a burst of 1-3 more, 4-19 lines apart.
- The scale changes only in blanking.

**Mask m.** The product of three terms, in source coordinates; 256 in
blanking.

- Coverage: the share of the four taps inside the picture (anti-aliased
  bowed edge, black outside).
- Edge fade: smoothstep of the product of the two axis ramps (16, 32, 64
  pixels). Each side's ramp is capped at twice that side's border
  (measured over the last frame), minimum 8.
- Round corners, radius 32.

**Ring.** 4 banks (line parity x column parity, one read per bilinear tap)
x 7344 words of 30 bits (8.2 per channel): 12 lines of 612 words per bank,
so lines up to 1224 pixels. 96 M10K.

**`crt_mask`.** RGB x m / 256 on 8.4.

**`crt_dither`.** TPDF dither (two LFSR nibbles, (r1 + r2 - 7) / 16) when
glass, curvature, fade, wobble, breathing or edge ripple leaves fractions;
else rounding, exact when all are off. A channel at 0 stays 0.

### HDR (HLG)

User setup: [crt-guide.md](crt-guide.md). Off is bit-identical.

- **Scale.** After persistence the picture is scaled by 3/4: mono v - v/4
  (knots 85, 170, 255 land on 64, 128, 192), colour floor(3v/4). Tint
  knots scale by 3/4, rounded (white 191). A fourth segment runs from the
  bold knot at 3/4 to the unscaled bold colour, slope constant 1024.
- **Flash** (mono, persistence on). A pixel whose target level is 4 or
  more above its stored level gets +96 for one frame.
- **Local limit** (glow). A pixel may exceed 191 by at most its flash plus
  sharp - blur - 32 per channel, at most 64.
- **Global limit.** The headroom above 191 is multiplied by a gain from
  the smoothed frame mean (breathing's measure), by mean / 16: 1 up to 31,
  then 3/4, 5/8, 1/2, 3/8, 5/16, 1/4, 3/16, 5/32, 1/8 from 160. Taken at
  the glow's vsync.
- HLG alone leaves no fractions, so it does not enable the dither.

## crt_window

`crt_window` makes the active picture the part of the raster the tube
showed. Windows, borders and physical sizes are in
[hardware.md](hardware.md) (Rasters and visible window).

| Border | Active picture |
|---|---|
| Off | de and pixels pass |
| CRT | the trace region clipped by the tube |
| Full | the trace region, at most 512 lines (differs from CRT only on the VT420) |

- Dots count from the end of hs (the VT520's trace runs 16 dots into its
  hs pulse); lines from the first end of hs after the rising edge of vs.
- Outside the text the picture is black. hs and vs are untouched; only DE
  grows.

**Invert** is done here, on the machine's pixel codes, so the border stays
dark: mono 0/1/2/3 to 2/3/0/1, VT330 grey n to 3 - n, colour RGB
complemented.

How the other stages treat the border:

| Stage | Over the border |
|---|---|
| vhold | rolls the whole window |
| persistence, glow | cover it |
| burn | stays on the text |
| glass, noise, warp | use the window's size and centre |

## crt_aspect

`crt_aspect` measures w and h from DE each frame and sends
w x pitch ratio : h to `video_freak` (bit-serial multiply, no DSP).

| Model | Pitch ratio x 1024 |
|---|---|
| VT320 | 360 |
| VT330 | 981 |
| VT340 | 985 |
| VT420 | 737 |
| VT510 | 748 (13-line rows: 624) |
| VT520, VT525 | 829 |

## crt_vhold

Loss of vertical hold. It sits after `crt_window`.

- During an event output line y shows line (y - off) mod T of the stored
  frame (T = all lines, active first). Lines in the blanking interval are
  black.
- de, hs and vs never change.
- Bypass is a mux with a constant select: bit-identical, no latency.

### An event

1. An LFSR picks the gap between events:

   | Vertical hold | Gap (frames) |
   |---|---|
   | Rare | 2152-6247 |
   | Occasional | 888-1911 |
   | Frequent | 164-675 |

2. The frame before the event is stored.
3. 3-6 frames of jitter (-2..+2 lines).
4. The picture rolls, up (5 in 8) or down.
5. The event ends after two frames at 0.

Phase q (sixteenths of a line past lock) updates at each vs. Sizes are
m/256 of a turn, by one shift-add multiplier.

- **Speed.** k/256 of a turn per frame, at least one line, steady. Fast
  roll (5 in 8): k 20-44. Slow: k 2-8. Frames over 1/65 s (`F60`) take
  k + (5k + 16)/32.
- **Fast roll.** After 64-255 frames, at the next pass of lock: one step
  of 11/16 v landing within v of lock, then overshoot x (13-18), -3/8 x,
  5/32 x, 0, two frames each. With probability 1/2 (at most 6 times) it
  escapes after 2-26 frames to 38-64 past lock and rolls on; 1 in 4
  escapes falls straight back.
- **Slow roll.** 2-6 passes (4-6 for k >= 5). Within 26 of lock the sync
  pulls: a pass that does not lock jumps to j (20-90) past lock; the last
  pass locks with the overshoot and bounce.
- **Start and stop.** Events start only when the last two frames had the
  same raster (up to 512 active, 64-1023 total lines, 512 entries per
  line). A raster change ends one.

The rates, jumps, overshoot and catch times come from clips of rolling
sets.

### Stored frame

- 40-bit entries in 64-bit words.
- Mono: 20 pixels per entry (2-bit code; VT330 grey level).
- Colour: 2 pixels per entry, 19 bits each: the top six bits per gun plus
  a flag. The flag says which bits the low bits repeat: bits 5:4 for the
  VT340's 4-bit guns, else bits 7:6.
- Lines are padded to the widest line, rounded to 8 entries.
- Line y is at word 0x06100000 + 512 y.
- Writes run from the armed frame to the event end; reads only during the
  event.

### Line engine

- 64-entry write queue (MLAB), 8-beat bursts.
- Two 1024 x 40 read slots: lines 0 and 1 fetched at vs, line y + 2 at the
  end of line y.
- A late line shows the slot's old contents; a queue overflow stops
  storing for the frame.
- Up to 110 MB/s per direction during an event (VT525).

## DDR3

| Byte address | Size | User |
|---|---|---|
| 0x30500000 | 64 KB | serial-bridge ring ([vt-net-protocol.md](vt-net-protocol.md)) |
| 0x30600000-0x307FFFFF | 2 MB | persistence and burn store |
| 0x30800000-0x309FFFFF | 2 MB | vertical hold frame |

Two `ddr3_arb` instances share the port. Each is 2:1; the grant alternates
and moves only between transactions.

```
serial bridge ---------------> A
                                 ddr3_arb --> DDRAM_*
persistence --> A          --> B
                  crt_arb -/
vhold --------> B
```

With effects off the CRT side never asks and DDRAM_* are the bridge's
signals.

## OSD bits

Page "CRT effects":

| Option | Status bits |
|---|---|
| Phosphor | 4:3 |
| Glow style | 10 |
| Persistence | 29:28 |
| Glow | 31:30 |
| Noise | 33:32 |
| Glow noise | 35:34 |
| Glass | 37:36 |
| Roll band | 38 |
| Edge ripple | 40:39 |
| Invert | 41 |
| Curvature | 43:42 |
| Line wobble | 46:45 |
| HV breathing | 48:47 |
| Burn-in | 50:49 |
| Vertical hold | 53:52 |
| HDR | 54 |
| Border | 57:56 |
| Edge fade | 59:58 |
| Flyback whine | 62:61 (hidden unless the OSD model is VT320) |

The burn image is on S1. Top page: Aspect 122:121, Scale 124:123.

## Benches

`make -C tb/crt` (in `make tb`; regress `tb-crt`) drives random pictures
on synthetic rasters, with junk in blanking and an irregular pixel enable.

| Check | Against |
|---|---|
| all-off chain | the plain palette at a constant delay |
| each stage (`+s1`, `+s2`, `+s3`) | a reference chain |
| `+pchk` | persistence against a level model, with late DDR3 |
| `+bchk` | burn load |
| `+fchk` | HDR flash |
| `+tonly` | timing unchanged under geometry |

Also `+halochk` and `+edgechk`.

The DDR3 model has random BUSY, read latency 20-40 clocks and gaps. It
fails on any access outside the areas or with the effects off.

Other targets:

- `make -C tb/crt window`: every raster in Off, CRT, Full: borders, text
  inside, aspect within 0.3 %.
- `make -C tb/crt vhold`: event rules frame by frame, lossless format,
  every line in time, no DDR3 traffic when idle (regress `tb-vhold`).
- `make -C tb/crt arb`: random masters with shadow memories through
  `ddr3_arb` (regress `tb-arb`).
- PNG targets (`png`, `fxpng`, `warppng`, `persistpng`, `burnpng`,
  `reordpng`, `ripplepng`, `vholdpng`, `hdrpng`, `windowpng`) render real
  frames given `VT420=... VT340=...`.
