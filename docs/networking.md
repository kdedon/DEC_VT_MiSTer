# Networking

The terminal reaches Telnet, TLS and SSH hosts through a modem: type
`ATDT host:port` on the terminal, the modem answers `CONNECT`, and the
session runs until the host closes or you hang up. The terminal only
dials out; it takes no incoming calls.

There are two ways to get a modem:

| | Nothing to install | vt-netd |
|---|---|---|
| Extra software on the MiSTer | None | `vt-netd`, installed once |
| Ports | One | Comm1, Comm2 and Comm3, a modem each |
| Telnet | Yes | Yes |
| TLS (`ATDS`) | No | Yes |
| SSH | No | Yes |
| Tells the host the terminal model and screen size | No | Yes |
| Speed | MiSTer's UART speed must match the terminal's | Nothing to match |

## Nothing to install: MiSTer's own modem

1. Core menu, page **Comm setup**: **Comm1 (host)** = **UART**
   (the default).
2. Open the menu with **Win+F12** and press **Right** for the **System**
   page. Pick **UART mode**.
3. On the **UART Mode** page set **Connection: Modem** (**Link** becomes
   **TCP**) and set **Baud** to the speed in the terminal's
   Communications Set-Up (Modem starts at 38400).
4. **Save** on that page, or the next core load is back to None.
5. On the terminal: `ATDT host:port`.

- The modem answers `CONNECT 38400` whatever the Baud setting; the line
  runs at the Baud setting.
- `+++` then `ATH` hangs up, but both also reach the host.
- Only one port can have the MiSTer UART.
- This modem is MiSTer's MidiLink; its commands differ from vt-netd's
  below.

## vt-netd

`vt-netd` is a small program that runs on the MiSTer's Linux next to the
stock MiSTer software.

### Install

1. Unzip `releases/vt-netd_<date>.zip` into `/media/fat/` on the MiSTer;
   it makes `/media/fat/vt-netd/`. To build it yourself instead:
   `make -C tools/vt-netd` (needs the ARM toolchain), then copy
   `vt-netd`, `install.sh` and `vt-netd.sh` to `/media/fat/vt-netd/`.
2. On the MiSTer (ssh or console): `sh /media/fat/vt-netd/install.sh`.

It starts now and at every boot. `vt-netd.sh` in the MiSTer's Scripts
menu stops and starts it. `sh install.sh remove` uninstalls.

`install.sh` puts the program in `/media/fat/linux/`, the script in
`/media/fat/Scripts/`, and adds these lines to
`/media/fat/linux/user-startup.sh`, leaving the rest of that file alone
(without the script, add them yourself):

```sh
# vt-netd begin
[ -x /media/fat/linux/vt-netd ] && /media/fat/linux/vt-netd
# vt-netd end
```

### Dial

1. Core menu, page **Comm setup**: set the port (**Comm1 (host)**,
   **Comm2 (printer)** or **Comm3**) to **Network**.
2. Leave **Net lines** on **Dial-out**. The item is greyed
   while vt-netd is not running.
3. On the terminal, type a command:

| Command | What it does |
|---|---|
| `ATDT host[:port]` | Telnet, port 23 by default. Add `,raw` for a plain connection without Telnet |
| `ATDS host[:port]` | TLS, port 992 by default, certificate checked. Add `,noverify` to skip the check |
| `ATD ssh:[user@]host[:port]` | SSH, with the MiSTer's own client ([below](#ssh)) |
| `+++` | Back to commands without hanging up |
| `ATO` | Back to the connection |
| `ATH` | Hang up |
| `ATI3` | Why the last dial failed |

Pressing a key while it dials cancels the call. TLS uses what the stock
MiSTer image already has; nothing else is installed. All commands:
[vt-net-protocol.md](vt-net-protocol.md).

### SSH

`ATD ssh:me@host` (`ATD ssh:me@host:2222` for another port) runs the
MiSTer's `ssh` client.

1. The modem answers `CONNECT`.
2. The host-key question and the password prompt appear on the terminal;
   answer them there.
3. The session runs with `TERM=vt220` and follows the terminal's screen
   size.
4. When the host closes, `ssh` prints "Connection closed" and the modem
   `NO CARRIER`; `ATI3` then shows `ssh ended, status 0`.

- `ATH`, or dropping DTR, hangs up.
- Keys and known hosts are root's, in `/root/.ssh`.
- User and host names: letters, digits, `.`, `_` and `-`.
- Without a port, `~/.ssh/config` applies.

### Flow control

With XON/XOFF on in the terminal's Set-Up, vt-netd stops sending when the
terminal asks, so nothing is lost at any speed.

- `AT&K4` (default): XON/XOFF stay between terminal and modem.
- `AT&K0`: they pass to the host as data. Use it, with the terminal's
  flow control off, for programs that need Ctrl-S and Ctrl-Q, such as
  Emacs.

### Screen size

On a Telnet call vt-netd tells the host the terminal model and the size
of the session's screen (columns, and 24, 36 or 48 lines), again whenever
it changes. A Raw line gets the size on its device (`stty size`).

- VT330, VT340, and Comm2 of the VT510: always 80 x 24.
- VT520, VT525 with several sessions on one port: the lowest-numbered
  session's size.
- A printer port reports no size.

## A login on the terminal: Raw lines

