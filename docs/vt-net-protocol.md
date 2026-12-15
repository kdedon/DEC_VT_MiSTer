# MiSTer serial bridge: ring protocol and vt-netd

The core's serial lines reach the network, or a pty on the MiSTer's Linux
side (the HPS), through a small shared-memory area in DDR3 called the
ring. `vt-netd` (`tools/vt-netd/`, GPL-3.0), a standalone daemon outside
Main, serves it. This page is the wire-level reference: the memory layout,
the handshake, what vt-netd does in each mode, and DEC's TD/SMP session
protocol as vt-netd speaks it. It is for people writing a core or a host
tool against the ring; for setup and use see
[networking.md](networking.md).

Origin and scope:

- The design note is `docs/serial-bridge.md` in S8000_MiSTer (commit
  14938ba). §2-§6 below carry its content, so they keep its section
  numbers and also describe the other cores that use the ring.
- §7 is vt-netd's own detail; §8 is TD/SMP.
- There is one protocol and no version: nothing older is supported.
- Any core can use the ring. vt-netd checks the magic and layout words,
  never the core name.

Terms: "core" is the FPGA side, "guest" the software running in the core,
"word" a 64-bit little-endian word, "+n" word n of a port descriptor.

## 2. Memory

64 KB at physical 0x30500000 (DDRAM word address 29'h060A_0000), no more.
Neighbours: the VT core keeps 0x30600000-0x307FFFFF for CRT persistence;
the VXT keeps 0x30000000-0x303FFFFF (SPX frame buffer) and 0x30400000
(generic-net).

| bytes | content |
|---|---|
| 0x0000-0x007F | header, words 0-15 |
| 0x0080-0x00FF | reserved |
| 0x0100-0x0FFF | port descriptors, 16 words (128 B) each, up to 30 |
| 0x1000-0xFFFF | rings |

Rules:

- Words are 64-bit little-endian. Every structure starts on a 64-bit
  word, and rings on a 64-byte boundary, so the RTL engine can move
  aligned words and bursts.
- Every word has one writer. The other side only reads it, except where §5
  says vt-netd clears a core word.
- Counters are free-running 32-bit values in bits 31:0. Bits 63:32 are
  written 0.

## 3. Header

| word | writer | bits | content |
|---|---|---|---|
| 0 | core | 7:0 | epoch: new at each core start or reset, never 0 |
|   |      | 15:8 | port count N, 0-30 |
|   |      | 63:32 | core tag, 4 ASCII (diagnostic only; e.g. `S8K0`, `DECV`, `C900`, `VXT2`) |
| 1 | core | 63:0 | model name, ASCII, NUL padded: the default TTYPE answer (e.g. `VT520`) |
| 2-4 | core | | reserved, 0 |
| 5 | vt-netd | 7:0 | epoch answer |
|   |         | 63:32 | identity `'VTND'` (0x444E5456 in memory order) |
| 6 | core | 7:0 | layout, constant 1 (generic-net's field; not a version) |
|   |      | 9:8 | ring size S per direction: 0 = 1 KB, 1 = 2 KB, 2 = 4 KB |
| 7 | core | 63:0 | magic `'MSTRSERL'` (the bytes "MSTRSERL" in memory order) |
| 8 | vt-netd | 31:0 | optional heartbeat, +1 per pass (diagnostic; nothing may depend on it) |
| 9-15 | | | reserved, 0 |

### Ring placement and size

Port p has two rings of S bytes:

| Ring | Direction | Offset |
|---|---|---|
| TX | core -> vt-netd | 0x1000 + 2·S·p |
| RX | vt-netd -> core | 0x1000 + 2·S·p + S |

They must fit: 0x1000 + 2·S·N <= 0x10000. S is a power of two, so every
ring is 64-bit (and 64-byte) aligned. The largest layouts: 30 ports at
1 KB, 15 at 2 KB, 7 at 4 KB.

| core | N | S | ends at |
|---|---|---|---|
| S8000 | 24 | 1 KB | 0xD000 |
| C900 | 6 | 4 KB | 0xD000 |
| VT | 2 (VT320, VT420) or 3 (VT330, VT340, VT510, VT520, VT525) | 4 KB | 0x5000 or 0x7000 |
| VXT | 1 | 4 KB | 0x3000 |

How long a ring lasts:

- 1 KB is about 0.27 s at 38400 baud. vt-netd polls every 1 ms, so
  S = 1 KB is ample for 24 ports.
- At 115200 (11.5 bytes per ms) the VT core's 4 KB lasts 0.36 s.
- Under XON/XOFF the RX window (4 ms of the line) lets a pass be up to
  4 ms late before the line idles.
- No byte is lost either way: the ring is flow-controlled, and the core
  paces RX at the UART's own 16x clock, so every rate is exact.

## 4. Port descriptor: words 0x20 + 0x10·p

| +word | writer | bits | content |
|---|---|---|---|
| 0 | core | 31:0 | tx_wr: bytes put in TX |
| 1 | vt-netd | 31:0 | tx_rd |
| 2 | vt-netd | 31:0 | rx_wr |
| 3 | core | 31:0 | rx_rd |
| 4 | core | 0 | DTR |
|   |      | 1 | RTS (informational) |
|   |      | 15:8 | break count, +1 per break sent by the core's line |
| 5 | vt-netd | 0 | DCD |
|   |         | 1 | RI |
|   |         | 2 | CTS: 1 while the port is open |
|   |         | 3 | DSR: 1 while the port is open |
|   |         | 15:8 | break count, +1 per break from the peer |
| 6 | core | 2:0 | mode: 0 off, 1 dial-out (Hayes), 2 answer, 3 raw |
|   |      | 3 | raw: also listen on TCP (mode 3 only) |
| 7 | core | 31:0 | line rate in bit/s, 0 unknown (display only) |
|   |      | 35:32 | data bits |
|   |      | 37:36 | parity: 0 none, 1 odd, 2 even, 3 mark/space |
|   |      | 39:38 | stop bits: 1, 2, 3 = 1.5 |
| 8 | core | 15:0 | columns, 0 = 80 (for NAWS when this side is the terminal) |
|   |      | 31:16 | rows, 0 = 24 |
|   |      | 32 | no screen: no session on this port (a printer port) |
| 9 | core | 63:0 | port label, ASCII, NUL padded (e.g. `tty8`): pty and log names |
| 10 | vt-netd | 7:0 | state: 0 off, 1 command, 2 dialling, 3 online, 4 online in command mode, 5 listening, 6 ringing, 7 raw open |
|    |         | 15:8 | last result: 0 OK, 1 CONNECT, 2 RING, 3 NO CARRIER, 4 ERROR |
|    |         | 31:16 | sequence, +1 per state change or result |
|    |         | 32 | TLS |
|    |         | 33 | Telnet |
| 11 | vt-netd | 15:0 | TCP port being listened on, 0 none |
| 12 | vt-netd | 63:0 | peer TTYPE, ASCII, NUL padded (answer mode; display only) |
| 13 | vt-netd | 15:0 | peer NAWS columns |
|    |         | 31:16 | peer NAWS rows |
| 14 | core | 31:0 | TD/SMP session 1 (wire ID `A`) {rows, columns}, 0 = use +8 |
|    |      | 63:32 | session 2 (`B`) |
| 15 | core | 31:0 | session 3 (`C`) |
|    |      | 63:32 | session 4 (`D`) |

In the DEC_VT core: the OSD offers modes 1 (Dial-out) and 3 (Raw) only,
+6 bit 3 is never set, the line rate in +7 is written 0, and the labels
are `comm1`..`comm3`.

### Ring rules

Unchanged from vt-net.

- **Empty and full.** Empty when wr == rd; full when wr - rd == S. A
  larger distance is an error, and the reader sets its counter to the
  writer's.
- **Order.** The writer stores the data, then the counter. The reader
  loads the counter, then the data, then stores its own counter. A single
  in-order DDRAM port gives this ordering in the core; vt-netd uses a
  barrier.
- **Flow control is the ring.**
  - The core holds TX bytes while TX is full (FIFO, then the line's own
    XOFF/CTS).
  - vt-netd stops reading its socket or pty while RX is full.
  - XON/XOFF from the core's line (§7): while it is in effect vt-netd
    keeps at most a window in RX (4 ms of the rate at which the core
    takes RX, 16-128 bytes, or `--rx-window`) and puts none
    in after an XOFF until XON; a raw line's pty is then read and
    stopped by the same window (§7, Raw mode).
- **Pacing.** The core takes RX bytes no faster than the line's
  programmed rate (a byte per character time). The guest sees real line
  timing, which matters for the C900's SLIP at 6 MHz.
- **Breaks are counts.** The core turns each RX step into a break
  condition of about 250 ms.

## 5. Start, presence and reload: the epoch handshake

No timeout anywhere. Presence is an answer to the core's own epoch: the
core writes a new epoch number at each start, and vt-netd is present once
it has copied that number into its own word.

### Core

At each start or reset:

1. Read word 0. The new epoch is (old epoch + 1) mod 256, skipping 0; any
   other rule that never repeats the last value also works.
2. Write descriptors +0 and +3 = 0, then +4 and +6-9, then words 1, 6 and 7,
   then word 0 with the epoch and N.
3. vt-netd is present while word 5 = {'VTND', ..., epoch}. Until then:
   - DCD, CTS and DSR are low;
   - the rings are unused;
   - the OSD bridge items are greyed (status_menumask bit + `D` prefix).

While running:

4. Rewrite words 0, 6 and 7 at least every 250 ms with the same values.
   This only repairs a purge by a vt-netd that starts after the core (see
   below); it is not a presence signal.
5. Poll the vt-netd words of the active ports (+1, +2, +5, +10) and word 5
   at least every 1 ms. Rewrite +4 and +6-8 when they change.

The DEC_VT core makes a pass every 250 us and rewrites the header every
400 passes (`mstr_serial_ring`).

### vt-netd

- **Purge.** At start, and whenever the FPGA leaves user mode (a core
  load), it clears words 5 and 7 and hangs up every port. A header left
  by an unloaded core is never served. A live core restores word 7 within
  250 ms.
- **Serving.** It serves a ring only when word 7 holds the magic and word
  6 the layout.
- **New epoch** (or the first one seen):
  1. hang up all ports;
  2. resync: tx_rd = tx_wr, rx_wr = rx_rd;
  3. zero +5 and +10-13;
  4. write word 5 = {'VTND', epoch}.
- **Exit** (SIGTERM, SIGINT, normal stop). It hangs up and clears word 5.
  The core greys the items again.
- **Killed without cleanup.** Word 5 stays and the lines stall: TX fills
  and the line's flow control holds the guest; no RX arrives. This is
  accepted. Restarting vt-netd clears word 5, and the core's next rewrite
  of word 7 brings the bridge back. The core sees a new answer only after
  a reset, but the old answer still equals its epoch, so service simply
  resumes.
- **No re-check.** Presence is never re-checked by bumping the epoch: a
  new epoch hangs up every session.

## 6. Modes (vt-netd side)

| Mode | Use | Guest sees |
|---|---|---|
| 0 Off | nothing; +5 and +10 are 0 | - |
| 1 Dial-out | a Hayes modem that dials Telnet, TLS or raw TCP | AT commands and results |
| 2 Answer | a direct line for guest logins | carrier only |
| 3 Raw | an 8-bit pipe to a pty, optionally TCP | plain bytes |

### 1 Dial-out (Hayes)

The existing modem, unchanged, for the VT, VXT and the S8000's `cu`/uucp:

- AT command set, ATD[T|P|S] to Telnet, TLS or raw targets;
- `+++` escape, &D / &C, S2, S7, S12, ATI3;
- results as in §7 below.

Additions:

- `ATS0=n` (n > 0): listen on TCP base + p. An inbound call sends RING
  results, with +5 RI pulsing, and answers after n rings.
- `ATA` answers by hand.
- State 6 shows ringing.

### 2 Answer (direct line, no Hayes)

For guest logins (S8000 getty, C900 console on the network):

- vt-netd listens on TCP base + p (Telnet).
- A connection raises DCD and DSR; the guest's getty sees carrier.
- Peer close drops DCD.
- The guest dropping DTR closes the connection (hang-up).
- One connection per port; a second is refused with a one-line message.
- No AT parsing and no result strings: a getty must not see `RING` or
  `CONNECT`.

Telnet server side:

- WILL ECHO, WILL SGA, DO SGA, DO TTYPE, DO NAWS.
- The peer's TTYPE and NAWS go to +12 and +13 for display. The guest cannot
  use them; ZEUS sets TERM itself.

### 3 Raw

For SLIP and getty-on-HPS:

- An 8-bit transparent pipe: no Telnet, no Hayes, no CR handling.
- vt-netd opens a pty and links it as `/run/mister-serial/<label>` (e.g.
  `/run/mister-serial/tty51`):
  - for the C900, its SLIP bridge `python3 slipbr.py /run/mister-serial/tty51 9600`
    (SLIP to tun0), or pppd, in place of /dev/ttyS1. A pty ignores the termios
    speed; the core's pin UART sets the real line rate;
  - `agetty` for the VXT.
- DCD is high while the pty slave is open; DTR from the core is reported
  but does not close the pty.
- With +6 bit 3 set, vt-netd also listens on TCP base + p for one raw
  client, which shares the pipe with the pty. A pty writer and a TCP writer
  at once are interleaved bytewise; that is the user's problem.

### Listening

- Bind address and port base come from vt-netd's command line:
  `--bind` (default 0.0.0.0, the whole LAN, as asked) and `--port-base`
  (default 2300).
- The TCP port is base + p, shown in +11 so the OSD or a status page can
  print it.
- Listeners open only for ports in answer mode, raw with bit 3, or dial-out
  with S0 > 0. Nothing listens by default.
- networking.md must state that answer mode exposes a login to the LAN
  without TLS. Use `--bind 127.0.0.1` with an SSH tunnel otherwise.

## 7. vt-netd details

### Modem (dial-out mode)

Mode 1 starts in command mode. Command mode takes lines `AT...` ending
in CR, echoed when E1. Defaults: E1 V1 Q0 &D2 &C1.

| command | action |
|---|---|
| `ATDT target`, `ATDP`, `ATD` | dial, Telnet unless the target says otherwise |
| `ATDS target` | dial with TLS |
| `ATH` | hang up (from command mode while connected) |
| `ATO` | back online |
| `ATZ` | hang up, reset settings |
| `ATE0/1 ATV0/1 ATQ0/1` | echo, verbose results, quiet |
| `AT&D0/1/2` | DTR drop: ignore / command mode / hang up (default 2) |
| `AT&C0/1` | DCD always on / follows the connection (default 1) |
| `AT&K4`, `AT&K0` | XON/XOFF from the guest is flow control, not sent (default) / data |
| `AT&F` | defaults; `&W`, `X`, `M`, `L`, `B` accepted, ignored |
| `ATSn=v`, `ATSn?` | S0 rings before answering (0, no listener), S2 escape char (43), S7 dial timeout s (30), S12 guard 1/50 s (50) |
| `ATI`, `ATI3` | `VT-NETD`; reason for the last failure |
| `A/` | repeat the last dial line |
| `ATA` | answer a ringing call |

**Target:** `[raw://]host[:port][,raw][,noverify]` or
`ssh:[user@]host[:port]`.

- Port defaults to 23, with TLS 992; IPv6 as `[addr]:port`.
- `raw` = plain TCP, no Telnet.
- `ssh:` works after `ATD` or `ATDT` (`ATDSSH:` is SSH too); `ATDS ssh:`
  is ERROR.

**Results:** `OK`, `CONNECT`, `RING`, `NO CARRIER`, `ERROR` (V0: 0-4). Any
key while dialling aborts with NO CARRIER.

**Escape:** guard time, `+++` with less than the guard time between them,
guard time again, then `OK` and command mode. The `+` bytes are also sent
to the host (Hayes behaviour).

**Telnet** (RFC 854/855):

- IAC is doubled both ways.
- CR is sent as CR NUL, and CR NUL received as CR, unless BINARY is on in
  that direction.
- At connect vt-netd offers WILL TTYPE, WILL NAWS, DO SGA. It accepts
  WILL/DO for BINARY, ECHO (remote), SGA, TTYPE, NAWS and refuses others.
- TTYPE IS answers the core's model name (header word 1; `VT100` when
  empty).
- NAWS is sent when agreed and again when descriptor word +8 changes.
  With +8 bit 32 set NAWS is not offered, and WONT NAWS withdraws it from
  a live call; clearing the bit offers it again.
- Breaks: TX break count -> IAC BRK; IAC BRK received -> RX break count.

**TLS:**

- OpenSSL 1.1 (or 3), loaded with dlopen at the first TLS dial.
- The peer is verified, with a host name (or IP) check, against CA bundles
  already on the system: the certifi bundle of the stock image
  (`/usr/lib/python3.9/site-packages/certifi/cacert.pem`) and OpenSSL's
  default file and directory.
- With none found the dial fails with NO CARRIER and ATI3 says so;
  `,noverify` skips verification.
- SNI is sent for names.

**SSH:**

- Runs `ssh [-p port] -- [user@]host` by execvp, without a shell, on a
  new pty: getty-like termios, session leader with the pty as its
  controlling tty, no other inherited fds. `--ssh PATH` picks the client.
- User and host: `[A-Za-z0-9._-]`, no leading `-` (IPv6 in brackets also
  `:` and `%`); anything else is ERROR.
- TERM is `vt220`, or `--ssh-term` (`model`: header word 1 in lower case,
  e.g. `vt520`). The pty's window size follows +8.
- CONNECT when `ssh` starts. Its exit, after its last output is read, gives
  NO CARRIER, and ATI3 `ssh ended, status N`.
- Hang-up (ATH, DTR drop) sends SIGHUP, then SIGKILL after 2 s; children
  are reaped.
- 8-bit data through the pty; &K4 and the RX window apply as on Telnet.
- Keys and `known_hosts` are root's `~/.ssh`.

DNS runs in a short-lived thread; sockets are non-blocking; no call in
the poll waits on the network.

### Incoming calls (answer mode, dial-out with S0 > 0)

- **Ringing.** RING every 2 s; RI (+5 bit 1) is high for the first second
  of each. The first RING comes as the call arrives; with S0 = n the call
  is answered with CONNECT after the n-th. ATH while ringing rejects the
  call; a caller that leaves while ringing stops it with no result.
- **Busy.** A call is taken only in command mode (dial-out) or while no
  call is up (answer, raw TCP). Others get `port busy` and are closed.
- **Telnet.** vt-netd is the Telnet server for incoming calls, in dial-out
  and answer mode alike: WILL ECHO, WILL SGA, DO SGA, DO TTYPE, DO NAWS,
  then TTYPE SEND once the peer agrees. CR LF and CR NUL from the peer
  arrive as CR; the guest's CR goes out as CR NUL. The peer's first 8
  TTYPE bytes go to +12, NAWS to +13 (answer and dial-out).
- **Answer mode lines.** DCD and DSR follow the call; CTS is high while
  the port is on. Result codes go to +10 only, never to the guest. A
  falling DTR closes the call.

### Raw mode

- **Pty.** Created when the port enters raw mode, made raw (cfmakeraw,
  CLOCAL) with IXON, and linked as `<pty-dir>/<label>` (default
  `/run/mister-serial`).
- **Label.** +9 when it is letters, digits, `-`, `_` or `.` (not
  leading); otherwise `port<p>`. Two ports with the same label get
  `<label>-<p>` for the second.
- **Window size.** The pty's size (TIOCSWINSZ) follows +8; 0 x 0 with +8
  bit 32 set. A TD/SMP session's pty takes its +14/+15 word, else +8.
- **XON/XOFF.** While the pty has IXON, DC1/DC3 (its VSTART/VSTOP) from
  the core are flow control (IXANY honoured), as on a UART:
  - vt-netd reads the pty only while its queue to the core holds less
    than the RX window (16-128 bytes, or `--rx-window`, at most 1 KB).
  - The slave is stopped while the core is in XOFF or the pty holds a
    window of unread bytes, so a writer blocks in write(). vt-netd
    writes the slave's VSTOP/VSTART into the master; when the slave's
    input is full, TCXONC on the slave instead. A slave closed while
    stopped is restarted; clearing IXON restarts it too.
  - A single large write still goes into the pty's own buffer (about
    20 KB on Linux 6.8) before the next stop.
  This holds after the writer closes the slave, and what it wrote
  before closing is still delivered. Without IXON, or with only a TCP
  client, they are data and the 4 KB queue fills as before.
