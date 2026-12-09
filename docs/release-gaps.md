# Release gaps

What is still open before a first public release of the DEC_VT core, and
what each terminal does not support. For maintainers planning the release
and for users checking whether a feature works. This file is internal and
is removed at release; board reports and hand-off notes are in the local
archive `../DEC_VT_archive`.

**Severity**

| Value | Meaning |
|---|---|
| blocker | must be done before a public release |
| should-fix | fix or document before release |
| later | after release |
| doc-only | only needs documenting |

**Size:** S = under half a day, M = one to three days, L = more.

"Board" means a real MiSTer, as opposed to simulation ("sim", "bench").
Chunk names such as `vt420-dld` are regression chunks
([regress.md](regress.md)).

## 1. Repository and history

| Gap | What | Severity | Size |
|---|---|---|---|
| History rewrite | Drop from every commit: `docs/hwtest/2026-11-22b_saved.nvr` (a saved VT420 NVR) and the old docs/hwtest reports and screenshots, which also hold private LAN addresses and full Main logs. Then force-push to a fresh public repo. | blocker | S |
| Commit authors | Some commits are by `Claude (vterm)`; keep or normalise in the rewrite. | doc-only | S |

## 2. User documentation

| Gap | What | Severity | Size |
|---|---|---|---|
| Boot time | Boots take 30-45 s ("Wait" first on VT340/VT330). Host text sent during self-test is lost. | doc-only | S |
| Main version notes | Burn image from an MGL needs Main with 7912f76 (section 5). HDR highlights depend on Main issues #1440/#1441. | doc-only | S |
| Screenshots | docs/img has 3 VT420 shots; none for other models or the CRT effects. | should-fix | S |

## 3. Video and timing

