# Regression suite

`scripts/regress.sh` runs the core's test benches in Verilator and compares
each terminal against a known-good result: recorded checksums, a reference
model, or a checker script. This page is for anyone changing the RTL: how
to run the suite, what it needs, and what each chunk checks.

## Running

    scripts/regress.sh [chunk ...]      # all chunks when none is named; -l lists them
    JOBS=4 scripts/regress.sh           # 4 chunks at once
    TIER=quick JOBS=4 scripts/regress.sh   # the quick tier
    make regress                        # the same, all chunks

- A **chunk** is one named test. Each prints one PASS/FAIL line, also
  written to `$W/summary.txt`.
- The exit status is 1 when any chunk failed.
- Simulators run under `nice -n 15`, and wait while MemAvailable is below
  `MINMEM` GB.
- `JOBS` > 1 runs that many chunks at once, longest first (the chunk's last
  PASS time in `summary.txt`, else a built-in estimate). Each runs in its
  own `SCOPE` and logs to `$W/job-<chunk>.log`. Chunks that build in the
  source tree (lint and lint-emu; tb-lk201 and tb-lk401; tb-crt, tb-arb
  and tb-vhold) or need core-net's output (core-crtload) share a job and
  run in order.
- No process runs longer than `CAP` seconds. Two chunks raise it: `tb-baud`
  to 3000, `emu-pack` to twice `CAP`.

## Tiers

| Tier | Chunks | When | Wall, JOBS=2 / 4 / 8 |
|---|---|---|---|
| `quick` | lint, lint-emu, tb-units, tb-lk201, tb-lk401, tb-crt, tb-arb, tb-vhold, tb-whine, tb-ledovl, emu-pack, vt520-kbdbat; vt420, vt320, vt520, vt340 (one boot per CPU), core-net | every change | 2.4 h / 74 min / 74 min (vt420) |
| `full` (default) | all | before a release | 19 h / 9.5 h / 4.8 h; at least 2.9 h (vt420-dld2) |

Walls are scheduled from single chunk runs at machine load 7-10. The
quick tier leaves out the soft font, keyboard swap, line rate and most
network chunks: run those by name when a change touches them.

## Settings

Environment variables:

| Variable | Default | Meaning |
|---|---|---|
| `W` | `regress-out` | work directory (objects, frames, logs) |
| `CAP` | 1800 | longest run of one process, seconds |
| `MINMEM` | 6 | free memory needed before a simulator starts, GB |
| `BLAZE` | `~/git/vterm/blaze` | VT420/VT5xx ROMs, VT5xx factory NVRs, LK201 and LK401 ROMs |
| `PORT` | `~/git/vterm/vt520-port` | run520 sources (tools/i51) |
| `M340` | `~/git/vterm/vt340-model` | VT340 C model |
| `FW340` | `~/git/vterm/research/vt340-refs/fw` | VT340 chip dumps (`mkbootrom.py --vt340`) |
| `NVR340` | (none) | 512-byte VT340 NVR (hackerb9's image) |
| `ROM420` | `$BLAZE/roms/vt420/23-208E9-00.bin` | VT420 firmware (V1.4; `23-068E9-00.bin` runs V1.3) |
| `ROM320` | `~/git/vterm/research/vt320-refs/23-054e7.e9` | VT320 ROM |
| `JOBS` | 1 | chunks run at once |
| `TIER` | `full` | chunks run when none is named: `quick` or `full` |
| `VERILATOR` | `verilator` | Verilator to build with (`VERILATOR_ROOT` too, if set); benches built by another are rebuilt. 5.048 ran tb/core 1.23x slower than 5.020 |
| `SCOPE` | `systemd-run --user --scope -q -p MemoryMax=8G -p MemorySwapMax=0` | wrapper for each job when `JOBS` > 1; empty for none |
| `PGO` | 1 | 1: each bench is built twice, the second time with the profile of a short run of the first (about 1.25x faster, same results); 0: once |
| `RECORD` | 0 | 1: write `tb/regress/*.md5` from this run |
| `NETFILE` | (none) | core-net, core-crtload: `+netfile=` (window shared with a running `vt-netd -m <file>`) |
| `CRTMIN` | 51 | tb-crt: PASS lines expected at least |
| `DLDMS` | 23000 | vt420-dld run length, ms |
| `DLD320MS` | 13500 | vt320-dld run length, ms |
| `FLOODMS` | 18000 | core-netflow run length, ms |

## What you need

The DEC ROMs and the reference models (blaze, vt520-port, vt340-model) are
not public.

| You have | Chunks that run |
|---|---|
| nothing | `lint`, `lint-emu`, `tb-units`, `tb-adder`, `tb-bmem`, `tb-crt`, `tb-arb`, `tb-vhold`, `tb-whine`, `tb-ledovl` |
| the keyboard ROMs | also `tb-lk201`, `tb-lk401` |
| the ROMs and the reference models | the model chunks |

The VT340 and VT330 chunks also need `NVR340`.

## Chunks

Terms used below:

- **run520** (also run525, run510): the VT5xx reference model built from
  `PORT`.
- **cmpframe 0 px**: the bench's last frame equals the reference frame,
  pixel for pixel.
- **windows**: a long run split into several processes (see
  [Windows](#windows)).
- Times in the "What" column are machine time. "Wall" is one measured run
  at machine load 10-25; blank = not measured.

`-l` prints the chunks in the order they run.

### Lint and unit benches

| Chunk | What | Pass | Wall |
|---|---|---|---|
| lint, lint-emu | `make lint`, `make lint-emu` | clean | 5 s, 3 s |
| tb-units | tb/mcs51, sig, geom, duart, vuart, nvr, vsxxx; tb/vt520 `testkbd` | each PASS | 1464 s |
| tb-lk201 | tb/lk201, `fn` and `common` | PASS | 329 s |
| tb-lk401 | tb/lk201 `lk401` (power-up, ID, E9/EB codes, LEDs, keyclick, bell, Fn layer) and `cells401` | PASS; 108 keys = the ROM's table | 786 s |
| tb-adder | tb/vt340_adder `all scroll`: model snippet; scroll regions, erase, down scrolls with PYOF | PASS | 774 s |
| tb-bmem | tb/vt340_bmem | PASS | 30 s |
| tb-crt | `make -C tb/crt all`, every simulator capped (`SIM=timeout ...`) | at least `CRTMIN` PASS lines, no FAIL/%Error | 2347 s |
| tb-arb | `make -C tb/crt arb` | PASS lines, no FAIL | 1 s |
| tb-whine | tb/whine: flyback whine through sys/audio_out at each level | `whine.py` checks ok | 635 s |
| tb-ledovl | tb/ledovl: keyboard light overlay on three rasters | panels equal across runs | 121 s |
| tb-vhold | `make -C tb/crt vhold` | at least 7 distinct PASS lines, no FAIL | 1303 s |
| tb-baud | tb/baud: every 2681 rate (both ACR sets where they differ, C/T 38400) and every VT5xx rate. Measures the TxD bit period, a round trip from a host at nominal and +-2.5 %, and the same over vuart | PASS: every offered rate within 0.5 %, all bytes back | 2257 s |

### VT420 and VT320 (tb/core)

All VT420 chunks boot a `mknvr.py --model vt420` image; VT320 chunks use
`+vt320` and a `mknvr.py --model vt320` image.

| Chunk | What | Pass | Wall |
|---|---|---|---|
| vt420 | `+hostloop +key0=3,1,14600,14700`, 16 s in 1.5 s windows, a frame every 60 | frames, VRAM, NVR, regs, trace = `vt420.md5` | 4449 s |
| vt420-lk401 | `+lk401`; keys from 14.6 s: a, Shift+a, Alt Function, Compose a e (left, right); 17.4 s | `lk401chk.py`: E9 answered BA, ID 02 00, each key's bytes | 9617 s |
| vt420-kbsw | The vt420-lk401 run booted with the LK201. At 13 s the keyboard is swapped for the LK401 (`+kbsw`; held in reset while its ROM is rewritten) | `lk401chk.py` on the trace after the swap | |
| vt420-dld | Soft font: `mkdld.py` on Comm1 from 12.5 s at 9600 baud (XON/XOFF), 23 s; `+pcmark` logs the font rebuild | `dldchk.py` reads glyphs 44-51 from the last frame | 11315 s |
| vt420-dld2 | Soft fonts per session (`S1=Comm1,S2=Comm2`): vt420-dld's font in session 1, F4 at 22.6 s, then `mkdld132.py` (132 columns, Pss 2, the same name) to Comm2 at 23 s; 32.5 s | `dldchk.py`: session 1 glyphs 44-51 before F4; session 2 glyphs 44-46 (6 dots) in the last frame | 19811 s |
| vt320 | 7.5 s in 1 s windows | "VT320 OK" in VRAM; files = `vt320.md5` | 2113 s |
| vt320-dld | `mkdld.py ... 0 0 0 2` (12-line glyphs) from 12 s, after the power-up hang-up; 13.5 s | `dldchk.py` (15-dot pitch) | 7235 s |
| vt320-setup | Keys 80 ms down, 0.46 s apart (the board's on-screen keyboard): F3 at 8.2 s, Up, Right x6, KP Enter, Return; 13.5 s | `setup320chk.py`: one LK201 code per press; Right wraps Tab to On Line, KP Enter makes it Local; Return only shows the Enter hint | 8373 s |

### VT510, VT520, VT525 (tb/vt520)

| Chunk | What | Pass | Wall |
|---|---|---|---|
| vt520 | 12 s (5 s windows) vs `make ref REFS=12` | cmpframe 0 px | 1136 s |
| vt525 | `+vt525` 11.9 s vs `make ref525` | cmpframe 0 px; cmpcolour 0 cells | 1137 s |
| vt510 | `+vt510`, `mknvr.py --model vt510` image, 13 s vs `make ref510` | cmpframe 0 px | 1169 s |
| vt510-rstclr | `make -C tb/vt520 testrstclr`: `SDRAM=1`, `+vt510 +rstclr=1000`, 40 ms. The machine is reset in the clock in which rom_sdram starts the 1000th DRAM clear write | the clear runs again and finishes | |
| vt520-kbdbat | `enterup.keys` (Enter released 50 ms after reset, as after the OSD's Reset item), 1 s, `+iwatch=58` | keyboard detect ran; 58h bit 7 (Keyboard Error - 8) never set | 122 s |
| vt520-nvr | Erased NVR (`mknvr.py --model vt520`), `nvrall.keys` (Set-Up > Session > Save settings for all), 20 s, `+nvrout` | "Selftest OK" at 12.5 s, no NVR message; saved array = BLAZE VT520 factory image (`nvrchk.py`) | |
| vt520-dld | `mkdld.py` on Comm1 from 12 s (DECDLD of 8 glyphs, G0, G1, reverse), 14 s vs run520 | `dldchk.py` reads the glyphs; cmpframe 0 px | 1286 s |
| vt525-dld | the same with `+vt525` vs `make ref525` | as vt520-dld | 1330 s |
| vt520-ascii | `mkascii.py` (DECTME 5, WYSE cursor address, attributes, ESC R), `ascii.keys` (Set-Up > ASCII emulation), 19.5 s | 16 s and 19.5 s frames = run520 (cmpframe 0 px; dim rows skipped, levels by cmpdim); "ASCII emulation" not dimmed at 17 s; its menu open | 1859 s |

### VT340 and VT330 (tb/vt340)

| Chunk | What | Pass | Wall |
|---|---|---|---|
| vt340 | `+instant`, NVR340, 6 s in 2 s windows vs the C model (`HBSEL_MODE=2 BUSLOG`, 7 s) | cmpbus MATCH | 1434 s |
| vt330 | the same with `+vt330`, model `VT330=1 MONO=1` | cmpbus MATCH | 2055 s |
| vt340-hsync | without `+instant`, NVR340, 9 s in 3 s windows: CPU B's HSYNC self-test at ~8.6 s | `B HSYNC test: TL0 61 TH0 00` | |
| vt340-prn | `SYS=1` (vt_machines), NVR340, printer DSR on; `ESC [ i` from the host 200 ms after the printer's first byte (~20.2 s); 22.5 s in 1.5 s windows | Comm3 bytes = XON, `AB`, 24 CR LF | 13238 s |

### Network

"Ring" is the serial-bridge ring ([vt-net-protocol.md](vt-net-protocol.md));
TD/SMP is DEC's session multiplexing on one line.

| Chunk | What | Pass | Wall |
|---|---|---|---|
| core-net | tb/core `+port0=net +netrx=regress +netat=1500`, 2.5 s in 1.25 s windows (vtpeer echo host, ddr3_arb in the path) | NETPEER: header seen, errors 0, host text delivered; files = `core-net.md5` | 667 s |
| core-crtload | the same with `+crtload`. Runs core-net first if it is not selected before it, and fails unless core-net passed in the same run | NETPEER as core-net; frames, VRAM, NVR = core-net; client bursts > 0, no read error | 1411 s |
| core-netflow | tb/core `+port0=net +netraw +netfile`, with a host-built vt-netd on the window. `netflood.py` writes 6000 bytes (smooth scroll, short lines) into its pty from 14.6 s (frame 1019, after the power-up self-test); `FLOODMS` ms | NETPEER errors 0. `netflowchk.py`: terminal XOFF seen, no RX ring bytes between XOFF and XON, DUART RX a gap-free prefix of the flood, no error character on screen | about 3 h |
| core-netclose | tb/core `NETD=1 +netd`: vt420-dld's stream into comm1's pty at 12.5 s; the writer closes it at 15.5 s, during the terminal's XOFF (font rebuild); F4 at 18.5 s and 20 s; 23 s in 1 s windows | `screen.py`: session 1 shows "G1" and "end". | about 4 h |
| core-naws | tb/core, VT420 image (`S1=Comm1,S2=Comm2`), Comm1 and Comm2 on the ring; `\e[?3h\e[36*\|` to Comm2 at 12.4 s; 14 s in 1.4 s windows | run reaches 14 s; NETPEER errors 0; port 1 last size 132x36 | 7794 s |
| vt520-naws | `make -C tb/vt520 testnaws`: S1-S3 on comm1-3; DECCOLM + DECSNLS 36 to Comm2, DECSNLS 48 to Comm3 at 13 s; 14.6 s | port words 80x24 x3 after the self-test, then comm1 80x24, comm2 132x36, comm3 80x48 | |
| vt520-netref | `make -C tb/vt520 netref`: TD/SMP scenario (`netssu.keys`, `netssu.peer`) on run520 with vt-netd's library on simulated time; 40.5 s | `netssuchk.py`: probe after DSR 87, S1-S4 open, typed keys and text per session, 4 KB burst without overrun, no stray XON (Set-Up visit included), RIS then a new probe | |
| vt520-netssu | the same on the RTL bench (`NETD=1`, `+ssu` = vt-netd), 40.5 s in 5 s windows | as vt520-netref | 3701 s (about 62 min) |
| core-netssu | tb/core `NETD=1 +netd +keyfile` (`netssu420.keys`, `.peer`): Set-Up Sessions on Comm1, Enable Sessions, S1 and S2 opened; 25.5 s in 1 s windows | `netssuchk420.py`: terminal PROBE caught, both sessions open, typed keys and text per session | 12298 s (3.4 h) |

### Host line rates

The bench host sends a stream from `mkbaud.py`, follows the rate and
honours XOFF. Each section of the stream ends in a DA request.

| Chunk | What | Pass | Wall |
|---|---|---|---|
| vt520-baud | tb/vt520 `+commflow +commfollow`, from 13 s, 35 s: DECSCS to each rate 300-115200 with text and DA, then 2 `top` redraws, jump and smooth scroll at 115200 | `baudchk.py`: every DA answer intact, no framing error, final page on screen | 5100 s |
| vt420-baud | tb/core, `mknvr.py --model vt420 --speed 38400`, the same stream from 14.7 s, `+host8n1`; 22.5 s | as vt520-baud (final page from `screen.py`) | 14400 s |
| vt320-baud | tb/core `+vt320`, `mknvr.py --model vt320 --speed 19200`, from 11.5 s (DTR is down 5.8-11.2 s); 19.5 s | as vt520-baud (`screen320.py`) | 12800 s |
| vt340-baud | tb/vt340 `+instant`, NVR340 (Comm1 19200): clear, 2 `top` redraws, jump scroll, IL/DL and the final page from the terminal's power-up XON (17.52 s); 46 s in 2 s windows | every DA answer intact | 11907 s |

### Packed ROMs

| Chunk | What | Pass |
|---|---|---|
| emu-pack | `tools/mkbootrom.py` builds `boot0.rom` and `boot1.rom` from the local dumps; `make -C tb/emu pack` loads them through DEC_VT.sv with VT520 selected and an erased NVR. OSD Model VT420 at 0.44 s, OSD Reset at 0.46 s, OSD Keyboard LK401 at 0.47 s; 0.49 s | every part in its SDRAM field and the LK201 ROM copied to the keyboard (`pack: ... 0 wrong`); VT520 out of reset; the model switch leaves the VT520 running until the reset, then the VT420 runs (`modelsw:`); the keyboard swap holds only the keyboard, which then runs from the LK401 ROM (`kbsw:`) |

## Windows

A long boot runs as a chain of windows so that no process exceeds `CAP`.
Used in tb/core, tb/vt520 and tb/vt340 (`+snapevery=<ms> +snapdir=<dir>`,
`tb/common/snapfork.cpp`).

1. At each window end the simulator forks and the parent exits.
2. The copy waits for `<dir>/go_<ms>`.
3. The script resumes it as the next window's process.

- The state stays in memory, one waiting copy at a time, so a chain does
  not survive a reboot.
- Windows were sized for about 600-900 s each under load; with PGO and
  the clocked SDRAM model VT420 takes ~270 s per machine second, VT320 ~260 s.
- Split and unsplit runs give byte-identical outputs (VT520 0.9 s in three
  windows: trace, frame and text equal).
- With `SNAP_REUSE=1` in the environment a waiting copy stays and starts a
  fresh run per `go_<ms>` (`run_<ms>_<n>.log`). This tries several host
  inputs (`+hostfile`, read at `+hostat`) from one boot.

## Baselines

- The VT5xx and VT340 references are built from the sibling repositories
  on every run (a few seconds).
- Only checksums of the bench's own outputs are kept (`tb/regress/*.md5`,
  no ROM data).
- After an intended change to what a machine shows, re-record with
  `RECORD=1 scripts/regress.sh <chunk>` and say why in the commit.

## Board release test

`scripts/board-release.sh` runs the long boot and stream chunks on a
MiSTer instead: each check loads the core, feeds the terminal through
vt-netd's Raw lines and compares screenshots pixel for pixel. A release
gate is the quick tier, a fit and this run (about 16 min, all checks).

    scripts/board-release.sh RBF [check ...]   # the base checks when none is named
    scripts/board-release.sh RBF tp            # the third-party checks (or all)
    scripts/board-release.sh -n RBF            # print every board command, run none
    scripts/board-release.sh -l                # list the checks
    scripts/board-release.sh --record RBF      # save shots where a reference is missing

- `MISTER_PW` gives the root password (asked for when unset). ssh and
  scp get it through `SSH_ASKPASS` from a script in a temporary
  directory, removed at the end.
- Shots and diffs go to `W` (default `board-out`), one line per check
  to `W/summary.txt`; references are `REFS/<check>.png` (default
  `W/refs`).
- `tools/board/bt.py refs <regress W> REFS` turns a regress run's last
  frames into references where that frame is the settled screen;
  `--record` with a known-good rbf (the last release's) makes the
  others. A check shoots once the screen has not changed for 4.5 s
  (cursor blink allowed) and passes when one of its 5 shots (0.5 s
  apart, so both cursor phases) equals the reference. tb/vt520's frame
  is always 802 x 480; below a shorter raster (VT510: 432 lines) it is
  background and is not compared.
- Screenshots are ascal's stored frame at the core's size (`screenshot
  NAME.png` on `/dev/MiSTer_cmd`): the HDMI mode must be at least 1224
  wide. The test's OSD settings give the bench's raster: Border Off
  (the text area only), Phosphor Amber, every effect and the keyboard
  lights off; `bt.py` maps bench levels to crt_tint's amber knots.

| Check | Stream | Pass | Reference |
|---|---|---|---|
| boot-MODEL (all seven) | none | shot = reference | vt320, vt510, vt520, vt525: the chunk's last frame; others recorded |
| dld-vt320, -vt420, -vt520, -vt525 | `mkdld.py` on Comm1; the writer closes at once (core-netclose without F4) | `dldchk.py` on the shot; shot = reference | the -dld chunk's last frame |
| ascii-vt520 | `mkascii.py` | shot = reference | vt520-ascii's 16 s frame |
| baud-vt320, -vt420, -vt520 | `mkbaud.py --frames 2 --scroll --smooth 4 --no-pause` (no rate sweep) at the NVR's speed | one DA answer per request, nothing else; shot = reference | vt320-baud, vt420-baud's last frame; vt520 recorded |
| naws-vt420, -vt520 | DECCOLM, DECSNLS on Comm2 (and Comm3) | `stty size` of each Raw line | fixed |
| netflow-vt420 | 6000 bytes as `netflood.py` | shot = reference | recorded |
| prn-vt340 | `ESC [ i` on Comm1 | Comm3 bytes = AB, 24 CR LF | fixed |

VT5xx NVRs are the factory image (S1 Comm1, S2 Comm2) as on the benches:
the VT525's session bar shows an icon per session with a port.

VT330 and VT340 drop host bytes until their power-up XON (about 17.5 s
into the self-test) and show "VT340 OK" until a character comes. Their
checks read Comm1's pty for that XON (25 s at most), then send CR, home
and erase; boot-vt330/340 shoots the banner instead. The other models
take their streams at the bench times plus loading (`dld`, `baud`
benches), so they wait a fixed time.

RIS reruns the VT340 self-test, so the v340 screens get a soft reset:
CAN, DECSTR, DECSCNM, DECSCLM and DECSDM reset, the factory colour map
(VT340 only), home and erase all. The map goes as sixel colours (in the
order 1-15, 0, which lands right whether the firmware assigns them by
index or in sequence) and as DECRSTS. Its percents are the smallest that
give each 4-bit level: V1.1 floors (79 % gives 11, not 12), so
vt340test's `resetpalette` scripts would load a darker map.

### Third-party checks

`tools/board/thirdparty.sh TP` (run by the script; `TP` defaults to
`W/thirdparty`) fetches the files of `tools/board/thirdparty.txt`
(pinned commits, sha256 checked), builds with the host's `cc`/`g++` from
an empty directory with a clean environment, and checks the generated
streams' sha256. Nothing third-party is in the repo. Script streams get
LF to CR LF, as through a tty. Screens end with the cursor hidden so
settle does not wait on its blink. References are goldens (`--record` on
the release rbf), `REFS/<check>_<screen>.png`.

Host programs run on a pty joined to Comm1's pty by ssh (`bt.py play`),
so the terminal answers their DA, DSR and DECRQM; the board end's reader
PID is kept in `/tmp/DVTBT_bridge.pid` and killed after a check.

| Check | What | Pass | Board time |
|---|---|---|---|
| v340-vt340, -vt330 | hackerb9/vt340test: 18 j4james scripts (sixel, DECDWL/DHL, margins, colour) and 9 demos (Kermit, ReGIS, sixel, DEC Technical), a soft reset before each | 27 screens = goldens | ~9 min |
| demo-vt320, -vt340, -vt420, -vt520 | soft-font demo screens of vtsokoban (`make demo`), vtraid, vtcity for the cell size | 3 or 5 screens | ~2 min |
| soko-vt320, -vt340, -vt420 | VT Sokoban, every level solved by `bt.py soko` (push-optimal BFS), N to the next | first screen + 24 levels | ~8 min |
| rex-vt420, -vt520, -vt525 | VT-Rex (random, timed) played once with `--record` until game over (no keys), kept as `REFS/<check>.vt`, then replayed | shot = golden | ~1.5 min (record ~3) |
| dsr-vt340 | vt340test `dsr_multiple.sh` | 14 reports = a real VT340's | ~1 min |
| modes-vt340 | vt340test `checkmode --output-markdown` (every known mode) | rows = a real VT340's trawl | ~2 min |

What the script keeps on the board:

- Before each core load `config/DEC_VT_volume.cfg` must read 03, or the
  run stops; no volume file is written or removed. MiSTer.ini's md5 is checked at the start and end.
- The launcher has no setname, so Main uses DEC_VT's own config. The
  test's OSD settings go into `config/DEC_VT_v2.CFG`: before the first
  load the file is copied to `W/DEC_VT_v2.CFG.orig` (md5 kept), and at
  the end, also on an abort, the exact bytes are put back and the md5
  checked (or the file removed if there was none). A leftover `.orig`
  stops the next run.
- Every other file it writes has the prefix `DVTBT`: the rbf, launcher
  and test NVRs in `_Test`, screenshots, and vt-netd and its files in
  `/tmp`. Each is removed by its exact name; leftovers from an earlier
  run stop it. A new config file is reported, not removed.
- The NVR is a fresh `mknvr.py` copy per check (the user's in
  `games/DEC_VT` are never mounted); `boot0.rom` and `boot1.rom` are
  read from `games/DEC_VT`.
- The release zip's vt-netd runs from `/tmp` with `--ssu=off` and is
  stopped by its PID (after checking its command line); a vt-netd
  already running stops the test. With TD/SMP on, vt-netd's probe can
  put a VT5xx line into sessions, and the plain pty then drops the
  streams. Nothing is added to the boot.
- Core loads only; the run ends by loading the menu.