- **Open or not.** The slave counts as open while the master does not
  report a hang-up. Core bytes are dropped while neither the slave nor a
  TCP client is open. DCD = slave open or TCP client; DSR and CTS are
  high while the port is on.
- **Lifetime.** The pty and its link go when the port leaves raw mode or
  changes its label, at an FPGA reload, when the magic goes, and at exit.
  A new epoch keeps the pty (and listeners) of a port whose mode and
  label are unchanged, so a SLIP or getty process on the slave survives a
  core reset; TCP clients are hung up.

### Daemon

    vt-netd [-f] [-v] [-p PIDFILE] [-c CAFILE] [-m FILE] [--bind ADDR]
            [--port-base N] [--pty-dir DIR] [--rx-window N]
            [--ssu=auto|off] [--ssu-off LABEL]... [--ssu-service NAME=TARGET]...
            [--ssh PATH] [--ssh-term NAME]

| Option | Meaning | Default |
|---|---|---|
| `-f` | stay in the foreground, log to stderr | daemon, syslog |
| `-v` | verbose: core changes, CPU use every minute | |
| `-p PIDFILE` | pid file and single-instance lock | `/tmp/vt-netd.pid` |
| `-c CAFILE` | CA bundle for TLS | the system bundles |
| `-m FILE` | serve a ring in FILE instead of DDR3 (testing) | |
| `-b`, `--bind ADDR` | listen address for answer, raw and S0 ports | 0.0.0.0 |
| `-P`, `--port-base N` | port p listens on TCP N + p | 2300 |
| `-t`, `--pty-dir DIR` | raw-mode pty links | `/run/mister-serial` |
| `-w`, `--rx-window N` | RX ring bytes per port under XON/XOFF, 16-4096. The VT420 may XON with 64 bytes still buffered and XOFF again at 219 of its 254: keep it under 32 there | 4 ms of the line's measured rate, 16-128 |
| `--ssu=auto\|off` | TD/SMP sessions on raw lines, one pty each (§8) | auto |
| `--ssu-off LABEL` | no TD/SMP on that line (up to 8) | |
| `--ssu-service NAME=TARGET` | session name NAME (`*` = no name) opens TARGET: `pty`, `modem`, `exec:CMD`, `ssh:[user@]host[:port]` or a dial string such as `host:port` (up to 16) | |
| `--ssh PATH` | SSH client for `ssh:` targets | `ssh` from PATH |
| `--ssh-term NAME` | TERM for `ssh:` targets; `model` = the terminal's (`vt520`, `vt420`, ...) | `vt220` |