| Gap | What | Severity | Size |
|---|---|---|---|
| Uneven glyph strokes | `[DEC_VT] vfilter_default` is documented (crt-guide). Default Scale stays Normal (SCALE_DFLT flips it); the user chooses after a board look. | should-fix (board look) | S |
| Cursor tearing with VRR | User report; no repro on file. | later | ? |
| SDRAM DQ input hold | Board check: OSD SDRAM check on each SDRAM module. | should-fix | S |
| Fit headroom | 76 % ALMs, 91 % M10K, 84 % DSP; all slacks positive. | later | - |
| VT510 raster | Open: dot clock and porches (43.33 MHz kept; no ROM register sets them), non-overscan picture size, a board look. Settled by the VT510 crystal or a scope. | later | M |
| VT525 | Open ([hardware.md](hardware.md)): raster (7FA4 suggests 1145 dots, 37.8 kHz); blink polarity (+10h shade when VID_CTL b3 = 1 [I]); bank 2 size (the ROM takes 4 pages or more (27h.2); a unit's DRAM count settles it). | later | M |
| VT520 blink phase, 8-line rows | 8- and 10-line rows = run520 (test520modes, 0 px). Blink: VID_CTL b3 toggles every second and no code sets it; which value blanks is the hardware's [I]. Framed vs unframed (7FA4-7FA7, 432 lines centred) is not modelled. | later | S |
| VT320 video | Open ([hardware.md](hardware.md)), needs a real unit: H sync placement and width (scope); F800 bits 2/6 (logic analyser at power-up); display of attribute 02 (invisible; the host can set it only through DECRSPS). | later | S |

## 4. Serial ports, sessions, network

| Gap | What | Severity | Size |
|---|---|---|---|
| vt-netd binary | Not tracked; a release must ship it. | blocker (release asset) | S |
| TD/SMP on the board | vt-netd serves TD/SMP on Raw ports: a pty per session, session-name services, SEND_BREAK, DISABLE and VT520 ZERO/VERIFY. Passes in simulation with the real VT520 and VT420 firmware; not tried on the board. | should-fix | S |
| Comm3 | VT520/VT525 Comm3 never tried on the board. The VT340/VT330 printer port prints in sim (`vt340-prn`), not yet on the board. | should-fix | S |
| USER port | Routes and the MAX3243 adapter never board-tested. | should-fix | S (needs user) |
| VT340/VT330 2641 | MR1 clock factor and DSR/DCD not done. | later | M |
| VT5xx parallel port, Comm4 | Not connected; Comm4 (status 27:25) reserved. | later | M |
| NAWS, VT340/VT330 and VT510 | VT340/VT330 Comm1/Comm2 report no size (vt-netd sends 80 x 24); VT510 Comm2 likewise. Other models report each port's session ([networking.md](networking.md), Screen size). | later | M |
| Comm1 loopback self-test | Firmware test and its Set-Up entry not known. | later | S |
| Keys lost after Menu | Seen once with the old custom Main; not rechecked with stock Main and vt-netd. | later | S |
| MiSTer UART lines | DCD follows DSR, no RI (framework limit). | doc-only | - |

## 5. CRT effects and burn-in

| Gap | What | Severity | Size |
|---|---|---|---|
| Burn image from MGL | `P1S1` needs Main with 7912f76; MiSTer_20261010 resolves it to F1 and loads the image as firmware. Mount from the OSD until the next Main release, then retest. | should-fix (retest) | S |
| Edge fade, vertical hold | Board check. | should-fix | S |
| Border window | Window sizes rest on assumed flyback/retrace times. | later | S |
| Burn accumulate mode | Not designed. | later | M |

## 6. Tools, tests, OSD

| Gap | What | Severity | Size |
|---|---|---|---|
| VT320 board checklist | Never board-tested: Set-Up, Save to the S0 file, network name, the switch back to VT420. | should-fix | S |
| OSD checked indirectly | Never checked by hand: the OSD-written CFG (`DEC_VT_v2.CFG`), "VT340 monitor" hidden on VT330, Model applying at OSD Reset only. | should-fix | S |
| Packed ROMs on the board | `boot0.rom`/`boot1.rom` simulated (tb/emu `pack`); not yet loaded on the board. | should-fix | S |
| LK401 on the board | Simulated (tb/lk201 `lk401`, `cells401`; regress `vt420-lk401`). Needs the LK401 ROM in `boot1.rom`. Not yet tried on the board: typing, both Shifts, Compose, LEDs, keyclick, bell. | should-fix | S |

## 7. Not supported, per terminal

| Kind | Meaning |
|---|---|
| firmware | the real terminal behaves the same way |
| core | a gap in the core |
| unverified | read from the manual or inferred, not tested |

### All models

| Feature | Status | Kind |
|---|---|---|
| Original keyboards other than LK201 / LK401 / PC MF2 | LK401 (OSD Keyboard) runs its own ROM; simulated only, not yet on the board. VT5xx get a PC keyboard only. | core |
| National keyboards | PS/2 keys map by position to a US layout; the firmware's language setting is untested. | unverified |
| Modem lines on the MiSTer UART | DCD = DSR, no RI. | core (framework) |
| RS-232 on the USER port | Needs an adapter; untested. | unverified |

### VT420

| Feature | Status | Kind |
|---|---|---|
| Printer on Comm2 | Route exists; printing not tested. | unverified |
| 36/48 lines per screen | Not tested on the board. | unverified |
| Downloaded soft fonts (DECDLD) | Glyphs shown in sim (`vt420-dld`; `vt420-dld2`: both sessions, 132 columns) and on a board (both sessions, 80 and 132 columns, 36/48 lines). A new font name takes 8.3 s per session: the firmware rebuilds one glyph per frame and holds the host by XOFF. | firmware |

### VT320

| Feature | Status | Kind |
|---|---|---|
| Set-Up, NVR Save | Not tested on the board. | unverified |
| Downloaded soft fonts (DECDLD) | Sim (`vt320-dld`) at 80 columns; 132 columns not tested; not seen on a board. | unverified |
| Host text in the first ~11 s | Lost: the firmware hangs up after power-up (DTR off, receiver off) and reconnects about 5.4 s later. | firmware |
| Attribute bits 01/02 | 02 = invisible in reports and print, SGR 8 ignored, not shown; 01 unused. | firmware |

### VT510

| Feature | Status | Kind |
|---|---|---|
| Bell, keyclick (tone at 7FD0) | Built; pitch and levels inferred, not checked on a board. | unverified |
| ASCII emulations, PCTerm, SCO console | Not tested. | unverified |
| Refresh rate, Overscan, 36/48 lines | Firmware raster per mode; dot clock inferred; not seen on a board. | unverified |
| Saving from an erased NVR | Not possible on the real terminal either; use `tools/mknvr.py --model vt510`. | firmware |

### VT520, VT525

| Feature | Status | Kind |
|---|---|---|
| Margin bell, DECPS | Built; base clock and level steps inferred. | unverified |
| "ASCII emulation" menu greyed | Dimmed while Terminal type is a VT or SCO mode; after DECTME 5 (WYSE 60) it opens (sim, `vt520-ascii`). | firmware |
| ASCII emulations | WYSE 60 (cursor address, ESC G attributes, ESC R, clear) equals run520 in sim. Not tested: WYSE 50/150, TVI, ADDS, SCO console. | unverified |
| PCTerm | Not tested. | unverified |
| Refresh rate, Overscan, 36/48 lines | 72 Hz only; overscan sets VID_CTL b6, not modelled; not seen on a board. | unverified |
| Key encoding, Data processing keys | Dimmed by the firmware with a PC keyboard. | core (keyboard choice) |
| Downloaded soft fonts (DECDLD) | Bench = run520 (`vt520-dld`, `vt525-dld`); not seen on a board. | unverified |
| Energy saver, CRT saver, overscan | Not tested. | unverified |

### VT330, VT340

| Feature | Status | Kind |
|---|---|---|
| ANSI colour text (SGR 30-47) | Shown as plain text. | firmware |
| Erased NVR | "VT340 NVR Error - 1", then Local (firmware 42A7). `mknvr.py` makes a valid file; README gives the keys to go on line. | firmware |
| Down scroll (IL, RI, DL) and Y offset | Benches only (tb/vt340_adder `make scroll`, IL/DL at 19200); not seen on a board. | unverified |

## 8. Release checklist

| Item | State |
|---|---|
| History rewrite | Missing (section 1). |
| `releases/DEC_VT_YYYYMMDD.rbf` | Missing. |
| vt-netd release asset | Missing. |
| MGL files | docs/examples, one per model, no firmware file. Folder still to decide: `_Utility` or `_Computer`. |
| ROMs | `boot0.rom`: every model's firmware; `boot1.rom`: LK201 and LK401 ROMs. `tools/mkbootrom.py` builds both and checks known md5s. |
| NVR images | `tools/mknvr.py` writes every model's file, tagged with its model; VT520/VT525 start from an erased image. |
| Final board pass | Every model on the release RBF with stock Main: boot from the packed `boot0.rom`/`boot1.rom`, Set-Up, Save, network, CRT page, burn image from the OSD. |
