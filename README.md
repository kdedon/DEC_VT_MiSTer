# DEC_VT: DEC video terminals for MiSTer

One core that is a DEC VT320, VT330, VT340, VT420, VT510, VT520 or VT525
terminal. It runs the original DEC firmware, which you supply.

| Model | What sets it apart |
|---|---|
| VT320 | Mono text, one session |
| VT330 | Mono graphics (ReGIS, sixel) in four grey levels, two sessions, mouse |
| VT340 | The VT330 in colour |
| VT420 | Mono text, two sessions with split screen, up to 38400 baud |
| VT510 | PC keyboard, one session, up to 115200 baud |
| VT520 | PC keyboard, four sessions on three ports, bell and keyclick |
| VT525 | The VT520 in colour |

A session is one connection to a host, with its own screen and settings.

## Screenshots

| | |
|---|---|
| ![VT420 split screen](docs/img/vt420-split.png) | ![VT340 graphics](docs/img/vt340-graphics.png) |
| VT420: two sessions, split screen | VT340: ReGIS and sixel |
| ![VT525 colour text](docs/img/vt525-colour.png) | ![VT525 Set-Up](docs/img/vt525-setup.png) |
| VT525: colour text | VT525: Set-Up |
| ![Amber CRT](docs/img/crt-amber.jpg) | ![Burn-in](docs/img/crt-burnin.jpg) |
| [CRT look](docs/crt-guide.md): amber, glow, curvature | Green, glass, burn-in (RTL simulation) |

## Quick start

You need a MiSTer with an SDRAM board (32 MB or larger), your own dumps of
the terminal and keyboard ROMs, and Python 3 on a PC.