Usage is in `docs/networking.md`.

- One `poll()` per 1 ms pass covers every listener, socket and pty; with
  no ring it looks every 20 ms.
- vt-netd writes the descriptor words it owns only when they change;
  the heartbeat (word 8) every pass.
- Clean exit (SIGTERM, SIGINT, SIGHUP): every call hung up, every pty
  and link removed, word 5 cleared.
- The purge at start and at an FPGA reload clears word 5 only when it
  holds `'VTND'` and word 7 only when it holds the magic, so DDR3 of a
  core that does not use the ring is never written.
- A failed listener or pty is logged once and retried every 5 s.

### Open points against the note

- §4 says DSR is "1 while the port is open"; §6 says an answer-mode
  connection raises DCD and DSR. vt-netd follows §6 for answer mode
  (DSR = call up) and §4 elsewhere.
- Answer mode accepts a call whatever DTR is; only a DTR fall hangs up.
  Whether ZEUS getty needs DCD low between calls is still open (§10.7 of
  the note).
- The port base 2300 is unchecked on the board (§10.4 of the note).

## 8. TD/SMP session multiplexing

TD/SMP is DEC's protocol for running several terminal sessions over one
serial line. vt-netd speaks the host side of it on a Raw port, so 2-4
sessions on one line each get their own pty or service. Usage is in
[networking.md](networking.md). The engine is `vt_ssu.cpp` (no I/O);
`vt_net.cpp` gives each session its own channel.

