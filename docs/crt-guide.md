# CRT look

The menu page **CRT effects** imitates the terminal's tube. Every effect
is Off by default and Off leaves the picture unchanged. How the effects
work: [crt-effects.md](crt-effects.md).

The colour models (VT340, VT525) have no phosphor choice, persistence or
burn-in; the other effects work on every model.

## Menu items

| Item | Settings | What it does |
|---|---|---|
| Phosphor | Amber (default), Green, White, White (P4) | Tube colour of the mono models |
| Border | CRT (default), Off, Full | CRT: the black border the tube showed around the text. Off: the text fills the picture. Full: the whole scanned area (differs from CRT only on the VT420) |
| Persistence | Off, Short, Medium, Long | Afterglow: lit pixels fade out over several frames |
| Invert | Off, On | Dark text on a lit screen |
| Glow | Off, Low, Mid, High | Light spilling from lit pixels into their neighbours |
| Glow style | Halo (default), Bloom | Halo lights only darker neighbours; Bloom also brightens lit areas |
| Noise | Off, Low, Mid, High | Pixel noise and a slow flicker |
| Glow noise | Off, Low, Mid, High | Random variation of the glow |
| Glass | Off, Low, Mid, High | Light on the faceplate: a faint grey floor, darker corners |
| Roll band | Off, On | A faint bright band rolling down the screen |
| Edge ripple | Off, Low, Mid, High | Single lines jump wider or narrower and settle |
| Curvature | Off, Low, Mid, High | Bulge of the tube face |
| Edge fade | Off, Low, Mid, High | Round corners; edges fade to black |
| Line wobble | Off, Low, Mid, High | Now and then two lines shift sideways by a fraction of a pixel |
| HV breathing | Off, Low, Mid, High | The picture grows slightly with its brightness |
| Vertical hold | Off, Rare, Occasional, Frequent | Now and then the picture loses sync and rolls up or down until it locks |
| HDR highlights | Off, HLG | Brightness above white for bold text, glow and fresh phosphor ([HDR](#hdr)) |
| Flyback whine | Off (default), Low, Medium, High | VT320 only: the tube's 18.9 kHz whine ([Flyback whine](#flyback-whine)) |
| Burn-in | Off, Low, Mid, High | Strength of the burnt-in image ([Burn-in](#burn-in)) |
| Mount burn image | `.PGM` or `.BRN` file | Loads the burnt-in image |

## Border, aspect and scale

**Border** at CRT or Full adds the black glass around the text, so
curvature, edge fade, glass and glow cover the whole tube face without
cutting into the text. Some borders are uneven, as on the real terminals:
the VT420 at 70 Hz and the VT330/VT340 have little or no border below the
text.

**Aspect ratio** (main page) at Original gives each model's real shape
(the text area's with Border Off, the tube face's with a border): VT320
about 1.42, VT330/VT340 about 1.59, VT420 4:3, VT510/VT520/VT525
about 1.48.

**Scale** (main page):

| Setting | Result |
|---|---|
| Normal (default) | Fills the screen height |
| V-Integer | A whole number of screen lines per terminal line; black bars above and below |
| Narrower, Wider HV-Integer | Whole numbers both ways; the shape is off, at 1080p by -30/+39 % (VT420), -38/+24 % (VT510/VT520/VT525), -48/+4 % (VT330/VT340), -5 % (VT320) |

## Even letter strokes

DEC's dots are not square, so MiSTer's default scaling draws equal strokes
1 or 2 pixels wide, as in the "m" of Set-Up. A sharp bilinear filter keeps
them even. The core cannot pick the filter; set it once.

1. Add to `MiSTer.ini`:

   ```
   [DEC_VT]
   vfilter_default=Upscaling - SharpBilinear/SharpBilinear_030.txt
   ```

2. With Scale V-Integer, also add a vertical filter that keeps lines
   exact:

   ```
   vfilter_vertical_default=No Interpolation.txt
   ```

- The section applies to every per-model launcher (MGL).
- These are defaults: once you choose a filter in the menu (System page,
  Video processing, Horz filter / Vert filter), MiSTer saves and uses
  that.
- At 1080p the uneven stroke weight drops from 15-35 % to 2-9 %, at the
  cost of about two grey pixels per stroke (under one with V-Integer). A
  4K TV doubles a 1080p picture, so the same holds there.

## Burn-in

A burn image is a grey picture the size of the model's text area; it
works with every Border setting.

1. Make one with `tools/mkburn.py` (Python 3 with Pillow), from 80 x 24
   text (a 25th line is the status line) or from any picture:

   ```
   python3 tools/mkburn.py text tools/burn-examples/vaxvms.txt VT420.pgm --model vt420
   python3 tools/mkburn.py image photo.png VT420.pgm --model vt420
   ```

2. Copy it to `games/DEC_VT/`.
3. Set **Burn-in** to Low, Mid or High and choose the file with **Mount
   burn image**.

| `--model` | Picture size |
|---|---|
| vt320 | 1200 x 300 |
| vt330 | 800 x 500 |
| vt420 (default) | 800 x 417 |
| vt510, vt520 | 802 x 480 |

- `tools/burn-examples/` has some old login screens.
- A `.pgm` opens in any image viewer.
- Without **Glass** the burn only darkens lit text; with Glass it also
  shows on black.
- `--strength 0..1` weakens the burn, `--blur R` softens text (0 =
  sharp), `--invert` burns the dark areas of a picture;
  `python3 tools/mkburn.py --help` lists the rest.
- To mount it from an MGL, `<file type="s" index="1">` needs a MiSTer
  main program later than MiSTer_20261010.

## HDR

HDR highlights need an HDR display.

1. Add to `MiSTer.ini`:

   ```
   [DEC_VT]
   hdr=1
   hdr_max_nits=1000   ; your display's peak brightness
   ```

2. Set **HDR highlights** to HLG.

Use `hdr=1` (HLG) only, and keep the two in step: HLG on a non-HDR
display looks dim, and `hdr=1` with the item Off makes white as bright as
the display can go.

## Flyback whine

A CRT's line output (flyback) transformer sings at the line rate. The
item adds that tone to the terminal's sound.

- **VT320 only.** Its line rate is 18.9 kHz, just audible. The other
  models scan at 31-38 kHz, which nobody hears, so the item is hidden
  for them.
- The tone follows the VT320's own raster, so its pitch is exact.
- Its level drifts slightly, and for about two minutes after power-up
  or reset the tube ticks now and then as it warms.
- Levels: Low -36, Medium -27, High -18 dBFS.
- Most adults cannot hear 18.9 kHz; try High first, then turn it down.
- Some TVs, AV receivers and sound bars filter out tones this high.

The tone was modelled on "CRT TV Whine" by Fission9 (Freesound, CC0); no
audio from it is included.

## Shadow mask

Leave MiSTer's shadow mask (Video processing, **Shadow Mask**) off. It is drawn over the finished picture, so
it also patterns the glass, glow and burn-in and does not follow the
curvature; DEC's mono tubes had no mask anyway.