1. Copy `DEC_VT.rbf` to the SD card (`_Utility/` suits the
   [per-model launchers](#one-menu-entry-per-model)).
2. Build the ROM files from a folder of your dumps (any names, any
   layout) and copy `boot0.rom` and `boot1.rom` to `games/DEC_VT/`:

   ```
   python3 tools/mkbootrom.py ~/dumps
   ```

3. Make the settings memory (NVR) files, `VT320.nvr` to `VT525.nvr`,
   and copy them to `games/DEC_VT/`:

   ```
   python3 tools/mknvr.py
   ```

4. Load the core. In its menu, pick **Model**, then **Reset** (bottom of
   the menu); a model change applies at Reset.
5. **Mount NVR** and choose the model's file from step 3.
6. Press **F3** for Set-Up, the terminal's settings screen.

The core starts without an NVR file, with an error message and factory
settings, but then saves nothing.

## ROM files

`mkbootrom.py` recognises each dump by content. It prints the file used
for each part or, for a missing part, its part number, size and md5.

| Model | Firmware it looks for |
|---|---|
| VT320 | 23-054E7 |
| VT330, VT340 | VT340-A cartridge e1-e5 and character ROM E49 23-236E6 |
| VT420 | 23-208E9-00 V1.4 (preferred), V1.3 23-068E9-00, B1.4 2E-C394A-01 |
| VT510 | 23-032ED-00 |
| VT520 | 23-010ED-00 |
| VT525 | 23-011ED-00 |
| Keyboards | LK201 23-004M2-00, LK401 23-LK401 |

| Option | Use |
|---|---|
| `--partial` | Build with what is found; missing models do not start |
| `--vt420 FILE` | Use this file (also `--vt320`, `--vt510`, `--vt520`, `--vt525`, `--lk201`, `--lk401`; `--vt340 FILE` or folder) |
| `-o FILE` | Where to write `boot0.rom`; `boot1.rom` goes next to it (`--kbd-out FILE` to change) |
| `--list` | Show the known dumps |
| `--check boot0.rom` | Name what a built file holds |

`boot.rom` works in place of `boot0.rom`.

To try another firmware without rebuilding, **Load Firmware** loads a
file, unchecked, for the selected model and starts it; **Load LK201 ROM**
replaces the keyboard ROM. Both last until the core is reloaded.

## Settings memory (NVR)

The terminal keeps its Set-Up choices in the mounted NVR file. No NVR file
is shipped.

`python3 tools/mknvr.py [DIR]` writes a file for every model into DIR
(default the current folder) and keeps existing files unless given
`--force`.

| Model | File | First start |
|---|---|---|
| VT320 | `VT320.nvr` | Ready |
| VT330, VT340 | `VT330.nvr`, `VT340.nvr` | Factory settings in both sessions |
| VT420 | `VT420.nvr` | Ready: On Line, two sessions on Comm1 and Comm2 |
| VT510 | `VT510.nvr` | Ready |
| VT520, VT525 | `VT520.nvr`, `VT525.nvr` | Blank; save once, see below |

- Each file is marked with its model. The core loads and saves it only
  while that model runs, so a file mounted under the wrong model stays
  untouched; a model change at Reset checks it again.
- `--model MODEL [FILE]` writes one model's file (default `MODEL.nvr`).
- `--speed BAUD` sets the host speed (VT320, VT420).
- `--mono` gives the VT340 a mono colour map (the `VT330.nvr` default).
- `--check FILE` tells whether a file is valid.

**VT330, VT340** without a file show "VT340 NVR Error - 1" and start
Local: they ignore the host and echo keys on screen. To go On-Line: F3,
Enter on Global Set-Up, Right arrow on On-Line/Local, F3.
`mknvr.py --model vt340 --base saved.bin` starts from a real terminal's
saved NVR instead (`--keep-map` keeps its colour map).

**VT420** without `mknvr.py`. A blank file gives "VT420 NVR Error - 1"
until both sessions are saved (F4 switches session):

1. When the error has gone: F3, Global, set `On Line`, and press Return
   on the comm item until it reads `S1=Comm1,S2=Comm2`. F3.
2. F3, Enable Sessions, Save. F3.
3. F4, F3, Save.

**VT510.** A blank file gives "NVR Error - 1" and cannot be saved over,
as on the real terminal; use `mknvr.py`.

**VT520, VT525.** The `mknvr.py` file is blank: the terminal starts with
factory settings and "Selftest OK".

1. Press F3 as the first key after power-up.
2. Choose **Session > Save settings for all**.

Plain **Save settings** is not enough the first time: the next power-up
silently returns to factory settings. A file that is not a saved image
gives "NVR Error - 1"; Save settings for all repairs it.

To change which port each session uses in a saved file:
`mknvr.py --model vt520 --base saved.nvr --ports comm1 comm2 off off new.nvr`.
Each of the four values is `comm1`, `comm2`, `comm3` or `off`; without
`--ports` all four sessions go on comm1.

## Keyboard

**Keyboard** (VT320, VT330, VT340, VT420) picks the DEC keyboard the PC
keyboard acts as: LK201 (default) or LK401. VT510, VT520 and VT525 take
the PC keyboard as is. Details: [docs/keyboard.md](docs/keyboard.md).

**LK201**

![PC keyboard to LK201](docs/img/keymap-lk201.png)

**LK401**

![PC keyboard to LK401](docs/img/keymap-lk401.png)

With **Fn key** on Right Win, `key_menu_as_rgui=1` in `MiSTer.ini` makes
the Menu key Fn.

**Win+F12** opens the MiSTer menu.

## Sessions and split screen

VT330, VT340 and VT420 run two sessions, VT520 and VT525 four, each on its
own port or several over one line. F4 switches session; Ctrl+F4 splits the
screen. Set-up steps: [docs/sessions.md](docs/sessions.md).

## Serial ports and networking

Each port has an item on the menu page **Comm setup** that says where it
goes: **Comm1 (host)**, **Comm2 (printer)** and **Comm3** (third port on
VT520 and VT525, printer on VT330 and VT340).

| Setting | Where the port goes |
|---|---|
| UART | The MiSTer's Linux serial port (`ttyS1`). Comm1's default. One port only; a second port set to it is off |
| USER port | The pins of the USER connector ([pin map](#user-port-wiring)) |
| Network | A modem on your network: `ATDT host:port` dials Telnet, `ATDS` TLS, `ATD ssh:user@host` SSH |
| Loopback | The port's output wired to its input, as DEC's loopback plug |
| Off | Nothing connected. Default for Comm2 and Comm3 |

### Networking

The terminal dials out; it takes no incoming calls. Steps:
[docs/networking.md](docs/networking.md).

- **Nothing to install:**
  - Comm1 on **UART**, MiSTer's UART mode set to **Modem**.
  - One port, Telnet only.
- **vt-netd**, installed once on the MiSTer:
  - A modem on every port.
  - Telnet, TLS and SSH.
  - Several sessions online at once.

### Speed

Set it in the terminal's Communications Set-Up, as on the real unit:

- VT320, VT330, VT340: up to 19200.
- VT420: up to 38400.
- VT510, VT520, VT525: up to 115200.

Notes:

- On UART, set the same speed in MiSTer's UART settings (it has
  no 76800).
- Above 9600, turn on XON/XOFF flow control in Set-Up and on the host:
  the terminal draws slower than the line. A full screen redraw takes
  about 1.9 s.
- The VT320 ignores the host for about 5 s during power-up (until about
  11 s after Reset).
- On the VT420, loading a soft font with a new name takes about 8 s; the
  terminal makes the host wait.
- On the VT520 and VT525, switching emulation (Terminal type, or `DECTME`
  from the host) takes about 3 s; text sent meanwhile is shown after.

### DUART clock

On the menu page **Comm setup**:

- 3.6864 MHz: exact rates.
- OSC/12: the original board's rates, 2 % slow.

Rates and timing: [docs/hardware.md](docs/hardware.md).

## Mouse (VT330, VT340)

Set **Mouse** to PS/2 mouse (default Off). The MiSTer's mouse then acts as
DEC's VSXXX-AA mouse for graphics input in ReGIS and Tektronix modes and
for the locator buttons. The terminal looks for it at power-up and each
time a program asks for graphics input.

**VT340 monitor** (VT340) switches the picture between Colour and Mono.

**Variant** selects the Worldwide (default) or North American version of
the VT420.

## CRT look

The menu page **CRT effects** imitates the tube: phosphor colour,
persistence, glow, noise, glass, curvature, burn-in and more, all Off by
default. Guide: [docs/crt-guide.md](docs/crt-guide.md).

For even letter strokes, add this to `MiSTer.ini` (why, and the
V-Integer variant, in the guide):

```
[DEC_VT]
vfilter_default=Upscaling - SharpBilinear/SharpBilinear_030.txt
```

## One menu entry per model

`docs/examples/` has a launcher (MGL) for each model, `VT320.mgl` to
`VT525.mgl`.

1. Put `DEC_VT.rbf` in `_Utility/` and copy the MGLs there.
2. Start one, pick its **Model** once, then **Reset**.

Each launcher keeps its own settings, including its volume (set it once
each; MiSTer starts a new one at full volume). All read the ROM files
from `games/DEC_VT/`, and screenshots go to `screenshots/DEC_VT`.

To add files to an MGL: a `<file path>` without a leading `/` is relative
to `games/DEC_VT`; one starting with `/` is used as written.

## Known gaps

On VT520 and VT525, soft fonts and the WYSE 60 emulation (Set-Up >
Terminal type) are checked in simulation only; the other ASCII emulations
and PCTerm are untested.

## USER port wiring

The pins are 3.3 V logic. RS-232 needs an inverting transceiver such as a
MAX3232 or MAX3243. One port on the USER port gets all modem lines; with
two, they share the pins:

| USER_IO | One port | Two ports |
|---|---|---|
| 0 | RXD in | Comm1 RXD in |
| 1 | TXD out | Comm1 TXD out |
| 2 | RTS out | Comm1 RTS out |
| 3 | CTS in | Comm1 CTS in |
| 4 | DTR out | Comm2 TXD out |
| 5 | DSR in | Comm2 RXD in |
| 6 | DCD in | Comm1 DCD in |

- One adapter serves both layouts.
- An unconnected input pin reads "off": tie unused CTS, DSR and DCD
  inputs low at the adapter, or wire them through the transceiver.
- With the HDMI I2S audio switch on, USER_IO 2, 4 and 5 are not
  available.

One MAX3243 at 3.3 V to a DB-25 (terminal side):

| USER_IO | MAX3243 | DB-25 pin |
|---|---|---|
| 1 | T1IN, T1OUT | 2 (TXD) |
| 0 | R1OUT, R1IN | 3 (RXD) |
| 2 | T2IN, T2OUT | 4 (RTS) |
| 3 | R2OUT, R2IN | 5 (CTS) |
| 4 | T3IN, T3OUT | 20 (DTR) |
| 5 | R3OUT, R3IN | 6 (DSR) |
| 6 | R4OUT, R4IN | 8 (DCD) |
| | ground | 7 |

For two ports, move T3OUT and R3IN (jumpers) from DB-25 pins 20 and 6 to
an MMJ (DEC-423) jack for Comm2: T3OUT to MMJ pin 2 (TXD+), MMJ pin 5
(RXD+) to R3IN, MMJ pins 3 and 4 to ground. Comm1 then has no DTR or DSR.

## Troubleshooting

**SDRAM check on UART** (menu page **Comm setup**, default Off). After
each firmware load the core checks its copy in SDRAM and shows the result
in the menu. On, it also
sends a line such as `SDRAM5 ok` out of the MiSTer UART at 9600 baud.

## Building

```
make build         # Quartus: output_files/DEC_VT.rbf
make lint          # Verilator -Wall
make regress       # regression suite (docs/regress.md)
```

Design notes: [docs/hardware.md](docs/hardware.md).

## Thanks

[Blaze](https://github.com/mmastrac/blaze), Matt Mastracci's VT420
emulator with early VT520 work, is where this project started. Its notes
on the VT420 and VT520 hardware and the session protocol guided the first
design, and the simulation benches use its NVR data as a reference. The
core contains none of its code.

## Licence

GPL-3.0-or-later (see LICENSE). Third-party code and its licences:
[THIRD_PARTY.md](THIRD_PARTY.md).

No DEC firmware is included: supply the terminal and keyboard ROMs.

## AI disclosure

This core was developed with AI assistance (Claude, by Anthropic): writing and reviewing the RTL, simulation benches and documentation, analysing the original firmware, and running the hardware tests. Hardware results were checked on a real DE10-Nano.