```
   core TX ring --> [ssu demux] --DC4 cmds--> engine --replies--+
                         | data (sid)                           |
                         v                                      v
        chan[1..4]: pty / Hayes modem / telnet      [ssu mux] --> core RX ring
                         |  bytes out (sid)         ^ credits, SELECT, escapes
                         +--------------------------+
```

A port enters TD/SMP when vt-netd sees the terminal's PROBE, or when the
terminal answers vt-netd's DSR 85 and the PROBE that follows. It leaves on
DISABLE, a DTR drop, a mode or label change or a new epoch.

### vt-netd as host

- **Start.** A VT420 sends its own PROBE. A VT520 never does; vt-netd
  (model word VT520/VT525) sends `CSI ? 85 n` when the line comes up (new
  epoch, Raw mode chosen, DTR raised, or an XON while the line runs). On
  80/81 it probes. 87 also comes from a single-session line whose other
  sessions use other comms, so after 87 the PROBE goes inside an APC
  string, which such a line discards, and TD/SMP starts only on the
  terminal's `!AAD`/`!BAD`; host data keeps flowing meanwhile. The DSR
  answer is not passed to the pty.
- **Sessions.** The terminal opens them (Caps Lock + keypad n, or F4).
  The pty number is the wire ID: the first session opened is `.s1`. A pty
  appears at OPEN and goes at CLOSE.
