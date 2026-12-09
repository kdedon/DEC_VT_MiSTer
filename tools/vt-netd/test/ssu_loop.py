#!/usr/bin/env python3
"""TD/SMP loopback: vt-netd against a fake VT520 on a window in a file.

Usage: ssu_loop.py VT_NETD RING_FILE PTY_DIR
Port 0 (raw, "vt0") runs the VT520 side of TD/SMP as captured from its ROM:
it answers DSR 85 with 87, the host probes, the terminal opens four
sessions with wire IDs A-D, grants 200 credits each and tops up. Port 1
(raw, "tty9") is excluded with --ssu-off. Checks: per-session data both
ways, credit exhaustion bursts both ways, link XOFF/XON without loss, RIS,
DISABLE, DTR drop and a new epoch. Then session services (exec, dial,
modem, per-name pty), SEND_BREAK, the host's VERIFY answered as the VT520
does, and DISABLE from vt-netd on a mode change and at exit.
"""
import fcntl, mmap, os, signal, socket, struct, subprocess, sys, termios, threading, time

MAGIC = int.from_bytes(b"MSTRSERL", "little")
VTND = int.from_bytes(b"VTND", "little")
N, SCODE, S = 2, 2, 4096
DC1, DC3, DC4, FS, US = 0x11, 0x13, 0x14, 0x1C, 0x1F
fails = 0


def check(cond, what):
    global fails
    print(("ok   " if cond else "FAIL ") + what, flush=True)
    fails += not cond


def s8(s):
    return int.from_bytes(s.ljust(8, b"\0")[:8], "little")


def credits(sid, n):
    x, y = (n >> 10) & 31, (n >> 5) & 31
    p = bytes([sid]) + (bytes([0x20 + x]) if x else b"") + bytes([0x20 + y])
    return b"+" + p + bytes([0x40 + (n & 31) + (0x20 if n & 0x8000 else 0)])


def credits_decode(par):
    v = 0
    for c in par[1:-1]:
        v = v << 5 | (c & 31)
    z = par[-1]
    v = v << 5 | (z & 31)
    return v | (0x8000 if z & 0x20 else 0)


class Core:
    def __init__(self, path):
        with open(path, "wb") as f:
            f.write(b"\0" * 0x10000)
        self.f = open(path, "r+b")
        self.m = mmap.mmap(self.f.fileno(), 0x10000)
        self.tx_wr = [0] * N
        self.rx_rd = [0] * N
        self.rx = [b""] * N
        self.epoch = 1

    def w(self, i, v=None):
        if v is None:
            return struct.unpack_from("<Q", self.m, 8 * i)[0]
        self.m[8 * i:8 * i + 8] = struct.pack("<Q", v)

    def pw(self, p, o, v=None):
        return self.w(0x20 + 0x10 * p + o, v)

    def reset(self, epoch):
        self.epoch = epoch
        for p, label in enumerate((b"vt0", b"tty9")):
            self.tx_wr[p] = self.rx_rd[p] = 0
            self.rx[p] = b""
            self.pw(p, 0, 0)
            self.pw(p, 3, 0)
            self.pw(p, 4, 1)                       # DTR
            self.pw(p, 6, 3)                       # raw, no TCP
            self.pw(p, 7, 9600 | 8 << 32 | 1 << 38)
            self.pw(p, 8, 24 << 16 | 80)
            self.pw(p, 9, s8(label))
        self.w(1, s8(b"VT520"))
        self.alive()

    def alive(self):
        self.w(6, 1 | SCODE << 8)
        self.w(7, MAGIC)
        self.w(0, self.epoch | N << 8 | s8(b"SSUL") << 32)

    def acked(self):
        return self.w(5) == VTND << 32 | self.epoch

    def send(self, p, data):
        for b in data:
            self.m[0x1000 + 2 * S * p + (self.tx_wr[p] & (S - 1))] = b
            self.tx_wr[p] += 1
        self.pw(p, 0, self.tx_wr[p] & 0xFFFFFFFF)

    def pump(self):
        self.alive()
        if not self.acked():
            return
        for p in range(N):
            wr = self.pw(p, 2) & 0xFFFFFFFF
            while self.rx_rd[p] != wr:
                self.rx[p] += bytes([self.m[0x1000 + 2 * S * p + S + (self.rx_rd[p] & (S - 1))]])
                self.rx_rd[p] = (self.rx_rd[p] + 1) & 0xFFFFFFFF
            self.pw(p, 3, self.rx_rd[p])