With **Net lines** on **Raw**, each network port is a serial
device on the MiSTer's Linux instead of a modem:
`/run/mister-serial/comm1`, `comm2`, `comm3`. Run anything on it that
expects a serial line, for example a login:

```
agetty -L 9600 /run/mister-serial/comm1 vt420
```

- The speed given there does not matter; the terminal's own speed applies.
- The device stays through a terminal reset. It goes when the port leaves
  Raw, the core is unloaded or vt-netd stops.
- XON/XOFF from the terminal work as on a serial port: honoured while
  the device has `ixon` set (the default), passed as data once a program
  clears it. While honoured, the terminal's XOFF, or output it has not
  yet taken, blocks the writing program, so it stays a fraction of a
  second ahead of a slow terminal rather than seconds.
- A program that sets the device raw (`stty raw`, Python `tty.setraw`)
  clears `ixon`: set it again, or a slow terminal is overrun.
- A writer may close the device at once (`cat file >
  /run/mister-serial/comm1`): what it wrote is still delivered, with flow
  control.
- Behind a relay such as `socat`, keep `ixon` on vt-netd's end
  (`socat /run/mister-serial/comm1,raw,echo=0,ixon=1 ...`), or the
  terminal can be overrun.
- The terminal's Break key reaches the program as a serial break.

## Several sessions on one port

A VT420 or VT520/VT525 can run all its sessions over one line (DEC calls
this TD/SMP). vt-netd plays the host on a Raw line and gives each session
its own device.

1. Core menu, page **Comm setup**: **Comm1 (host)** = **Network**,
   **Net lines** = **Raw**.
2. Terminal Set-Up ([sessions.md](sessions.md)):
   - VT520, VT525: Communication > Port select, two or more sessions on
     comm1; save.
   - VT420: Global, `Sessions on Comm1`; then Enable Sessions.
3. On the MiSTer, run a login on each session:

   ```
   agetty -L 9600 /run/mister-serial/comm1.s1 vt520
   agetty -L 9600 /run/mister-serial/comm1.s2 vt520
   ```

4. Open sessions from the terminal (F4, or Caps Lock + keypad 1-4).

- A session's device appears when the terminal opens it and goes when it
  closes.
- On the VT520 and VT525 devices are numbered in the order sessions are
  opened: the first one opened is `.s1`, whatever its number on the
  terminal.
- When vt-netd stops or the line changes, the terminal shows "Sessions
  disabled" and the port is a plain Raw line again.
- A VT520 or VT525 line with one session, the others on other ports, stays
  a plain Raw line; vt-netd's check for sessions does not show on screen.
- Dial-out lines never do this; for a modem per session use the `modem`
  service below.

### Named sessions

The terminal sends a name when it opens a session: the VT520 session name
(Set-Up > Session), or what you type at the VT420's `Service Name=`
prompt. Start vt-netd with `--ssu-service NAME=TARGET` (up to 16) to say
what a name opens. Names ignore case; `*` stands for sessions without a
name.

| TARGET | The session is |
|---|---|
| `pty` | A device, as above (the default) |
| `exec:CMD` | The command CMD, run by the shell with `TERM=vt520` (or `vt420`); the session closes when it ends |
| `modem` | A modem: `ATDT host:port` dials from that session |
| `host[:port]` | A Telnet connection made when the session opens (`,raw` for plain, `,noverify` as for dialling); the session closes when the host hangs up |
| `tls:host[:port]` | The same over TLS |
| `ssh:[user@]host[:port]` | An SSH connection, as dialled; the session closes when `ssh` ends |

Example: a login for unnamed sessions, a Telnet connection for the session
named `bbs`, a modem for the one named `at`:

```
vt-netd --ssu-service '*=exec:/bin/login' --ssu-service bbs=bbs.example:23 --ssu-service at=modem
```

A named session without a service gets the device `comm1.NAME` (names up
to 20 letters, digits, `-` or `_`), so `agetty` on `comm1.mail` serves
the session named `mail`.

## vt-netd options

To change how it starts at boot, edit its line in
`/media/fat/linux/user-startup.sh`.

| Option | Meaning |
|---|---|
| `-f` | Stay in the foreground and log to the screen (default: background, log in `/var/log/messages`) |
| `-v` | Log more |
| `-p PIDFILE` | Lock file that keeps a second copy from starting (default `/tmp/vt-netd.pid`) |
| `-c CAFILE` | Certificate bundle for TLS instead of the system's |
| `-t`, `--pty-dir DIR` | Where Raw devices appear (default `/run/mister-serial`) |
| `-w`, `--rx-window N` | With XON/XOFF, how many bytes may still reach the terminal after it says stop, 16-4096 (default: 4 ms of the line's speed, 16-128). Keep it under 32 for a VT420 |
| `--ssu=auto\|off` | Several sessions on Raw lines (default auto) |
| `--ssu-off LABEL` | Not on that port, e.g. `comm1`, for a SLIP or PPP line; repeat for more (up to 8) |
| `--ssu-service NAME=TARGET` | What a session name opens; repeat for more (up to 16) |
| `--ssh PATH` | The SSH client (default `ssh`) |
| `--ssh-term NAME` | TERM for SSH (default `vt220`); `model` sends the terminal's own, such as `vt520`, for hosts that know it |

One copy runs at a time. Stopping it hangs up every call and removes the
devices.

Protocol, remaining options, and using vt-netd from another core:
[vt-net-protocol.md](vt-net-protocol.md).