- **Flow.** Per-session credits (the terminal grants about 200 bytes,
  vt-netd up to 2 KB); a bare XOFF from the terminal stops every session
  within the RX window. Session output is sent round-robin.
- **Break.** SEND_BREAK from the terminal reaches the session as on a
  serial line: SIGINT to the pty's foreground process group with BRKINT,
  nothing with IGNBRK, else a NUL byte. A dialled session's peer gets
  IAC BRK.
- **End.** DISABLE, no answer to the probe, DTR dropped, a mode or label
  change or a new epoch close the session ptys. On a mode or label change
  and at exit vt-netd first sends DISABLE (waiting up to 500 ms for the
  core to take it), so the terminal shows "Sessions disabled" instead of
  waiting. The plain pty `<label>` stays open throughout, silent while
  sessions run. A VT520 RIS drops DTR, closing the sessions; its closing
  XON makes vt-netd probe again.
- Dial-out ports never run TD/SMP: the modem is transparent, so the
  terminal's PROBE goes to whatever was dialled.

### Sources

No DEC wire spec is published. What this section rests on:

- US patent 5,165,020: state machine, commands, credits, retry; no byte
  values.
- EK-VT520-RM §2.5 and §2.13.
- The VT420 RM (DSR `CSI ? 85 n`).
- Captures from the VT420 and VT520 ROMs in simulation:
  `make -C tb/vt520 ssucap` (RTL); `ssuref`, `ssuexp` (run520, the VT520
  reference model); scripted host `tb/vt520/ssu_host.c`.

