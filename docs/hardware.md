# Hardware notes

What the core assumes about the real terminals, and the evidence for each
value: clocks, video rasters, tube sizes, line rates, sound, and per-model
details read from the firmware and schematics. It is for anyone checking
the core's accuracy or changing the RTL.

Every claim carries a confidence tag:

| Tag | Meaning |
|---|---|
| [V] | verified; the source is given |
| [D] | derived from verified values |
| [I] | inferred |
| [U] | unknown; the assumption used is given |

Conventions:

- Firmware addresses are `bank:offset` in hex (`7:3DE7`), or a plain
  offset for single-bank ROMs. Register addresses such as 7FA4 are the
  terminal's memory-mapped I/O. VT420 addresses are V1.4 (23-208E9-00).
- `b3` = bit 3; `29h.2` = bit 2 of internal RAM byte 29h.
- "MC" = 8051 machine cycle (12 oscillator periods).
- "run520" is the VT520 reference model used by the benches; "bench" is
  an RTL simulation.

## Clocks

All terminal logic runs on `clk_sys` = 86.67 MHz. The only other clock is
`clk_ram` (96 MHz) for the SDRAM controller, crossed in `vt_sdram`. Every
machine rate is a one-clock enable on `clk_sys`.

| Enable | Source | Rate | Original |
|---|---|---|---|
| VT420 `ce_cpu` | clk/6 | 14.444 MHz | 8031 crystal, machine cycle = 72 clk |
| VT420 `ce_dot` (= `CE_PIXEL`) | clk/2 | 43.333 MHz | 43.32 MHz dot clock |
| `ce_x1` | 24-bit NCO, INC 713,627 | 3.6864 MHz | SCN2681 X1 |
| `ce_kbd` | 24-bit NCO, INC 1,427,254 | 7.3728 MHz | LK201 8051 crystal |
| VT320 dot | NCO, INC 5,104,016 | 26.366 MHz | -0.05 ppm |
| VT340 dot | NCO, INC 6,256,108 | 32.3174 MHz | +0.05 ppm |
| VT340 `ce_osc` | NCO, INC 2,323,014 | 12 MHz | the oscillator of both VT340 CPUs |
| VT520, VT525 `ce_cpu` | clk x 3/13 | 20.000 MHz | 80C32 crystal, machine cycle = 52 clk |
| VT510 `ce_cpu` | clk x 12/65 | 16.000 MHz | 80C32 crystal, machine cycle = 65 clk |

An NCO (numerically controlled oscillator) is the fractional divider
described below. The OSD option "DUART clock" can replace the exact
`ce_x1` by a division of the model's oscillator: OSC/12 (-2 %, INC
699,051) on the VT420, the dot clock / 7 on the VT320.

### VT510 / VT520 / VT525 CPU

`ce_cpu` is made by a remainder accumulator:

| Model | Ratio | Rate | Pulse spacing |
|---|---|---|---|
| VT520, VT525 | clk x 3/13 | 20.000 MHz exactly | 4 or 5 clk |
| VT510 | clk x 12/65 | 16.000 MHz | 5 or 6 clk |

The 80C32 has its own crystal. The firmware sees it only through
busy-wait loops: T0 counts the line rate from the video side (on the VT525
a 35.00 kHz clock), and the comm baud rates and the tone base come from
the gate array.

Evidence for the two crystal values:

- **VT520 delay routine** (7:3DE7; the VT525's 7:4225 is the same code).
  It burns 1662 machine cycles per unit (`MOV R0,#3Dh`, then four DJNZ
  loops). Its callers use the unit as a millisecond: 100 (the power-up
  beep, and multiples of it for an error blink of 0.7/0.3/0.7/1.3 s), 31
  for the DECPS 1/32 s, 14 between repeated DECPS notes, 8 and 2.
  1662 MC = 1 ms at 19.94 MHz (1.38 ms at 14.44 MHz).
- **VT510 delay routine.** The same routine retuned (7:3111,
  `MOV R0,#E3h`, 1482 MC per unit), called 90 times where the VT520 calls
  it 100 times, in the same code (the error blink, 7,3,7,13 x the block):
  133 380 MC against 166 200, which is 100 ms at 16.006 and 19.944 MHz.
  Its 256 x 256 DJNZ power-up beep is 98.7 ms at 16 MHz.
- **VT510 self-test.** Its hsync poll limits the CPU clock to
  14.6-16.9 MHz.
- **MAME's vt520 driver:** Philips P80C32IBPN, 20 MHz crystal, a
  43.320 MHz crystal near the gate array.

### Fractional enables (NCO)

```
acc <= acc + INC (mod 2^24);  ce = carry out of that add
```

- `ce` is high on average `f_clk * INC / 2^24` times per second.
- The spacing between two pulses is `floor` or `ceil` of `f_clk / f`,
  never more than one `clk_sys` (11.5 ns) away from the ideal edge.
- The error does not accumulate: after any number of pulses the count is
  within one of the exact value.

How this keeps the firmware's view exact:

- **Ratios.** The firmware sees time only as its own CPU cycles.
  Everything it measures (frame and line counts, UART bit times, timer
  ticks) is the ratio of two crystals. With both crystals as enables of
  one clk_sys, that ratio is exact to 2^-24 over the long term, and each
  event is within one clk_sys of its ideal place.
- **Shared crystals.** Where the original divides one crystal into
  several clocks (CPU and video from the same oscillator, or the DUART
  BRG from X1), derive them from one enable by integer counters, as the
  hardware did. Their relation is then exact cycle by cycle, not only on
  average. The VT420's CPU and dot clock (clk/6, clk/2) and the 2681's
  baud rates (counters on `ce_x1`) work this way.
- **UART lines.** They are generated and sampled on those enables, so the
  bit timing seen on a MiSTer UART is the programmed rate with at most one
  clk_sys of jitter per edge (0.01 % of a bit at 115200 baud).
- **CPU stalls.** A stall (a ROM cache miss) holds the CPU's enable and
  with it the timers, UART clocks and interrupt sampling of that CPU, so
  instruction timing in oscillator periods never changes. Only the CPU
  slips against video, which the firmware cannot see.

### Video

`CLK_VIDEO = clk_sys` and `CE_PIXEL` = the dot enable.

- Uneven spacing of `CE_PIXEL` (a fractional enable) is accepted by the
  scaler, which samples only on the enable.
- The core uses no scandoubler or `arcade_video`, so the framework's
  `CLK_VIDEO >= 4 x ce_pix` rule for those blocks does not apply
  (26.4 MHz x 4 would exceed 86.67 MHz).

## Rasters and visible window

The OSD option Border = CRT shows each model's text inside the black
border its tube showed. The beam was visible outside display enable and
blanked only during retrace. So the window is the raster's **trace
region** (line minus horizontal flyback, frame minus vertical retrace),
clipped by the tube's useful area.

This chapter gives, in order: the windows in one table, the core's
rasters, the sources and assumptions, the derivation per model, and the
checks.

### Summary

| Model | Window (dots x lines) | Border L/R, T/B | Physical | Aspect (ARX:ARY) | Limited by |
|---|---|---|---|---|---|
| VT420 60 Hz | 924 x 499 | 62/62, 41/41 | 268 x 201 mm | 4:3 | tube |
| VT420 70 Hz | 924 x 499 (VA0 ~70) or 924 x 463 (VA0 114) | 62/62, 41/41 or 41/5 | 268 x 201 / 187 mm | 4:3 / 1.43 | tube / raster |
| VT320 | 1224 x 304 | 12/12, 4/0 | 230 x 162 mm | 1.42 (71:50) | raster |
| VT330 | 840 x 508 | 20/20, 8/0 | 241 x 152 mm | 1.59 (35:22) | raster |
| VT340 | 840 x 508 | 20/20, 8/0 | 252 x 158 mm | 1.59 (35:22) | raster |
| VT520 | 929 x 509 | 63/63, 19/10 | 268 x 180 mm | 1.49 (3:2) | raster (H at the tube) |
| VT510 60 Hz | 929 x 457 | 63/64, 12/13 | 267 x 180 mm | 1.49 | tube |
| VT510 72 Hz | 929 x 449 or 381 (13-line rows) | 63/64, 12/5 or 8/9 | 267 x 177 / 178 mm | 1.51 / 1.49 | raster / tube |
| VT525 | 929 x 509 | as VT520 | user set | as VT520 | - |

The window sizes rest on the [U] flyback and retrace times
([Assumptions](#assumptions)). A scope trace of a real unit's beam, or the
flyback capacitor values in the schematics (VT320 MP02509, VT330/340
MP02411/MP02412, VT420 engineering drawings), would replace the 18 % /
550 us assumptions.

### Core rasters

Counters as in the RTL; active = the core's hblank/vblank window.

| Model | RTL | Dot clock | H total / active | H sync | V total / active | V sync | fH / fV |
|---|---|---|---|---|---|---|---|
| VT420 | rtl/vt420/dc7166_video.sv | 43.333 MHz | 1160 / 800 at 160..959 (132 col: 792) | 1032..1159 | 625 or 536 / 417 at 114..530 | 0..15 (CSYNC) | 37.36 kHz / 59.8, 69.7 Hz |
| VT320 | rtl/vt320/dc7081_video.sv | 26.366 MHz | 1395 / 1200 at 0..1199 (132 col: 1188) | 1260..1359 | 315 / 300 at 0..299 | 300 | 18.90 kHz / 60.0 Hz |
| VT330, VT340 | rtl/vt340/vt340_adder.sv (XCT/YCT) | 32.3174 MHz | 1024 / 800 at 196..995 (dot 0 = hsync start) | 0..103 | 526 / 500 at 0..499 | 500..505 | 31.56 kHz / 60.0 Hz |
| VT520, VT525 | rtl/vt520/vt520_video.sv | 43.333 MHz | 1133 / 802 at 0..801 | 850..969 | 531 / 480 at 0..479 | 490..492 | 38.25 kHz / 72.0 Hz |
| VT510 | rtl/vt520/vt520_video.sv | 43.333 MHz | 1320 / 802 at 0..801 | 880..1011 | 547 or 456 / 432 at 0..431 (13-line rows: 364 at 34..397) | 527..529 or 436..438, from dot 880 | 32.83 kHz / 60.0, 72.0 Hz |

Porches:

| Model | H front / back (dots) | V |
|---|---|---|
| VT420 | 72 / 160 | 98 lines before active (incl. 16 sync); 94 after at 60 Hz, 5 at 70 Hz |
| VT340 | 28 / 92 | front porch 0, back 20 |
| VT520 | 48 / 163 | front 10, back 38 |
| VT510 | 78 / 308 | front 95 or 4, back 17 |

VT320: one VSYNC pin feeds the monitor and INT0 (MP02509 p12), high under
80 machine cycles (power-up test 2B5A); line 300 [D]. H sync placement
[U].

132 columns keep the dot clock on every model, so the text is 1 %
narrower and the aspect follows the DE width. The core has no 50 Hz
raster; the VT520/VT525 run at 72 Hz only, the VT510 at 60 or 72 Hz.

### Sources

| Ref | Document | Used for |
|---|---|---|
| UG420 | EK-VT420-UG-001, App. A (bitsavers vt420/) | VT420 active video area 232 x 168 mm, 359 mm tube |
| PS420 | EK-VT420-PS-002, 4.2.6-4.2.9 (bitsavers vt420/) | width 232 mm, height 168 mm, Screen Align centring |
| PS320 | EK-VT320-PS-001 p. v, 39 (research/vt320-refs/docs) | 355.6 mm tube; E pattern 225 x 160 mm |
| UU320 | EK-VT320-UU-001 App. A | 35.6 cm mono tube (no area figure) |
| PS330 | EK-VT330-PS-002 p. viii, 58-60 (research/vt340-refs/docs) | integral 357.5 mm mono tube; E screen 230 x 150 mm |
| PS340 | EK-VT340-PS-002 p. viii, 65-66 (research/vt340-refs/docs) | integral 332 mm colour tube; E screen 240 x 156 mm |
| SV340+ | EK-VT34R-SV-001 4.2.6.2 (research/vt340-refs/docs) | H-PHASE: "until the display appears centered in the raster" (raster visible as a border) |
| IN520 | EK-VT520-IN, App. B (bitsavers vt5xx/) | 35 cm tube; 802 x 480 non-overscan, 800 x 432 overscan, 88 DPI; usable area 17 x 23 cm |
| IN510 | 598-0013866 VT510 Installation, ch. 5 | same tube and usable area; overscan 800 x 432 (60 Hz 16-line, 72 Hz 13-line font) |
| RM520 | EK-VT520-RM 1.9, 2.8.18 | overscan mono only; colour 802 x 480 only |
| IO525 | VT525 Installation and Operating p. B-2 | external multisync monitor, VGA 72 Hz, 37.8 kHz |
| FW | research/vt420-fpga-spec.md 4.9, vt340-fpga-spec.md 4.3, vt320-fpga-spec.md, vt510-firmware.md | firmware-derived rasters the core implements |

Not found:

- horizontal flyback and vertical retrace times of any of the monitors
  (the TEA2037A sets them with external parts; no DEC service text gives
  them);
- the bezel opening of any tube.

### Assumptions

- **Horizontal flyback** [U]: 18 % of the line (VGA-class monitors 4.5-6
  us at 31-38 kHz), capped by the model's horizontal blank, which must
  contain it. The trace is centred on the active area: monitors have an
  H-phase or centring control set for that (SV340+ 4.2.6.2, PS420 4.2.9).
- **Vertical retrace** [U]: 550 us from the start of vsync (VESA GTF
  minimum sync + back porch). Vertical borders follow the timing (V-centre
  moves the raster on the glass, not the border sizes), except where the
  tube clips.
- **Tube useful area** [U]: 14-inch tubes about 268 x 201 mm (335 mm
  useful diagonal, 4:3); the 13-inch VT340 tube about 248 x 186 mm.
- **Line pitch** at 70 Hz equals 60 Hz on the VT420 [D]: a constant-current
  frame ramp gives a fixed pitch per line, and the 168 mm spec holds for
  both rates.

### Per-model derivation

In each table: window = trace region clipped by the tube, in core dots and
lines. Physical sizes use the measured active area (mm per dot, mm per
line).

#### VT420 (integral 14-inch mono)

| | Value | Tag |
|---|---|---|
| Active area | 232 x 168 mm = 800 x 417; 0.290 mm/dot, 0.403 mm/line | [V] UG420, PS420 |
| Raster | 1160 x 625 / 536, 37.36 kHz | [V] firmware edge counts (FW) |
| H blank | 360 dots = 8.31 us | core |
| H flyback | 209 dots = 4.8 us; trace 951 dots = 276 mm | [U] |
| V retrace | 21 lines; trace 604 (60 Hz), 515 (70 Hz) lines = 243 / 207 mm | [U] |
| Tube clip | 924 dots x 499 lines (268 x 201 mm) | [U] |
| **Window** | **924 x 499**, 62 dots and 41 lines of border per side | [D] |
| Core ranges | hc 98..1021; vc 73..571 (60 Hz) | [D] |

The raster overscans the tube both ways, so the window is the glass:
268 x 201 mm, 4:3.

**70 Hz.** The core keeps VA0 = 114, leaving 5 lines after active before
the next vsync, so a centred 499-line window does not fit.

- With retrace in lines 0..20, a centred window needs VA0 in 62..78 at
  70 Hz (e.g. 70, window vc 29..527).
- Whether the firmware's phase-B register writes tolerate moving active
  relative to CSYNC is unchecked.
- Otherwise the 70 Hz window is vc 73..535 (bottom border 5 lines), which
  matches what the core's timing would really show.

#### VT320 (integral 14-inch mono)

| | Value | Tag |
|---|---|---|
| Active area | E pattern 225 x 160 mm = 1200 x 300 (assumes the light screen covers the status row; 288 lines if not); 0.1875 mm/dot, 0.533 mm/line | [V] PS320 3.2.6-3.2.7 |
| Raster | 1395 x 315, 18.9 kHz (flyback transformer "18.9 kHz") | [V] MP02509 T101 / FW |
| H blank | 195 dots = 7.40 us | core |
| H flyback | 18 % (9.5 us) exceeds the blank; taken as 171 dots = 6.5 us; trace 1224 dots = 230 mm | [U] |
| V retrace | 11 lines of the 15 blank (300..310); trace 304 lines = 162 mm | [U] |
| Tube clip | none (raster 230 x 162 mm on ~268 x 201 mm glass) | [D] |
| **Window** | **1224 x 304**: 12 dots per side; 4 lines on top, 0 below (vsync at 300) | [D] |
| Core ranges | hc 1383..1394, 0..1211 (wraps the line); vc 311..314, 0..299 | [D] |

The raster is barely larger than the text; the rest of the glass was
unscanned. 132 columns: 1188 active, same window.

#### VT330 (integral 14-inch mono, 357.5 mm)

| | Value | Tag |
|---|---|---|
| Active area | E screen 230 x 150 mm = 800 x 500; 0.2875 mm/dot, 0.300 mm/line | [V] PS330 3.2.4.3-3.2.4.4 |
| Raster | Adder XCT/YCT from the firmware, 1024 x 526 | [V] FW (vt340-fpga-spec 4.3) |
| H blank | 224 dots = 6.93 us | core |
| H flyback | 184 dots = 5.7 us; trace 840 dots = 241 mm | [U] |
| V retrace | 18 lines from vsync (line 500, right after active); trace 508 lines = 152 mm | [U] |
| **Window** | **840 x 508**: 20 dots per side; 8 lines on top, 0 below | [D] |
| Core ranges | dot 176..1015; scan 518..525, 0..499 (wraps the frame) | [D] |

#### VT340 (integral 13-inch colour, 332 mm)

Not an external VR241: PS340 lists an integral CRT/bezel/chassis and
video amp module.

| | Value | Tag |
|---|---|---|
| Active area | E screen 240 x 156 mm = 800 x 500 (240 mm +- 2); 0.300 mm/dot, 0.312 mm/line | [V] PS340 3.2.5.5, SV340+ 4.2.6.5 |
| Raster, blank, flyback, retrace | as VT330; trace 840 dots = 252 mm, 508 lines = 158 mm | [V] / [U] |
| Tube clip | ~827 dots if the glass is 248 mm wide; the estimate is too rough to cut by it | [U] |
| **Window** | **840 x 508**, as VT330 | [D] |

**Bitmap rows** [V] Dragon spec (scrolling; registers 13, 14, 36, 37):

- The firmware sets XL 340h, YL 20Ah.
- Device rows below YL at x < XL read and write memory row
  (y + PYOF) mod YL (scan-out too); other rows map 1:1.
- Writes to rows 1000h and up (character ROM) are dropped.
- IL/RI/DL lower PYOF and down-scroll the region (PYSC bit 12): the Adder
  moves everything outside the region up instead.

#### VT520 (integral 14-inch mono, 35 cm)

| | Value | Tag |
|---|---|---|
| Active area | 802 x 480 non-overscan; usable area 230 x 170 mm, taken as the 802 x 480 frame (0.288 mm/dot, 0.354 mm/line). 88 DPI would give 139 mm height; the usable-area reading fits the stated 1:1.4 better | [V] IN520 / [D] |
| Overscan (mono, DECOSCNM) | 800 x 432 on the same area: a taller V size, not modelled | [V] RM520 2.8.18 |
| Raster | 1133 x 531, 38.25 kHz, 72 Hz (T0 pin count); manual says 37.8 kHz for the VT525 | [D] core / [V] IO525 |
| H blank | 331 dots = 7.64 us | core |
| H flyback | 204 dots = 4.7 us; trace 929 dots = 268 mm | [U] |
| V retrace | 22 lines from vsync (line 490); trace 509 lines = 180 mm | [U] |
| **Window** | **929 x 509**: 63 dots per side; 19 lines on top, 10 below | [D] |
| Core ranges | hcnt 1070..1132, 0..865; vcnt 512..530, 0..489 | [D] |

#### VT525 (external SVGA monitor)

The core uses the VT520 raster. Size and position are set by the user on
a multisync monitor, so any border is a matter of taste. Use the VT520
window (929 x 509) for consistency [D]. Colour: 929 px = 465 entries.

#### VT510 (integral 14-inch mono)

| | Value | Tag |
|---|---|---|
| Line rate | 32.83 kHz: T0 counts 547 (7FCF 84h) or 456 (04h) lines per frame, 150 Hz tick at 219 lines | [V] ROM 7:1A6D, 0:07D5 |
| Frame | 547 lines at 60 Hz (7FCF b7 = Set-Up Refresh rate 60 Hz, 6902 b4), 456 at 72 Hz | [V] 0:D683; [I] rates from 547/456 = 72/60 |
| Active | 800 x 432 (IN510 "overscan area"); the line table holds 27, 43, 54 rows of 16, 10, 8 lines (432, 430, 432), 28 rows of 13 (364) | [V] IN510, ref510 runs; 0:63B2 |
| 13-line rows | Overscan at 72 Hz with 24 lines: font index 3, C8 CBh, C7 F3h, 7FD0 b0 | [V] 0:D5D6, 0:D6A7, 0:966E |
| Dot clock, porches | unknown; the core keeps 43.333 MHz and fills the line with 1320 dots. The ROM has no register that sets them (no 7FA4-7FA7); 7FD2 (`f(690A)`, divisor 11 at 80 columns, 8 at 132) is the only position value. Settled by: the crystal on a VT510 logic board, or hsync and video on a scope | [U] / [D] |
| T0 | hsync, low 132 dots (4 MC at 16 MHz) | [I] ROM 7:19D7 poll |

**Overscan model** [I]. 13-line rows exist only at 72 Hz, where the
firmware also clears 7FD0 b1 (overscan deflection) for 36/48 lines. With
one vertical sweep at both rates, a 72 Hz line is 547/456 = 1.2 times
taller, so 364 lines at 72 Hz cover what 437 do at 60 Hz: the same
800 x 432 area. The core takes 432 lines (or 364 at 72 Hz overscan) as
230 x 170 mm. Non-overscan sizes are [U]; they use the same pitch.

| Raster | Window (after hs end, after vs) | Border L/R, T/B | Physical | Aspect k |
|---|---|---|---|---|
| 60 Hz, 72 Hz | 929 at 245, lines 7..463 (72 Hz: frame end) | 63/64, 12/13 (72 Hz 12/5) | 267 x 180 mm (72 Hz 177) | 748 |
| 72 Hz, 13-line rows | 929 at 245, lines 45..425 | 63/64, 8/9 | 267 x 178 mm | 624 |

"Aspect k" is the pitch ratio x 1024 that `crt_aspect` uses
([crt-effects.md](crt-effects.md)).

### VT520 / VT525 raster registers

What the firmware writes to the video gate array.

| Item | VT520 (23-010ED) | VT525 (23-011ED) | Tag |
|---|---|---|---|
| Refresh rate | 72 Hz only: no Set-Up item (RM table 2-3), no T0-per-frame test, 7FCF never written on mono. The 60 Hz rows of the RM DECSNLS table match the VT510 | 72 Hz (IO525 B-2) | [V] code / [I] RM |
| T0 | TH0 01h (255 counts per interrupt), time of day drops 7 interrupts per 2 min: **38 235 Hz** | TH0 16h (234), drops 24 interrupts per minute and 1 more in 21 minutes per hour (0:05AE): **35 005 Hz** | [V] 7:B858, 0:0598; 7:B595, 0:05AE |
| T0 = line rate? | 43.32 MHz / 1133 | No: 35.0 kHz is not 37.8 kHz (IO525), and 486 lines at 72 Hz cannot hold 480 active | [D] |
| 7FA4 | 1Ch | 28h | [V] 7:2EAA, 7:2B9C |
| 7FA6 | E0h framed, B0h unframed (B2h with 29h.1), B5h in test screens | E0h | [V] 7:2E5C-2E82, 7:AE4E |
| 7FA5 / 7FA7 | 09h / 0Eh framed, 21h / 26h unframed | not written | [V] |
| 7FD0 | `f(7003)`, 47h default; 7003 (0Ah-32h) is stepped by a key handler (5:AA03) | 00h | [V] |
| VID_CTL b7 / b6 / b0 | 29h.2 / overscan (7004 b5) / !29h.2; VT525: b7 = NVR 7100 b2 | | [V] 0:BFDF |
| DECSNLS 26/42/53 | Row format (7FB8, 7FB9) and line table only; 7FA4-7FA7 rewritten unchanged | | [V] run520 |
| DECSCNM | 7FB8 b6 (7FBC b6, lower window; 0:C26E from X:xx03 b4); no cell rewritten | The same; 7FB9 = a nibble of X:7011 (text colours 70h): high, low with DECSCNM, 0 while 7001 b3 is clear (0:C29A) | [V] run520, run525 |

**Reading** [I]:

- 7FA6 = active lines - 256. E0h = 480, used framed and on the VT525,
  which RM 2.8.19 limits to 802 x 480. B0h = 432 unframed, the
  overscan-capable format.
- 7FA5/7FA7 move by 24 lines, half of the 48, which centres the 432 lines
  in the 480-line frame.
- 29h.2 is set where overscan is cleared (0:6F3C), and the window height
  in 3:3739 grows from 432 to 474 lines with it: Framed windows
  (RM 2.8.19 dims overscan when framed).
- 7FA4 = 1Ch + 12 on the VT525: as 12 more dots per line, 1145 at
  43.32 MHz = 37.8 kHz, the IO525 figure.
- Open: the factory NVR boots with 29h.2 = 0, while RM gives framed
  windows as the default.

**Core.** One raster, 1133 x 531 with 480 active, for both. The 432-line
format is not shifted (VID_CTL b6/b7, 7FA4-7FA7 ignored). The VT525's T0
is its own 1238-dot divider (35.00 kHz).

**DECSCNM** [I]. Row format b6 reverses every cell of its window, as
attribute 20h does; the border stays background, as on the VT420. On the
VT525 lit pixels take the cell's background colour: VT-Rex's README
screenshot (a real VT525) shows SGR 44 cloud glyphs as colour-4 outlines
on the colour-7 screen, with no box. 7FB9 is not modelled.

**Open.** The VT525 raster (1145 x about 526) and the unframed 24-line
shift. Settled by: VT525 hsync on a scope; a VT520 photo or capture framed
vs unframed.

### Aspect check

`make -C tb/crt window` measures each window and the ARX:ARY that
crt_aspect gives video_freak, and checks it against the physical size
within 0.3 %.

| Model, border | DE (dots x lines) | Physical (mm) | ARX:ARY | Aspect |
|---|---|---|---|---|
| VT420 Off (60/70 Hz) | 800 x 417 | 232 x 168 | 576:417 | 1.381 |
| VT420 CRT 60 Hz | 924 x 499 | 268 x 201 | 665:499 | 1.333 |
| VT420 CRT 70 Hz | 924 x 463 | 268 x 187 | 665:463 | 1.436 |
| VT420 Full 60 / 70 Hz | 946 x 512 / 470 | 274 x 206 / 189 | 681:512 / 681:470 | 1.330 / 1.449 |
| VT320 Off 80 / 132 col | 1200 / 1188 x 300 | 225 / 223 x 160 | 422:300 / 418:300 | 1.407 / 1.393 |
| VT320 CRT, Full | 1224 x 304 | 230 x 162 | 430:304 | 1.415 |
| VT330 Off / CRT | 800 x 500 / 840 x 508 | 230 x 150 / 242 x 152 | 766:500 / 805:508 | 1.532 / 1.585 |
| VT340 Off / CRT | 800 x 500 / 840 x 508 | 240 x 156 / 252 x 159 | 770:500 / 808:508 | 1.540 / 1.591 |
| VT5xx Off / CRT | 802 x 480 / 929 x 509 | 230 x 170 / 266 x 180 | 649:480 / 752:509 | 1.352 / 1.477 |

How far the size sources can be trusted:

- **VT420.** PS420 4.2.6-4.2.7 measure 232 x 168 mm on "the active video
  display" of the Screen Align screen, taken as all 800 x 417 dots. The
  Screen Align picture itself is unchecked (tb/core reaches Set-Up only
  after about 18 s of machine time, some 2.5 h of simulation). Were it 24
  rows (384 lines), the aspect would be 8 % narrower.
- **VT320.** PS320 3.2.2 sets Dark Text, Light Screen and No Status
  Display before measuring the "reverse video pattern of E's"
  (3.2.6-3.2.7). A light screen lights the whole raster (the VT420 bench
  frame of a light screen lights all 417 lines), so 160 mm is taken over
  all 300 lines. Were it 288 lines, the ratio would be 346, the aspect
  3.9 % narrower.
- **VT330/VT340.** SV340+ 4.2 measures "the outside edges of the screen
  of Es". Glyph edges sit inside the cell grid, so the true pitch may be a
  few percent finer than 800 x 500 gives; not resolved without the
  diagnostic E screen.
- **VT5xx.** Usable area 230 x 170 mm (IN520), not checked against a
  local copy.
- **VT420 70 Hz.** The glass is 4:3, but with the line pitch of 60 Hz the
  raster ends 36 lines above the glass bottom, so the CRT window is
  924 x 463 and the scaler shows it at 1.436. Text proportions match
  60 Hz; on a height-limited display the 70 Hz text is 8 % larger. A
  4:3 frame would need DE after the frame's last line.
- **VT525.** An external monitor, sized by the user; VT520 values.

### CRT chain limits

Limits of the effect chain ([crt-effects.md](crt-effects.md)):

- `crt_vhold`: at most 512 active lines, 1023 total, 512 40-bit entries
  per line (mono 20 px, colour 2 px per entry);
- persistence: 2048 px per line, 1024 lines;
- glow line buffers: 2048.

| Model | Lines | Entries | Fits |
|---|---|---|---|
| VT420 | 499 | 47 | yes |
| VT320 | 304 | 62 | yes |
| VT330 | 508 | 42 | yes |
| VT340 | 508 | 420 | yes |
| VT520 | 509 | 47 | yes |
| VT510 | 457 | 47 | yes |
| VT525 | 509 | 465 | yes |

All fit; VT330/340/520 are within 4 lines of 512, so the window is capped
at 512 lines (from the top border).

## Host line rates

### Speeds the firmware offers

| Model | Set-Up speeds | Firmware table | NVR byte (`--speed`) |
|---|---|---|---|
| VT320 | 75, 110, 150, 300, 600, 1200, 2400, 4800, 9600, 19200 | 0:41D0 `00 01 03 04 05 06 08 09 0B 0C`, 2681 CSR codes with ACR[7] = 1, written by 0:41AC; Receive = Transmit is index A | settings byte 7 (RAM 1F07, IRAM 31h), 0xA0 + index |
| VT330, VT340 | the same 10 | A CPU 0:44E7 (`e1.bin` 0x44E8), the same table and routine (0:44C3); channel A from XRAM 4C02 (0:446A) | global block 0x5C (4C02); the hb9 image has A9 = 19200 |
| VT420 | 300, 600, 1200, 2400, 4800, 9600, 19200, 38400 | 0:CD68 `04 05 06 08 09 0B 0C 0D`, ACR set 1, 38400 = code D, the C/T in timer mode from X1, preset 3 (3.6864 MHz / 6 / 16); 0:CD44, channel A from RAM 0185 (0:CCA6); Receive = Transmit is index 8 | 0x05 (RAM 0180 + n, 0:1B95), 0x80 + index |
| VT510, VT520, VT525 | 300, 600, 1200, 2400, 4800, 9600, 19200, 38400, 57600, 76800, 115200 | VT520 7:3A83: rate code = 10 - index (table 7:3A93), one nibble per direction, written to C1_BAUD (7FEC); DECSCS `CSI 1;Ps*r` (Ps 1-11) sets it from the host | (set from the host) |

The VT420's C/T table entry is its only route to 38400; CSR code C with
ACR[7] = 0 (also 38400 on a 2681) is never used.

`--speed` is an option of `tools/mknvr.py`.

### Bit rates

All host ports run from `clk_sys` enables:

- the 2681s from `ce_x1` (713627 / 2^24 x 86.667 MHz = 3.6864 MHz,
  +0.1 ppm) and their BRG dividers;
- the VT5xx channels from a 24-bit NCO per channel (16x rate, INC
  = 16 x rate x 2^24 / f_clk).

tb/baud measures every rate's bit period on TxD, a 48-byte round trip
from a host at nominal and +-2.5 %, and the network line (vuart) at the
same rate [V]:

| Port | Rates | Worst bit-rate error |
|---|---|---|
| 2681 BRG, offered rates | 75-38400 | 0.0009 % (134.5 is not offered) |
| 2681 BRG, other codes | 110, 1050, 2000 | -0.02 %, +0.20 %, +0.17 %: the chip's own dividers |
| 2681 C/T, preset 3 | 38400 | 0.0000 % |
| VT5xx channel | 300-115200 | 0.0013 % |

The network line starts each frame on the tick that accepts the byte: a
frame is 160 ticks of the UART's 16x clock. (161 ticks would be 0.6 %
slow.)

### Throughput with XON/XOFF

How fast each terminal really takes text. The bench host sends 8N1 back
to back and stops after the terminal's XOFF until XON
(tb/common/mkbaud.py stream, baudchk.py report). Each section ends in DA;
its time runs from its first byte to the answer.

| Section | Content | Size |
|---|---|---|
| `top` frame | 24 rows, CUP per row, SGR 7 header, EL | 1800 bytes |
| Jump | 60 numbered lines of 72 characters with LF at the bottom margin | 4455 bytes |
| Smooth | 12 such lines with DECSCLM | |

**VT520** [V]. DECSCS to each rate in one run, then the sections at 9600,
57600, 76800 and 115200; no byte lost, final page intact.

| Rate | `top` frame | Jump scroll | 12 lines smooth | XOFF sent |
|---|---|---|---|---|
| 9600 | 2.2-2.9 s (line: 1.9 s) | 900 char/s (line: 960) | 1.8 s | 21 |
| 57600 | 0.83-1.35 s | 2850 char/s | 1.8 s | 164 |
| 76800 | 0.83-1.38 s | 2870 char/s | 1.7 s | 199 |
| 115200 | 0.82-1.39 s | 2830 char/s | 1.8 s | 286 |

The VT520 keeps up with 9600 (a full redraw is line-bound: 1800 bytes take
1.9 s at 9600 on any terminal). It tops out near 2200 char/s for redraws
and 2850 char/s for scrolling text; above about 28800 it holds the host
with XOFF. Smooth scroll is a firmware rate (about 6.8 lines/s including
the first line's start), the same at every line rate.

**Other models** [V]. "(line: ...)" is the limit of the line itself.

| Model, rate | Setup | Result | `top` frame | Jump scroll | Smooth | IL/DL bursts |
|---|---|---|---|---|---|---|
| VT525, 115200 | factory NVR, the same sweep, then one `top` frame and the final page | 72 XOFF, no byte lost, final page intact | 1.75 s | final page 1900 char/s | | |
| VT510 | `mknvr.py` image, the same stream | 57 XOFF, final page intact | 1.19 s | | | |
| VT420, 38400 | NVR `--speed 38400`, from 14.7 s | no byte lost, final page intact, 113 XOFF in 12.7 KB | 1.22-1.30 s (line: 0.47 s, 1430 char/s) | 1630 char/s | 12 lines 1.72 s | 560 char/s |
| VT320, 19200 | NVR `--speed 19200`, from 11.5 s | no byte lost, final page intact, 8 XOFF in 10.3 KB | 1.09-1.12 s (line: 0.94 s, 1630 char/s) | 1760 char/s | 4 lines 0.78 s | 930 char/s |
| VT340, 19200 | hb9 NVR, tb/vt340 `+instant`, from 17.2 s | 8.9 KB of 10.3 KB in 30 s, 67 XOFF, every DA answer intact | 4.4-6.8 s (270-410 char/s) | 640 char/s | | |

Notes:

- **VT510.** The first DA (300 baud) got no answer: DECSCS took effect
  100 ms after the sequence, inside the next line's text. The bench waits
  300 ms; a real host must wait too.
- **VT420.** At 9600 (960 char/s) it stays line-bound for text and
  redraws.
- **VT320.** It keeps up with 19200 except for IL/DL and smooth scroll.
- **VT340.** The screen is right through the jump section. After the
  IL/DL bursts the bench draws later text with wrong glyphs (status line
  too); the host bytes are exact, so this is the drawing path, not the
  line [U: bench bitmap stand-in or the Adder copy]. Comm1 input before
  the power-up XON (17.52 s) is lost: A reads no byte from 15.8 s until
  it sets up Comm1 at 17.50 s, so the 2681 overruns [V: model and RTL].
  Started at that XON, the whole 10.9 KB stream arrives in 46 s, 87 XOFF,
  every DA answer intact [V].

## Sound

### VT320, VT330, VT340, VT420: the keyboard sounds

These terminals have no speaker. The LK201's 8051 drives P2[3:0]
(F = silent, else volume) into the keyboard's tone circuit.

| Sound | Host commands |
|---|---|
| Bell | `23h`+vol / `A1h` / `A7h` |
| Click | `1Bh`+vol / `99h` / `9Fh` |

[V]. The core plays a 2 kHz square wave, amplitude `15 - P2`; the LK201
tone frequency is not measured [U].

### VT520 / VT525 (7FB3 control, 7FB4 pitch)

The firmware does all timing [V] ROM:

- The sequencer `0:380A` runs from the Timer0 bottom half (every 3rd T0
  interrupt, 49.98 Hz).
- It walks the table at `0:3A79` (VT525 `0:32F8`): entries
  (pitch, control | ticks, next). Low nibble = ticks (0 = 1); high nibble
  = 7FB3 b7:4.
- `ORL B,#02h` adds b1 when the Set-Up volume is Low.

| Bits | Meaning | Evidence |
|---|---|---|
| b7 | sound on | cleared to stop (0:3A30); every sound sets it [V] |
| b6 | 1 tone, 0 click | bell, alarm, DECPS, power-up have b6 = 1; the keyclick entry is A0h (VT525 B0h) [V]; "keyclick: 2 ms beep" (EK-VT520-RM §2.17) while the firmware holds A0h for one 20 ms tick, so the click length is the hardware's [I] |
| b5:4 | level, 3 loudest | VT520: always 2; VT525: 3 for High, 1 or 0 for Low (bell D6h/52h, alarm C4h/42h), 3 for the click [V values / I meaning] |
| b1 | Low volume | Set-Up Low and DECPS volume 1-3 set it (DECPS table 0:3A5C: 22h,22h,22h,20h); High and DECPS 4-7 clear it [V] |
| b3:2, b0 | never written as 1 | [V] |
| 7FB4 | f = K / pitch | DECPS note table 0:3A60 (6Eh = C5 ... 1Bh = C7, semitone steps) [V] |

**Base clock K = 57.6 kHz** [I]:

- EK-VT520-RM §2.17 lists ~F for four DECPS notes: D#5 632, G#5 847,
  A#5 944 and C6 1047 Hz (the RM prints C#6, but 1047 Hz is C6).
- With the ROM's divisors (91, 68, 61, 55), f = K/pitch truncated matches
  all four only for K = 57 596 .. 57 602 Hz. 57.6 kHz is
  14.7456 MHz / 256 or 1.8432 MHz / 32.
- f = K/(pitch+1) matches none, and no K rounds to all four.
- The table itself fits equal temperament best at K = 57.31-57.36 kHz
  (3 of 25 notes off by one at best, so it was not computed exactly); the
  difference is 0.4 % (7 cents).
- Bell and keyclick pitch 1Dh: 1986 Hz.

Sounds (VT520, factory NVR, bench trace) [V]:

| Sound | Control, ticks | Length |
|---|---|---|
| Power-up (7:2E1D, init table) | F0h, then 70h after a delay loop of 166 000 machine cycles | 100 ms (20 MHz CPU) |
| Beep at 9.5 s (end of self-test [I]), BEL | E0h (Low E2h), 6 ticks, then 60h | 120 ms (RM: 125 ms) |
| Request 1Eh.3: two beeps, sequences 1Bh/27h (VT525 C4h/F4h) | E4h 4 ticks, 62h 2 ticks, twice | 2 x 80 ms |
| Keyclick | A0h (Low A2h), 1 tick, then 20h | 2 ms (hardware) |
| Alarm | 4 x (E4h 4 ticks, 62h 2 ticks) | |
| Sticky keys on/off | Eb Ab C (5Bh, 44h, 37h), EAh = 10 ticks | |
| DECPS | pitch from 0:3A60, E0h/E2h, firmware delay of n/32 s, then b7 cleared | |

BEL counts into 1Eh b1:0 (setting byte 09h: b2 off, b1 Low; 705Bh holds
off repeats). 1Eh.2 plays the same 120 ms beep with setting 0Ah b0 as Low;
the margin bell is probably this one (RM: margin bell 125 ms beep), not
traced. [I]

### VT510 (7FD0 b7:4)

No pitch register. The sequencer `0:D035` walks `0:D0DE`: entries
(control | ticks, next); 7FD0 = shadow b3:0 | control | 04h. [V] ROM.

| Sound | Control | Setting |
|---|---|---|
| Power-up (7:1820) | E4h for a 256 x 256 DJNZ loop (100 ms), then 04h | |
| Bell | C6h/02h (High), F6h/32h (Low) | 6919h b6 off, b5 Low |
| Keyclick | 61h (High), 71h (Low), 1 tick | 6919h b4 off, b3 Low |
| Alarm (4 beeps) | C4h/02h, F4h/32h | |

Decoded [I] by lining the entries up with the VT520's for the same
settings:

- b7: tone on.
- b6 set with b7 clear: click. The click entries have no tone bit, so the
  click must come from the hardware.
- b5:4: attenuation, 0 loudest (High bell 0, Low 3).
- Pitch: no register, so fixed; the core uses the VT520's 1Dh (1986 Hz).
  [U]

### Tone generator

`vt5xx_tone`:

- A phase accumulator gives 2 x 57.6 kHz from `clk` (exact on average);
  an 8-bit counter toggles the output every `pitch` ticks (0 = 256).
- Click: a 2 ms burst at the current pitch when the click state is
  entered.
- Level: 30720 >> attenuation. VT520/VT525 attenuation = (3 - b5:4) + b1;
  VT510 = b5:4. The 6 dB step is a guess [U]; the order of the levels is
  from the firmware.

| Model | High bell | Low bell | High click | Power-up |
|---|---|---|---|---|
| VT520 | 15360 | 7680 | 15360 | 30720 |
| VT525 | 30720 | 3840 | 30720 | 30720 |
| VT510 | 30720 | 3840 | 7680 | 7680 |

DECPS length: the firmware's 1/32 s is its millisecond delay loop called
31 times (7:3DDD, 31 x 1662 machine cycles plus interrupts): 8/32 s lasts
254 ms at the 20 MHz CPU clock.

## VSXXX-AA mouse (VT330, VT340)

The locator port is CPU B's 8031 UART, mode 3: 4800 baud, 8 data, odd
parity, 1 stop. [V]

| Host command | Meaning |
|---|---|
| `T` (54h) | self-test |
| `R` (52h) | incremental stream |
| `D` (44h) | prompt mode |
| `P` (50h) | one report |

| Message | Bytes |
|---|---|
| Self-test reply | `A0\|rev`, `0M DDDD` (device 2 = mouse, 4 = tablet), error, buttons |
| Mouse report, 3 bytes | `1 0 0 SX SY L M R`, `0 dx(7)`, `0 dy(7)` (SX 1 = right, SY 1 = up) |
| Tablet report, 5 bytes | `1 1 0 B4..B1 Pr`, 12-bit X/Y |

The core's model answers `T` with `A0 12 00 <buttons>` after 20 ms,
reports at most 127 counts per axis and carries the rest; one PS/2 count
is one mouse count.

## VT420 firmware V1.4

V1.4 (23-208E9-00) is V1.3 (23-068E9-00) relinked: most code moves by
0-3Ch, the SFR set-up, the 7Fxx registers it touches and the NVR layout
are the same [V]. For a V1.3 address subtract the local shift (0:1B95 is
V1.3 0:1B8D, 0:8400 is 0:83D6, 1:5494 is 1:548C). New in V1.4 [V]:

- 1:EFCC samples P1.7 (`ID PROGRAM EN L`) 17-19 times at video
  set-up (1:5974): 7FF0 = 40h if it changes, else 00. The frame routine
  (0:0CEC) reads 7FF0 back and keeps bit 6 when it writes the scroll top.
- 0:D173 (from 0:87E1) samples P1.7 27 times with interrupts off
  where V1.3 read it once (0:87B9).

The meaning of 7FF0 bit 6 is [U]. The core holds P1.7 high, so both
tests give V1.3's result and 7FF0 bit 6 stays 0; 7FF0 reads back the
last value written.

## LK401 on the VT420

The VT420 sends `E9` at every keyboard start (init table 0:08C4); VT320
and VT340 init tables have none. What the VT420 does with the LK401's
extra key codes [V code, I meaning]:

**Modifier byte.** Bank 1 7C1D-7DFC: handlers for `AEh`, `ABh`, `B0h`,
`AFh`, `ACh`, `B2h`, `B1h` keep a modifier byte at iRAM 47h.

| Bit | Code | Key |
|---|---|---|
| 0 | AE | Shift |
| 1 | AB | right Shift |
| 2 | B0 | Lock |
| 3 | AF | Ctrl |
| 4 | AC | Alt Function |
| 5 | B2 | right Alt Function |
| 6 | B1 | Compose |
| 7 | probably AD | |

**Right Shift** (bit 1) works exactly like Shift (bit 0) for characters.

**Alt Function is not a Meta/8-bit key on the VT420.**

- Bits 4 and 5 are read in only three places: the AC/B2 handlers (7D01,
  7D21) and the all-up path (7DA9).
- Those handlers only queue a "modifier changed" event into a per-session
  buffer (A43E/A53E via 1:6C0C), and only when a per-session setting
  allows it (7Dh bit 7 from NVR/session byte 018Fh/01A0h bit 7, and bit 0
  of 019Ch / 019Fh).
- No character path reads bits 4/5.
- What the queued events are for (the consumer in bank 0 around 5F47
  sends codes 2Eh/2Fh/9Ch) is [U]; it is gated by a Set-Up item not
  identified yet.

**Keyboard type.**

- Set-Up keyboard-type item: no "LK401"/"Alt" string in the ROM (Set-Up
  text is token-compressed, so this is weak); no keyboard-type item known
  [U].
- The ID byte from `AB` is checked against 01 only in a keyboard
  diagnostic at 1:5D66 (LED test loop), not in normal start-up [I].

## VT320 video (DC7081)

The DC7081 is the VT320's video gate array. Addresses are V1.1 ROM
(23-054E7) offsets; MP02509 = VT320 engineering drawings Rev E. E000,
E800, F000, F800 and FC00 are its registers. Tags here: [V] seen in code
or on a sheet, [I] inferred, [U] unknown.

### Sync

**VSYNC.** One pin to the monitor and P3.2 (INT0); high for line 300.

- MP02509 p12 (one VSYNC pin), p11/p34; power-up test 2B5A-2B6E: high
  under 80 machine cycles (73 us) [V].
- Line 300, start of blank: INT0 work (scroll, F800) must finish before
  line 0 [I].

**HSYNC.** Dots 1260-1359. Placement and width are [U].

- Monitor (MP02509 p14): HSYNC H drives Q201 (MPSA05) through C201/R201,
  T201 to the BU406 output; no oscillator, phase or centring control, only
  WIDTH (L201) and H-LIN (L202) [V].
- T201 phasing (dots) has HSYNC high turn the BU406 off, so flyback starts
  one storage time after the rising edge [I]. So the picture's horizontal
  position on a real unit is fixed by the rising edge, not adjustable.
- The firmware never sees it except as a rate (E000, below).
- Settle with a scope: DC7081 HSYNC vs VIDEO1 on a line with a glyph in
  columns 1 and 80.

### Cursor and blink

**Cursor.** Software: every 60 frames, 40 on, 20 off; XOR 20 (block,
2Dh.3) or 10 (underline) on the cell. 58EF-591C [V]. Default block:
firmware defaults and UU manual ch. 4 [V].

**Blink.** F800.3 toggles every 60 frames (57CF). With it set, a blink
cell drops one level: bold to normal, normal to dim.

- Dead factory test 2BE4-2CD0 (below): with F800.3 = 1 blink cells drive
  VIDEO2 only, bold drives both [V].
- The monitor sums VIDEO1 (430 ohm) and VIDEO2 (750 ohm) (MP02509 p14),
  so VIDEO2 alone is a third, dimmer level [V].
- Drop-one-level as VT100/VT420 [I].

### Smooth scroll

Region rows E800 (top, 0-based) to F000 - 1 show consecutive row-table
entries from top, starting E000[3:0] scans in. Rows from F000 on, status
line included, use entry row + F800.1.

- 7B20/7BA1 insert the spare entry at the region's bottom/top and shift
  the rest (status to 1FF9); 7B56/7BAF undo it; F800.1 is set and cleared
  in the same INT0 (78E3-78FD, 7923-793F) [V].
- The hardware rule is [I].

### Registers

**E800.** Bits 4-0 region top; written 1B, 9B, 1B (bit 7 strobe), then
top. 7519, 28B8 [V]; the 1B sequence latched, ignored [U].

**E000[7:4].** Bits 5-4 pick CMMCLK (DUART X1 and P3.5):

| Bits 5-4 | Source |
|---|---|
| 11 | X1 |
| 10 | HSYNC |
| 00 | VIDEO1 |
| 01 | VIDEO2 |

- Live test 2BC7 (E: T1 counts 512-767 per 2 frames = 630 lines).
- Dead test 2CF1/2CF8 (C, D: 1200 = 2 segments x 300 lines x 2 frames),
  2CA3 (C: underline 100, double width 50).
- [V counts, I bit split].
- The DUART keeps X1 here; in mode 11 P3.5 gets the X1 square wave itself.

**F800.**

| Bit | Function |
|---|---|
| 0 | 132 columns |
| 1 | entry skip |
| 2 | strobe |
| 3 | blink phase |
| 4 | picture off |
| 5 | rows 0-23 off |
| 6 | set from power-up on |
| 7 | screen reverse |

- Writers of the shadow 1Eh (byte scan, bench trace): 2942 (40 at
  power-up), 425E/4263, 78E8/78FD, 2C1B/57D6, 2D0E/37A2/37A7/429C,
  5838/58EB, 4A34/4A3A [V].
- Bit 7 = DECSCNM (mode table 49DA entry 5) [V].
- Bit 5 = screen saver (5814-58EE replaces only the status line)
  [V use, I effect].
- Bits 6 and 2: reset entry 28A6 writes F000, E000, E800, then F800 = 00
  (01 if 132 columns kept), waits about 26 k machine cycles, 23 ms (2AAF,
  A = 14h), writes 44 then 40 (28D9-28DE); 40 lands in 1Eh (2942) and no
  writer clears bit 6 [V].
- Bit 2 is otherwise only written at FC00 (below), always followed by a
  write with it clear [V].
- Reading: 6 = run/enable, set once the registers are loaded; 2 = a
  one-write load or resync strobe [I]. Neither changes anything the
  firmware can observe; the model ignores both.
- Settle with a logic analyser on DC7081 HSYNC/VSYNC/VIDEO and CPUCLK
  across power-up.

**FC00.** Written only when strap P1.4 = 1 (another monitor), after a
column change: 7595-75BA [V]. P1.4 is grounded on both boards (MP02509
p11, p34) [V]: never written.

### Cell attributes

| Bit | Meaning |
|---|---|
| 80 | blink |
| 40 | bold |
| 20 | reverse |
| 10 | underline |
| 08 | bank 2 |
| 04 | DECSCA protected |
| 02 | invisible in the firmware's tables, not shown |
| 01 | reserved |

- **04:** selective erase skips it (678A) [V].
- **02:**
  - DECRQSS SGR reports rendition bit 1 as "8" (8399, table 8445:
    05 01 07 04 08) [V].
  - DECCIR sends it as Srend 10h and DECRSPS takes it back (7D8B, 8099)
    [V].
  - Print sends a cell with 02 as a blank (310B) [V].
  - The SGR parser ignores 8: bench `CSI 1;4;5;7;8 m` writes F0, `CSI 8 m`
    writes 00 [V]; the user manual lists no SGR 8. Only DECRSPS can set
    it [I].
  - Display effect unknown: no firmware path relies on it [U].
- **01:** no reader or writer found; only kept, with 02, by erase (69E0,
  7C05) and every cell write (423F: rendition OR old & 03) [V].
- Version 23-104E7 has the same code; only the font differs [V].

### Modem lines

International board: RS232EN (P1.5) picks DB25 (DTR on OP1) or MMJ (DTR on
P1.7); IP0 CTS, IP1 DSR, IP2 speed indicator (off), IP6 CD; printer DTR
held on. MP02509 p36 (DUART, 74LS157 mux, J5 pin 1 via R17 to +5 V) [V];
firmware 3E0B, 76FB-7809 [V].

### Dead factory test

2BE4-2CD0, skipped by the LJMP at 2BE1. It documents the video outputs:

- All 26 row entries point at one row of 2 x (20 plain + 20 test) cells
  (80 col) or 2 x (33 + 33) (132 col); glyph 80 lit, 00 blank.
- T1 must see 1024-1279 falling edges over two frames for reverse, bank 2
  and plain (VIDEO1), blink (VIDEO2), bold (both).
- Underline: exactly 100; double width: 50.

## Soft fonts (DECDLD) on the VT420 and VT320

DECDLD downloads a soft font from the host. Firmware addresses: VT420
23-208E9 V1.4 (bank:offset), VT320 23-054E7. Tags here: [V] seen in code or on
the bench, [I] inferred.

### VT420

The glyphs go to VRAM 8000-FFFF like the built-in fonts (glyph c >= 1A0h
at 8000 + c * 32, 132 columns at C000 + c * 32). Each session has its own
font: session 2 uses bytes 16-31 of the slot at both widths (0:8400
F408/F418, 0:851A F40A/F41A, 0:857A F400/F410; 26h.0 = session 2) [V], so
the session, not the width, picks the half [V bench `vt420-dld2`]. The
firmware is slow by design:

- 0:7E69 handles each DECDLD byte. After Dscs, 0:7F33 jumps to 0:811A.
  0:8101 compares the name with the stored one (02A0); a new name sets
  026C = 2 and 0:8128 rebuilds six font variants (029B = 00, 01, 40, 41,
  80, 81; 80/132 columns by row height [I]), 96 glyphs each (0:81BA) [V].
- Every glyph step (0:8259) sets 25h.7 and spins. The frame interrupt
  (0:0A3F) runs it in 1:5494 with VRAM 8000-FFFF mapped (7FF5.5) and clears
  25h.7 (1:54DD): one glyph per frame [V].
- A new name therefore costs 576 frames, 8.3 s at 70 Hz. The receive
  buffer fills; XOFF goes out 75 bytes in, XON after the rebuild. Each sixel
  glyph then takes one or two frames (0:8030, 0:8373) [V].
- Bench (`vt420-dld`, DECDLD from 12.5 s at 9600 baud): rebuild 12.69 s
  to 20.93 s, XON at 20.96 s, glyphs on screen by 21.5 s [V].

### VT320

- **VT300 mode needed.** The DECDLD start (4FA1) aborts unless 2Eh.7
  (VT300 mode, set by DECSCL at 4B73) is set; parameters sit at 5CBD-5CC4
  [V].
- **Power-up hang-up.** At power-up the firmware hangs up the line: 3F65
  asks for it (37h bit 3), the modem state machine (76FB-7843, states from
  2178) drops DTR and RTS (5.76 s on the bench) and clears 26h.3 (77E0),
  and the receive interrupt (572D) throws characters away while 26h.3 is
  0. State 2189 counts 60 Hz ticks (1F90); the bench reconnects at 11.22 s
  (DTR on, XON) [V]. Host text sent earlier is lost, as on a real VT320
  [I].
- **Glyphs.** They go into the bank-2 RAM font (DRCS 20h-7Fh) and show
  without core changes; the 8-glyph load holds the host with XOFF for
  117 ms (`vt320-dld`) [V].

## VT340 firmware image

The VT340 part of `boot0.rom` is `VT340.rom` (196608 bytes), made from the
bitsavers dumps of the VT340-A cartridge and the character ROM:

| File | Chip |
|---|---|
| `e1.bin`, `e2.bin` | CPU A code |
| `e3.bin`, `e4.bin`, `e5.bin` | CPU B code |
| `vt340e49.bin` | character ROM 23-236E6 (E49) |

    tools/mkbootrom.py --vt340 DIR --vt340-out VT340.rom

`tools/mkbootrom.py` finds the six files by md5 and converts them while
building `boot0.rom`.

The dumps are not usable as they are: every byte is one address late, the
last byte of each page is taken from the next page, and two bytes are read
twice. The tool:

1. repairs them;
2. rebuilds the lost first-page byte from each ROM's checksum;
3. stops unless all five checksums are 0.

Already-corrected 32 KB images are accepted unchanged.

Expected md5 of the result: `6e851d83cd184859a64d439dc6a37d88`.

`--vt340-check DIR` compares against `a.bin`, `b0.bin`, `b1.bin` written by
the C model (`ROMDUMP=DIR vt340 ...`). The ROM image is not part of this
repository.