class Term:
    """The terminal side of TD/SMP on port p, VT520 dialect."""

    def __init__(self, core, p):
        self.core, self.p = core, p
        self.reset()

    def reset(self):
        self.st = 0                   # 0 data, 1 after DC4, 2 in a command
        self.cur = b""
        self.cmds = []
        self.plain = b""
        self.enabled = False
        self.open = []                # wire IDs in use
        self.sel = 0                  # host's SELECT for its data
        self.tsel = 0                 # ours
        self.data = {}
        self.grant = {}               # credits outstanding with the host
        self.used = {}                # bytes taken since the last top-up
        self.credit = {}              # credits the host gave us
        self.topup = True
        self.overrun = 0
        self.stray = 0
        self.xoff = False
        self.single = False           # one session on the line: no TD/SMP
        self.screen = b""
        self.esc, self.csi, self.apc = False, None, False
        self.hidden = 0               # DC4 inside APC

    def show(self, b):
        """A single-session terminal's parser: what reaches the screen."""
        if self.apc:
            if self.esc and b == 0x5C:
                self.apc = False
            self.esc = b == 0x1B
            self.hidden += b == DC4
        elif self.csi is not None:
            self.csi += bytes([b])
            if 0x40 <= b <= 0x7E:
                if self.csi == b"?85n":
                    self.send(b"\x1b[?87n")
                self.csi = None
        elif self.esc:
            self.esc = False
            if b == ord("["):
                self.csi = b""
            elif b == ord("_"):
                self.apc = True
        elif b == 0x1B:
            self.esc = True
        elif b >= 0x20:
            self.screen += bytes([b])

    def send(self, b):
        self.core.send(self.p, b)

    def cmd(self, s):
        self.send(bytes([DC4]) + s + bytes([FS]))

    def byte(self, b):
        if not self.enabled:
            self.plain += bytes([b])
            if self.plain.endswith(b"\x1b[?85n"):
                self.plain = self.plain[:-6]
                self.send(b"\x1b[?87n")
            return
        if not self.sel:
            self.stray += 1
            return
        i = self.sel
        self.data[i] = self.data.get(i, b"") + bytes([b])
        self.used[i] += 1
        self.grant[i] -= 1
        if self.grant[i] < 0:
            self.overrun += 1

    def command(self, c):
        self.cmds.append(c)
        op, par = c[:1], c[1:]
        if op == b"!" and par[:1] == b"@":
            self.cmd(b"!BAD" if self.open else b"!AAD")
        elif c == b"=!a@":
            self.enabled = True
        elif op == b"=" and par[:1] == b'"':
            i = par[1]
            if par[2:] == b"@":
                self.open.append(i)
                self.grant[i], self.used[i], self.credit[i] = 200, 0, 0
                self.data.setdefault(i, b"")
                self.cmd(b"+" + bytes([i]) + b"&H")
        elif op == b"#":
            i = par[0]
            self.sel = i if i in self.open else 0
            self.cmd(b"=#" + bytes([i]) + (b"@" if i in self.open else b"a"))
        elif op == b"+":
            self.credit[par[0]] = self.credit.get(par[0], 0) + credits_decode(par)
        elif op == b"0":
            self.credit[par[0]] = 0
            self.cmd(b"=0" + par[:1] + b"@")
        elif op == b"-":
            # As the VT520: REPORT, ZERO, 200 at once and 200 again on the
            # host's REPORT to the ZERO, which voids the first.
            i = par[0]
            self.cmd(b"=-" + bytes([i]) + b"@")
            self.cmd(b"0" + bytes([i]))
            self.grant[i], self.used[i] = 200, 0
            self.cmd(credits(i, 200))
        elif op == b"=" and par[:1] == b"0":
            i = par[1]
            if i in self.open:
                self.grant[i], self.used[i] = 200, 0
                self.cmd(credits(i, 200))
        elif op == b"/":
            self.cmd(b"=/a@")
            self.enabled = False
            self.open = []
        elif op == b".":
            i = par[0]
            if i in self.open:
                self.open.remove(i)
            self.cmd(b"=." + bytes([i]) + b"@")

    def poll(self):
        self.core.pump()
        rx, self.core.rx[self.p] = self.core.rx[self.p], b""
        if self.single:
            for b in rx:
                self.show(b)
            return
        for b in rx:
            if self.st == 0:
                if b == DC4:
                    self.st = 1
                else:
                    self.byte(b)
            elif self.st == 1:
                if b in b"QST":
                    self.st = 0
                    self.byte({ord("Q"): DC1, ord("S"): DC3, ord("T"): DC4}[b])
                else:
                    self.st, self.cur = 2, bytes([b])
            elif b == FS:
                self.st = 0
                self.command(self.cur)
            else:
                self.cur += bytes([b])
        if self.topup:
            for i in self.open:
                if self.used[i] >= 64:
                    self.cmd(credits(i, self.used[i]))
                    self.grant[i] += self.used[i]
                    self.used[i] = 0

    def wait(self, cond, ms, step=None):
        end = time.time() + ms / 1000
        while time.time() < end:
            self.poll()
            if step:
                step()
            if cond():
                return True
            time.sleep(0.0005)
        return False

    def seen(self, c, ms=2000):
        return self.wait(lambda: c in self.cmds, ms)

    def open_session(self, name=b""):
        i = next(c for c in b"ABCD" if c not in self.open)
        self.cmd(b'"' + bytes([i, US]) + name + bytes([US]))
        return i if self.wait(lambda: i in self.open, 2000) else 0

    def type(self, i, data, ms=5000):
        """Data for session i within the host's credits, VERIFY when out."""
        end = time.time() + ms / 1000
        if self.tsel != i:
            self.cmds = [c for c in self.cmds if c != b"=#" + bytes([i]) + b"@"]
            self.cmd(b"#" + bytes([i]))
            if not self.seen(b"=#" + bytes([i]) + b"@"):
                return False
            self.tsel = i
        while data and time.time() < end:
            if not self.credit.get(i):
                self.wait(lambda: self.credit.get(i, 0) > 0, 100)
                continue
            n = min(self.credit[i], len(data))
            out = b""
            for b in data[:n]:
                out += bytes([DC4, {DC1: 0x51, DC3: 0x53, DC4: 0x54}[b]]) if b in (DC1, DC3, DC4) else bytes([b])
            self.send(out)
            self.credit[i] -= n
            data = data[n:]
            if data and not self.credit[i]:
                self.cmd(b"-" + bytes([i]))      # out of credits: VERIFY
            self.poll()
        return not data