### Terminal support

| Terminal | TD/SMP | Max sessions | In this core |
|---|---|---|---|
| VT330/VT340 | yes (introduced it) | 2 | VT340 core; untested, check Set-Up |
| VT420 | yes ("Sessions on Comm1" + Enable Sessions) | 2 | yes; blaze spec is from this ROM |
| VT510 | no (single session) | 1 | - |
| VT520/VT525 | yes | 4 | yes |

### Wire format

- The stream is data for the selected session by default.
- A command is `DC4 (14h) <opcode> <params> FS (1Ch)`. Opcodes are
  `!`..`?`.
- Params are 6-bit values + 40h (`@`=0, `A`=1). Session IDs are 1-based
  (`A`, `B`, ...); `@` = all.
- Data escapes: DC4 -> `DC4 T`, DC1 -> `DC4 Q`, DC3 -> `DC4 S`. Bare
  DC1/DC3 are link flow control and pause every session. VT520 ROM:
  `0:2C50-2C74` builds exactly these escapes on transmit; `2:1C40` routes
  a DC4 from the keyboard to the escape path.
- No CRC or checksum (the patent leaves errors to the link). Reliability
  is ack + retry: most commands get `REPORT`
  (`= <op> <id|a> <@ ok | e err>`); the patent retries 3 times and
  declares the link broken after 10 s.

| Op | Name | Format | Host reply |
|---|---|---|---|
| `!` | PROBE / enable | `!<state><variant><max>`; state `@` off, `A` on, `B` on with sessions | to `!@AB`: `!BAB` (or `!AAB`); terminal acks `=!a@` |
| `"` | OPEN_SESSION | `"<id> US <name> US` (`@` = no name) | `="<id>@`, then credits |
| `#` | SELECT_SESSION | `#<id>`; data after it belongs to `<id>` | `=#<id>@`, credits if low |
| `*` | RESET (sent on RIS) | `*<id\|@>` | `=*<id>@`, zero credits |
| `+` | ADD_CREDITS | `+<id><x><y><z>`, 16-bit count over 5+5+5(+1) bits | none |
| `-` | VERIFY_CREDITS | `-<id>` | `=-<id>@`, `0<id>`, new `+` |
| `.` | CLOSE_SESSION | `.<id><reason>` | `=.<id>@` |
| `/` | DISABLE | `/@@@` | `=/a@` |
| `0` | ZERO_CREDITS | `0<id>` | `=0<id>@` |
| `:` | SEND_BREAK | `:<id>` | none (break to that session) |
| `;` `<` `>` | restore request / start / end | | acked; host re-opens its sessions |
| `?` | QUERY_SESSION | `?<id>` | `=?<id>@` or `e` |

Unknown opcodes (`$`..`)`, `1`..`9`) are ignored by the VT420.

**Flow control.** Both sides start with zero credits per session; one
credit = one data byte. The receiver grants credits to match free buffer.
Credits are not acked. This replaces XON/XOFF per session.

### Terminal behaviour (VT520 RM)

- Two or more sessions given the same comm in Port Select = TD/SMP on.
  Going from 1 to 2 sessions sends ENABLE; back to 1 (or Ctrl + Clear
  comm) sends DISABLE.
- F4 / Caps Lock + keypad 1-4 on a session that is not yet open: the
  terminal sends ENABLE if needed, then OPEN_SESSION, else SELECT. If the
  open fails the terminal stays on the previous session. So the terminal
  opens sessions; the host acks.
- The session name (Set-Up Session menu, 30 chars, or DECSSDT host
  sequence) is the OPEN_SESSION application parameter, "used to select a
  desired service".
- Errors shown: "No Session Management response from host", "Unable to
  run with host Session Management version", "Data overrun occurred on
  Session #".

### Host rules

What a host must do to work with both the VT420 and the VT520. The
reasons are in the sections that follow.

- The host must start the handshake: send `!@AB` (or `!@AD`) when the
  line comes up, and again after a long silence / RIS. Accept `!AAD` and
  `!BAD`; on `!BAD` send `;` or re-probe and accept the terminal's
  restore (`<`, OPENs, `>`), acking each.
- Allow 4 sessions; IDs are not session numbers. Use the OPEN name to pick
  a service, not the ID.
- Answer OPEN/SELECT/VERIFY/QUERY/RESET/ZERO/CLOSE/DISABLE within 2 s.
- After the terminal's ZERO, take its next grant as the balance (see
  ZERO, below).
- Treat any REPORT result other than `@` as failure (`a` and `e`).
- Expect the terminal's grant of 200 per session and small top-ups;
  never send more than granted.
- Resync on DC4: drop a partial command.

### VT520 dialect

Measured on 23-010ED-00 V2.1 against the VT420 form. `T>` terminal to
host, `H<` host to terminal; `<US>` = 1Fh; IDs are wire letters.

| Message | Bytes | Dir | VT520 behaviour | VT420 (blaze description) | Same? |
|---|---|---|---|---|---|
| PROBE (host) | `!@AB` | H< | any `!@xy` is accepted; variant and maximum are ignored (`!@BB`, `!@AA`, `!@@B`, `!@AD` all enable) | host may send `!@AB` | yes |
| PROBE reply | `!AAD` | T> | enabled, variant A, **maximum 4 (`D`)**; `!BAD` when sessions are already open | `!AAB` / `!BAB` (max 2) | max differs |
| PROBE ack | `=!a@` | H< | needed; without it the terminal sends `!AAD` again (see Retry) | `=!a@` | yes |
| PROBE NAK | `=!ae` | H< | terminal stops retrying, stays disabled | `=!ae` | yes |
| unsolicited `!AAB` / `!BAB` | | H< | ignored while disabled | answer to a terminal PROBE | n/a |
| terminal PROBE | `!@AD` | T> | **never sent** in any test: not at power-up with S1-S4 on comm1, not on Caps Lock + keypad n, not on leaving Set-Up after Port Select 1 -> 4 sessions (RM 2.6 says it is). The ROM can build it (3:C34C) | terminal may start with `!@AB` | differs |
| OPEN_SESSION (terminal) | `"A<US><US>` | T> | Caps Lock + keypad n on a session not yet open, or the first key typed in the active session after ENABLE. Name = DECSWT (`OSC 21 ; name ST`) of that session: `"C<US>telnet:host1<US>`; **empty name is `<US><US>`** | `"<id><US><name><US>`, `@` = no name | name form |
| OPEN ack | `="A@` | H< | terminal then sends `+A&H` (200 credits) | `="<id>@` | yes |
| OPEN_SESSION (host) | `"A<US><US>` | H< | accepted: `="A@`, `+A&H`; the wire session is attached to the active terminal session | | yes |
| session IDs | | | **wire ID = lowest free letter at OPEN time, not the session number.** Opening S3, S1, S4, S2 gives A, B, C, D; after CLOSE of A the next OPEN is A again | 1 = S1, 2 = S2 (only 2) | differs |
| SELECT_SESSION (terminal) | `#B` | T> | sent before the first data byte after a switch, not on the switch itself; data follows **only after `=#B@`** (20 ms later) | `#<id>` | yes |
| SELECT_SESSION (host) | `#A` | H< | `=#A@`; unknown/closed ID: `=#Aa` | `=#<id>@` | error code |
| REPORT error | `=?Ea`, `=#Aa` | T> | **result `a`** for a session that is not open | `e` | differs |
| ADD_CREDITS (terminal) | `+A&H` | T> | 200 credits per session after OPEN, RESET and VERIFY; then top-ups of 41-81 every 40-60 ms while host data is consumed, keeping about 200 outstanding | credits = free buffer | yes |
| ADD_CREDITS (host) | `+A(@` | H< | 16-bit form `[x]yz`; `+A C` (y = space) for 3 accepted | same | yes |
| VERIFY_CREDITS (terminal) | `-D` | T> | sent 20 ms after the terminal spends its last credit (not when more data waits); answered `=-D@` + credits, or `=-D@`, `0D`, credits after its `=0D@` (both work) | sent when out of credits | yes |
| VERIFY_CREDITS (host) | `-A` | H< | `=-A@`, `0A` (ZERO, host's balance), `+A&H` at once, and `+A&H` again 7-47 ms after the host's `=0A@`: the second grant replaces the first (see ZERO) | `=-<id>@` + credits | extra ZERO |
| ZERO_CREDITS (host) | `0A` | H< | `=0A@`; data waiting for credits goes after the next `+` | `=0<id>@` | yes |
| ZERO_CREDITS (terminal) | `0A` | T> | only after a host VERIFY in these runs; unanswered it is sent again 2.0 s later (then `+A&H` again after the REPORT) | | |
| SEND_BREAK (terminal) | `:A` | T> | Caps Lock + Pause (PC keyboard; F5 on the VT keyboard) in an open session, 310 ms after the key; no REPORT expected, not retried | `:<id>` | yes |
| RESET (host) | `*A` | H< | `=*A@`, then `+A&H` | `=*<id>@` | yes |
| RESET (terminal) | `*` | T> | **never sent**; RIS does not send it (see RIS) | sent on RIS | differs |
| CLOSE_SESSION (host) | `.A@` | H< | `=.A@`; the terminal session stays, Caps Lock + keypad n re-opens it | `=.<id>@` | yes |
| CLOSE_SESSION (terminal) | `.A@` | T> | Port Select: that session = session off, sent 200 ms after leaving Set-Up | `.<id><reason>` | yes |
| DISABLE (host) | `/@@@` | H< | `=/a@`, status "Sessions disabled" | `=/a@` | yes |
| DISABLE (terminal) | `/@@@` | T> | Set-Up Actions, Ctrl + Clear communications | same | yes |
| QUERY_SESSION (host) | `?A` | H< | `=?A@`; not open: `=?Ea` | `@` / `e` | error code |
| SEND_BREAK (host) | `:A` | H< | no reply | none | yes |
| REQUEST_RESTORE (host) | `;` | H< | `=;a@`, `<`, `"<id><US><name><US>` for each open session, `>`; the terminal is the restoring side and waits for `=<a@`, `="A@`, `=>a@` | host restores on the terminal's `;` | direction |
| unknown opcode | `$A` | H< | ignored | ignored | yes |
| link XON/XOFF | `11` | T> | XON after power-up and after Clear comm; bare DC1/DC3 are link flow control | same | yes |
| DSR `CSI ? 85 n` | | H< | before ENABLE: `CSI ? 87 n`, also with one session on this comm and others on other comms (`83` if none; 0:5649); after ENABLE, inside an open session: **`CSI ? 81 ; 4 n`**; after ENABLE with no session selected by the host: no answer | `80;2` enabled, `81;2` pending, `87` sessions on separate lines, `83` one session | 81, 4 |

Also seen:

- The terminal answers host SELECTs one at a time: four sent 18 ms apart
  got three reports; data still went to the right session.
- On the VT420, leaving Set-Up prompts `Service Name=`. Return sends OPEN
  with the typed name, and keys typed at the prompt go into the name.

### Retry and errors

The terminal sends an unanswered command three times: at t, t + 2.0 s and
t + 6.0 s (2 s, then 4 s), and gives up about 4 s after the third:

| Unanswered | Result after ~10 s |
|---|---|
| PROBE reply `!AAD` | "Sessions not enabled - No Session Management response from host" |
| OPEN `"A..` | "No response from host for Session Management" |
| SELECT `#A` | same message; the waiting data byte is then sent anyway |
| VERIFY `-A` | same message; the waiting data byte is then sent anyway (no credits) |

There is no checksum, and a command can be cut: on RIS the terminal
stopped in the middle of `DC4 = #` and never sent its FS. A parser must
drop a partial command when a new DC4 arrives.

### ZERO and the grants around it

Three captures (numbers in brackets are ms of machine time):

1. **Host `-A`, the terminal's `0A` left unanswered.** `=-A@` (18009),
   `0A` (18049), `+A&H` (18076); `0A` again at 20050; after the host's
   `=0A@` (20070) another `+A&H` (20090). No more retries.
2. **Host `-A` answered at once.** `=-A@`, `0A`, host `=0A@`, `+A&H`,
   `+A&H`. A host that adds both has 400 credits. The terminal does not:
   400 bytes sent to S1 1.4 s later drew the same top-ups (+41, +41, +60,
   +41, +59, +60, +60 from 60 ms after the SELECT) as the same 400 bytes
   on a fresh 200-credit session, so the terminal still counted 200
   outstanding. The grant sent before the terminal saw the REPORT is
   void.
3. **Terminal VERIFY answered VT420 style** (host `=-A@`, `0A`, credits
   450 ms later). `=0A@` in 18 ms, the waiting byte 29 ms after the
   credits.

What vt-netd does:

- It answers a terminal VERIFY with REPORT, ZERO, and the grant after the
  ZERO's REPORT, as the terminal answers a host VERIFY.
- After the terminal's ZERO it sends nothing on that session for 300 ms.
  Each ADD_CREDITS in that time replaces the balance instead of adding to
  it.

Open: whether the void grant is a deliberate rule or a side effect of the
VT520 resetting its count on the REPORT is inferred from the top-ups, not
traced in the ROM; the rule above is safe either way. The terminal's ZERO
after an overrun (patent; `3:BE30` sets a ZERO request when a receive
count runs out) was not provoked.

### RIS

`ESC c` in a session re-initialises the whole terminal (about 11 s in the
model, XON at the end).

- It drops DTR 17 ms after the `ESC c` for 4.6 s (RTL bench; run520 does
  not model DTR).
- The terminal sends no RESET, and any command it was sending is cut.
- It comes back with TD/SMP disabled: typed keys go out as plain data and
  Caps Lock + keypad n switch sessions locally.
- The host must probe again (`!@AB`); the reply is then `!AAD`, and
  sessions re-open from `A`.

The VT420 instead sends `*` and keeps the link.

### Timing (RTL, 9600 8N1)

Comm1 at 9600 8N1; the host sends back to back (1.04 ms per byte).
The messages match the run520 capture except the top-up amounts.

| What | Measured |
|---|---|
| terminal byte spacing in a command | 6.67 ms per byte (one per 150 Hz tick, not line speed): a 6-byte PROBE reply takes 33 ms |
| host FS -> first byte of the terminal's answer | 1.9-15 ms (PROBE 8.7 ms, SELECT/QUERY/CLOSE ~11 ms) |
| PROBE `!@AB` sent -> `!AAD` complete | 47 ms |
| Caps Lock released (after keypad n) -> OPEN | ~110 ms |
| OPEN ack -> terminal `+A&H` | 13 ms after the ack's FS |
| terminal SELECT ack -> first data byte | 20 ms |
| last credit spent -> VERIFY | 20 ms |
| unanswered OPEN -> retry | 1987 ms (run520: 2.0 s, then 4.0 s) |
| host data burst 243 bytes to S4 | top-ups of 41-77 credits every 60-80 ms; no overrun |

### Keyboard notes for benches

With the core's MF2 keyboard:

- F4 and Ctrl+F4 go to the host (`CSI 14 ~`).
- F3 opens Set-Up only before the first other key; after that it sends
  `CSI 13 ~`.
- Caps Lock + keypad 0-4 and Caps Lock + Print Screen (Set-Up) always
  work.
- Before ENABLE, Caps Lock + keypad n switches the screen locally and
  sends nothing.