class Pty:
    def __init__(self, path):
        self.fd = os.open(path, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
        self.got = b""
        a = termios.tcgetattr(self.fd)
        a[0] &= ~termios.IXON                      # DC1/DC3 are data here
        termios.tcsetattr(self.fd, termios.TCSANOW, a)

    def read(self):
        try:
            while True:
                b = os.read(self.fd, 4096)
                if not b:
                    break
                self.got += b
        except (BlockingIOError, OSError):
            pass
        return self.got

    def write(self, b):
        while b:
            try:
                n = os.write(self.fd, b)
                b = b[n:]
            except BlockingIOError:
                time.sleep(0.001)

    def close(self):
        os.close(self.fd)


def winsz(fd):
    r, c = struct.unpack("HHHH", fcntl.ioctl(fd, termios.TIOCGWINSZ, b"\0" * 8))[:2]
    return c, r


def echo_server():
    """TCP peer for a dial service: greets, echoes in upper case, hangs up on "bye"."""
    ls = socket.socket()
    ls.bind(("127.0.0.1", 0))
    ls.listen(1)

    def serve():
        while True:
            c, _ = ls.accept()
            c.sendall(b"hello\r\n")
            while True:
                b = c.recv(256)
                if not b or b"bye" in b:
                    break
                c.sendall(b.upper())
            c.close()
    threading.Thread(target=serve, daemon=True).start()
    return ls.getsockname()[1]


def main():
    netd, ring, ptys = sys.argv[1:4]
    core = Core(ring)
    log = open(ring + ".log", "w")
    port = echo_server()
    svc = ["sh=exec:echo ready; read x; echo got $x",
           "intr=exec:trap 'echo INT' INT; echo ready; while :; do sleep 0.05; done",
           "echo=127.0.0.1:%d,raw" % port, "AT=modem", "ssh=ssh:me@box:2200"]
    fake = ring + ".ssh"
    with open(fake, "w") as f:
        f.write('#!/bin/sh\necho "ARGV:$* TERM:$TERM"\nread x\necho "got $x"\n')
    os.chmod(fake, 0o755)
    d = subprocess.Popen([netd, "-f", "-v", "-m", ring, "-p", ring + ".pid", "--pty-dir", ptys, "--ssh", fake,
                          "--ssu=auto", "--ssu-off", "tty9"] + sum((["--ssu-service", v] for v in svc), []),
                         stdout=log, stderr=subprocess.STDOUT)
    try:
        rc = run(core, d, ptys)
    finally:
        if d.poll() is None:
            d.kill()
        log.close()
    if fails:
        print(open(ring + ".log").read(), end="")
    print("ssu_loop: %s" % ("all passed" if not fails else "%d FAILED" % fails))
    return rc


def links(ptys):
    return sorted(n for n in os.listdir(ptys) if ".s" in n) if os.path.isdir(ptys) else []


def run(core, d, ptys):
    time.sleep(0.3)
    core.reset(1)
    t = Term(core, 0)
    check(t.wait(core.acked, 2000), "ring up")
    check(t.wait(lambda: os.path.islink(os.path.join(ptys, "vt0")), 1000), "plain pty vt0")
    main_pty = Pty(os.path.join(ptys, "vt0"))
    plain9 = Pty(os.path.join(ptys, "tty9"))

    # Line up: DSR 85, answer 87, the host probes, the terminal enables.
    check(t.seen(b"!@AB", 4000), "DSR 85 answered 87, host probes !@AB")
    check(t.seen(b"=!a@"), "PROBE answer !AAD acked")
    t.wait(lambda: False, 100)
    check(main_pty.read() == b"", "DSR answer not passed to the plain pty")
    check(b"\x1b[?85n" not in core.rx[1], "--ssu-off line: no DSR 85")
    core.send(1, b"\x14!@AB\x1c")
    p9 = Pty.read
    check(t.wait(lambda: p9(plain9) == b"\x14!@AB\x1c", 1000), "--ssu-off line: PROBE passed as data")

    ids = [t.open_session() for _ in range(4)]
    check(ids == list(b"ABCD"), "four sessions open, wire IDs A-D")
    want = ["vt0.s%d" % k for k in range(1, 5)]
    check(t.wait(lambda: links(ptys) == want, 2000), "session ptys vt0.s1-s4 (%s)" % links(ptys))
    pt = {k: Pty(os.path.join(ptys, "vt0.s%d" % k)) for k in range(1, 5)}
    t.wait(lambda: False, 100)

    # Window sizes: each session its own word (+14, +15), 0 = the line's
    # (+8); the line's pty follows +8, a port without a screen is 0 x 0.
    core.pw(0, 8, (36 << 16) | 80)
    core.pw(0, 14, (((24 << 16) | 132) << 32) | 0)
    core.pw(0, 15, (((24 << 16) | 80) << 32) | ((48 << 16) | 132))
    core.pw(1, 8, 1 << 32)
    want = {1: (80, 36), 2: (132, 24), 3: (132, 48), 4: (80, 24)}
    ok = t.wait(lambda: all(winsz(pt[k].fd) == want[k] for k in want), 1000)
    check(ok, "session ptys sized from +14/+15, else +8 (%r)" % [winsz(pt[k].fd) for k in want])
    check(winsz(main_pty.fd) == (80, 36), "line pty sized from +8")
    check(winsz(plain9.fd) == (0, 0), "no-screen line: pty 0 x 0")
    core.pw(0, 15, (((24 << 16) | 80) << 32) | ((24 << 16) | 80))
    check(t.wait(lambda: winsz(pt[3].fd) == (80, 24), 1000), "session size change reaches its pty")
    core.pw(0, 8, 0)
    core.pw(0, 14, 0)
    core.pw(0, 15, 0)
    core.pw(1, 8, 0)

    # Host -> terminal, per session.
    for k in range(1, 5):
        pt[k].write(b"to s%d\r\n" % k)
    ok = t.wait(lambda: all(t.data[64 + k] == b"to s%d\r\n" % k for k in range(1, 5)), 2000)
    check(ok, "text to vt0.sN arrives only as session N data (%r)" % t.data)
    for k in range(1, 5):
        t.data[64 + k] = b""

    # Terminal -> host, per session.
    check(t.type(ord("B"), b"from B\r"), "session B typed")
    t.wait(lambda: pt[2].read() == b"from B\r", 1000)
    check(pt[2].got == b"from B\r" and all(pt[k].read() == b"" for k in (1, 3, 4)),
          "session B data reaches vt0.s2 only")
    pt[2].got = b""

    # Terminal -> host past the host's grant: VERIFY, then more credits.
    big = bytes((i * 7) % 251 for i in range(3000)).replace(b"\x11", b"Q").replace(b"\x13", b"S")
    big = big[:1000] + b"\x11\x13\x14" + big[1003:]
    check(t.type(ord("C"), big, 10000), "3000 bytes typed into C past 2048 credits")
    t.wait(lambda: len(pt[3].read()) >= len(big), 3000)
    check(pt[3].got == big, "C: all 3000 bytes, escapes undone (%d)" % len(pt[3].got))
    check(any(c == b"=-C@" for c in t.cmds), "C: host answered VERIFY")

    # Host -> terminal past the terminal's grant: stops at zero, no loss.
    t.topup = False
    left = t.grant[ord("D")]
    burst = bytes(range(256)) * 4
    pt[4].write(burst)
    t.wait(lambda: False, 500)
    check(len(t.data[ord("D")]) == left and t.overrun == 0,
          "D: host stops at the grant (%d of %d)" % (len(t.data[ord("D")]), left))
    # Stalled 5 s: the host VERIFYs; the terminal's two grants around its
    # ZERO count once.
    check(t.seen(b"-D", 7000), "D: host VERIFY after 5 s without credits")
    check(t.seen(b"=0D@"), "D: the terminal's ZERO answered")
    t.wait(lambda: False, 800)
    check(len(t.data[ord("D")]) == left + 200 and t.overrun == 0,
          "D: after VERIFY the host sends 200, not 400 (%d)" % (len(t.data[ord("D")]) - left))
    t.topup = True
    t.wait(lambda: len(t.data[ord("D")]) >= len(burst), 3000)
    check(t.data[ord("D")] == burst and t.overrun == 0, "D: burst complete after top-ups, no overrun")

    # Link XOFF/XON: host output stops within the RX window, nothing lost.
    flood = (b"0123456789abcdef" * 250)[:4000]
    pt[1].write(flood)
    t.wait(lambda: len(t.data[ord("A")]) >= 100, 2000)
    t.send(bytes([DC3]))
    t.wait(lambda: False, 30)
    at = len(t.data[ord("A")])
    t.wait(lambda: False, 400)
    held = len(t.data[ord("A")])
    check(held - at <= 128 and held < len(flood), "XOFF: output stops (%d after, %d held)" % (held - at, held))
    t.send(bytes([DC1]))
    t.wait(lambda: len(t.data[ord("A")]) >= len(flood), 5000)
    check(t.data[ord("A")] == flood and t.overrun == 0, "XON: flood complete, no loss")
    check(t.stray == 0, "no host data outside a SELECT")
    for k in range(1, 5):
        check(pt[k].read() == (b"" if k != 3 else big), "pty s%d: nothing extra" % k)

    # RIS: the terminal drops TD/SMP; its final XON makes the host probe.
    n = len([c for c in t.cmds if c == b"!@AB"])
    t.reset()
    t.send(bytes([DC1]))
    check(t.wait(lambda: len([c for c in t.cmds if c == b"!@AB"]) == 1, 2000), "RIS: XON, host probes again")
    check(t.seen(b"=!a@"), "RIS: re-enabled")
    check(t.wait(lambda: links(ptys) == [], 1000), "RIS: old sessions closed")
    check(t.open_session() == ord("A") and t.wait(lambda: links(ptys) == ["vt0.s1"], 1000),
          "RIS: sessions start over from A")
    del n

    # DISABLE: back to a plain line.
    t.cmd(b"/@@@")
    check(t.seen(b"=/a@"), "DISABLE acked")
    t.enabled = False
    check(t.wait(lambda: links(ptys) == [], 1000), "DISABLE: session ptys gone")
    t.send(b"plain\r")
    check(t.wait(lambda: main_pty.read() == b"plain\r", 1000), "DISABLE: plain data to vt0")
    main_pty.got = b""
    main_pty.write(b"back")
    check(t.wait(lambda: t.plain.endswith(b"back"), 1000), "DISABLE: vt0 data to the terminal")

    # One session on the line also answers 87: the probe goes inside APC,
    # nothing shows and host data does not wait.
    t.reset()
    t.single = True
    core.pw(0, 4, 0)
    t.wait(lambda: False, 50)
    core.pw(0, 4, 1)
    check(t.wait(lambda: t.hidden, 4000), "87 from one session: PROBE inside APC")
    main_pty.write(b"host data")
    check(t.wait(lambda: t.screen == b"host data", 300), "87 from one session: host data not held")
    t.wait(lambda: False, 2500)
    check(t.screen == b"host data", "87 from one session: no PROBE on screen (%r)" % t.screen)

    # DTR drop and a new epoch also end TD/SMP; DTR up asks again.
    t.reset()
    core.pw(0, 4, 0)
    t.wait(lambda: False, 50)
    core.pw(0, 4, 1)
    check(t.seen(b"!@AB", 4000) and t.seen(b"=!a@"), "DTR up: DSR 85 and probe again")
    t.open_session()
    check(t.wait(lambda: links(ptys) == ["vt0.s1"], 1000), "session open")
    core.pw(0, 4, 0)
    check(t.wait(lambda: links(ptys) == [], 1000), "DTR drop: session ptys gone")
    core.pw(0, 4, 1)
    t.reset()
    t.seen(b"=!a@", 4000)
    t.open_session()
    t.wait(lambda: links(ptys) == ["vt0.s1"], 1000)
    core.reset(2)
    t.reset()
    check(t.wait(lambda: links(ptys) == [], 1000), "new epoch: session ptys gone")
    check(t.seen(b"!@AB", 6000), "new epoch: host probes again")

    check(t.seen(b"=!a@"), "new epoch: enabled")
    services(t, core, ptys, main_pty, plain9)

    for x in list(pt.values()) + [main_pty, plain9]:
        x.close()
    t.cmds = []
    d.send_signal(signal.SIGTERM)
    t.wait(lambda: d.poll() is not None, 3000)
    check(b"/@@@" in t.cmds, "SIGTERM: DISABLE to the terminal before the ring goes")
    try:
        rc = d.wait(3)
    except subprocess.TimeoutExpired:
        d.kill()
        rc = None
    check(rc == 0, "SIGTERM: clean exit")
    check(not os.path.lexists(os.path.join(ptys, "vt0")), "pty links removed")
    return 1 if fails else 0


def services(t, core, ptys, main_pty, plain9):
    # exec: the command runs on the session's pty; its end closes the session.
    a = t.open_session(b"sh")
    check(a == ord("A"), "exec service: open")
    check(t.wait(lambda: b"ready" in t.data.get(a, b""), 3000), "exec: output reaches the session")
    check(t.type(a, b"abc\r"), "exec: typed")
    check(t.wait(lambda: b"got abc" in t.data[a], 3000), "exec: input reaches the command (%r)" % t.data[a])
    check(t.seen(b".A@", 3000) and a not in t.open, "exec: command ended, host closes the session")

    # SEND_BREAK to a command with BRKINT: SIGINT.
    a = t.open_session(b"intr")
    check(t.wait(lambda: b"ready" in t.data.get(a, b""), 3000), "break: command ready")
    t.wait(lambda: False, 200)
    t.cmd(b":" + bytes([a]))
    check(t.wait(lambda: b"INT" in t.data[a], 2000), "break: SIGINT to the session's command")

    # Dial service: the session is a TCP connection; the peer's hang-up closes it.
    t.data[ord("B")] = b""
    b = t.open_session(b"ECHO")
    check(b == ord("B"), "dial service (name case ignored): open")
    check(t.wait(lambda: b"hello" in t.data.get(b, b""), 3000), "dial: peer's greeting")
    t.type(b, b"xyz")
    check(t.wait(lambda: b"XYZ" in t.data[b], 2000), "dial: data both ways")
    t.type(b, b"bye")
    check(t.seen(b".B@", 3000), "dial: peer hung up, host closes the session")

    # ssh service: the ssh client on the session's pty; its exit closes it.
    s = t.open_session(b"ssh")
    check(t.wait(lambda: b"ARGV:-p 2200 -- me@box TERM:vt220" in t.data.get(s, b""), 3000),
          "ssh service: argv and TERM (%r)" % t.data.get(s, b""))
    t.type(s, b"abc\r")
    check(t.wait(lambda: b"got abc" in t.data[s], 3000), "ssh service: data both ways")
    check(t.seen(b"." + bytes([s]) + b"@", 3000), "ssh service: ssh exited, host closes the session")

    # Modem service: AT commands per session.
    m = t.open_session(b"at")
    t.type(m, b"AT\r")
    check(t.wait(lambda: b"OK" in t.data.get(m, b""), 2000), "modem service: AT answered OK")

    # Unlisted name: a pty linked by name; a SEND_BREAK there is a NUL.
    n = t.open_session(b"mail")
    check(t.wait(lambda: "vt0.mail" in os.listdir(ptys), 1000), "name without a service: pty vt0.mail")
    mp = Pty(os.path.join(ptys, "vt0.mail"))
    t.wait(lambda: False, 50)
    t.type(n, b"to mail")
    check(t.wait(lambda: mp.read() == b"to mail", 1000), "vt0.mail gets the session's data")
    mp.got = b""
    t.cmd(b":" + bytes([n]))
    check(t.wait(lambda: mp.read() == b"\0", 1000), "break on a raw pty: NUL")
    a = termios.tcgetattr(mp.fd)
    a[0] |= termios.IGNBRK
    termios.tcsetattr(mp.fd, termios.TCSANOW, a)
    mp.got = b""
    t.cmd(b":" + bytes([n]))
    t.type(n, b"x")
    check(t.wait(lambda: mp.read() == b"x", 1000), "break with IGNBRK: nothing")
    mp.close()

    # A plain raw line: a break from the core is a NUL on its pty.
    plain9.got = b""
    core.pw(1, 4, 1 | 1 << 8)
    check(t.wait(lambda: plain9.read() == b"\0", 1000), "plain raw line: break is a NUL")

    # Mode change while in TD/SMP: DISABLE; its REPORT is not modem input.
    t.cmds = []
    core.pw(0, 6, 1)
    check(t.seen(b"/@@@", 1000), "mode change: DISABLE to the terminal")
    check(t.wait(lambda: not any(".s" in x or x.startswith("vt0.") for x in os.listdir(ptys)), 1000),
          "mode change: session ptys gone")
    t.send(b"AT\r")
    check(t.wait(lambda: t.plain.endswith(b"OK\r\n"), 1000), "dial-out after DISABLE: first AT answered")
    core.pw(0, 6, 3)
    t.reset()
    check(t.seen(b"!@AB", 4000) and t.seen(b"=!a@"), "back to raw: probed and enabled again")
    del main_pty


if __name__ == "__main__":
    sys.exit(main())
