#!/usr/bin/env python3
"""Smoke test for the vt-netd binary: a fake core on a window in a file.

Usage: smoke.py VT_NETD RING_FILE TELNET_PORT TLS_PORT CAFILE PORT_BASE PTY_DIR
Runs vt-netd -f -v -m RING_FILE, checks the purge of a stale header, brings
the ring up (4 ports, 4 KB: dial-out, dial-out, answer, raw), dials the
telnet and TLS peers from servers.py, calls the answer port, uses the raw
pty, reloads the core (new epoch), drops the magic, then sends SIGTERM and
checks the exit.
"""
import mmap, os, signal, socket, struct, subprocess, sys, time

MAGIC = int.from_bytes(b"MSTRSERL", "little")
VTND = int.from_bytes(b"VTND", "little")
N, SCODE, S = 4, 2, 4096
fails = 0


def check(cond, what):
    global fails
    print(("ok   " if cond else "FAIL ") + what, flush=True)
    fails += not cond


def s8(s):
    return int.from_bytes(s.ljust(8, b"\0")[:8], "little")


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
        self.m[8 * i:8 * i + 8] = struct.pack("<Q", v)   # one store, not bytewise

    def pw(self, p, o, v=None):
        return self.w(0x20 + 0x10 * p + o, v)

    def reset(self, epoch, modes=(1, 1, 2, 3 | 8), labels=(b"tty0", b"tty1", b"tty2", b"tty51")):
        self.epoch = epoch
        for p in range(N):
            self.tx_wr[p] = self.rx_rd[p] = 0
            self.rx[p] = b""
            self.pw(p, 0, 0)
            self.pw(p, 3, 0)
            self.pw(p, 4, 1)                       # DTR
            self.pw(p, 6, modes[p])
            self.pw(p, 7, 9600 | 8 << 32 | 1 << 38)
            self.pw(p, 8, 24 << 16 | 80)
            self.pw(p, 9, s8(labels[p]))
        self.w(1, s8(b"VT420"))
        self.alive()

    def alive(self):
        self.w(6, 1 | SCODE << 8)
        self.w(7, MAGIC)
        self.w(0, self.epoch | N << 8 | s8(b"SMOK") << 32)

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

    def wait(self, cond, ms):
        end = time.time() + ms / 1000
        while time.time() < end:
            self.pump()
            if cond():
                return True
            time.sleep(0.0005)
        return False

    def expect(self, p, s, ms, what):
        ok = self.wait(lambda: s in self.rx[p], ms)
        check(ok, what + ("" if ok else " (got %r)" % self.rx[p][-80:]))
        self.rx[p] = b""


def main():
    netd, ring, tp, sp, ca, pb, ptys = sys.argv[1:8]
    core = Core(ring)
    core.w(7, MAGIC)                      # header left by an unloaded core
    core.w(5, VTND << 32 | 7)
    log = open(ring + ".log", "w")
    d = subprocess.Popen([netd, "-f", "-v", "-m", ring, "-p", ring + ".pid", "-c", ca,
                          "--bind", "127.0.0.1", "--port-base", pb, "--pty-dir", ptys],
                         stdout=log, stderr=subprocess.STDOUT)
    try:
        return run(core, d, log, ring, tp, sp, int(pb), ptys)
    finally:
        if d.poll() is None:
            d.kill()


def cpu(pid):
    f = open("/proc/%d/stat" % pid).read().rsplit(")", 1)[1].split()
    return (int(f[11]) + int(f[12])) / os.sysconf("SC_CLK_TCK")


def run(core, d, log, ring, tp, sp, pb, ptys):
    time.sleep(0.3)
    check(core.w(7) == 0 and core.w(5) == 0, "stale header purged at start")
    c0, t0 = cpu(d.pid), time.time()
    time.sleep(3)
    print("CPU, no ring: %.2f%%" % (100 * (cpu(d.pid) - c0) / (time.time() - t0)))
    check(core.w(5) == 0, "no answer without a ring")
    core.reset(1)
    check(core.wait(core.acked, 2000), "ring up, epoch 1 answered")
    b8 = core.w(8)
    core.wait(lambda: False, 100)
    check(core.w(8) != b8, "heartbeat moves")

    core.send(0, b"AT\r")
    core.expect(0, b"OK", 1000, "AT answers OK")
    core.send(0, ("ATDT127.0.0.1:%s\r" % tp).encode())
    core.expect(0, b"CONNECT", 3000, "telnet dial on port 0")
    core.wait(lambda: b"HELLO" in core.rx[0], 2000)
    core.wait(lambda: False, 200)
    core.send(0, b"?NAWS\r")
    core.expect(0, b"NAWS=80,24", 2000, "NAWS 80x24")
    core.send(0, b"?TTYPE\r")
    core.expect(0, b"VT420", 2000, "TTYPE from the model word")
    core.send(1, ("ATDS localhost:%s\r" % sp).encode())
    core.expect(1, b"CONNECT", 5000, "TLS dial on port 1")
    core.send(1, b"hi\r")
    core.expect(1, b"ECHO:6869", 2000, "TLS data echoed")
    check(core.pw(1, 10) >> 32 & 1 == 1, "state word marks TLS")

    check(core.pw(2, 11) == pb + 2, "answer port listens on base + 2")
    a = socket.create_connection(("127.0.0.1", pb + 2))
    check(core.wait(lambda: core.pw(2, 5) & 1, 1000), "answer: call raises DCD")
    a.sendall(b"root\r\n")
    core.expect(2, b"root\r", 1000, "answer: caller text reaches the core")
    core.send(2, b"Password:")
    a.settimeout(2)
    got = b""
    while b"Password:" not in got:
        got += a.recv(1024)
    check(True, "answer: core text reaches the caller")

    link = os.path.join(ptys, "tty51")
    check(os.path.islink(link) and core.pw(3, 11) == pb + 3, "raw: pty link and TCP listener")
    fd = os.open(link, os.O_RDWR | os.O_NOCTTY)
    check(core.wait(lambda: core.pw(3, 5) & 1, 1000), "raw: slave open raises DCD")
    os.write(fd, b"\xc0slip\xdb\xdc\xc0")
    core.expect(3, b"\xc0slip\xdb\xdc\xc0", 1000, "raw: pty -> core")
    core.send(3, b"\xc0back\xff\xc0")
    core.wait(lambda: False, 50)
    check(os.read(fd, 64) == b"\xc0back\xff\xc0", "raw: core -> pty")

    # quiet ring for CPU measurement: two ports online, a call, a pty open
    c0, t0 = cpu(d.pid), time.time()
    core.wait(lambda: False, 5000)
    print("CPU, ring up, 4 ports busy and quiet: %.2f%%" % (100 * (cpu(d.pid) - c0) / (time.time() - t0)))

    core.reset(2)
    check(core.wait(core.acked, 1000), "core reload: epoch 2 answered")
    check(core.pw(0, 5) & 1 == 0, "carrier dropped on new epoch")
    a.settimeout(2)
    try:
        closed = a.recv(1024) == b"" or a.recv(1024) == b""
    except OSError:
        closed = True
    check(closed, "answer call hung up on new epoch")
    a.close()
    core.send(0, b"AT\r")
    core.expect(0, b"OK", 1000, "port 0 answers after reload")

    core.w(7, 0)
    time.sleep(0.2)
    b8 = core.w(8)
    time.sleep(0.1)
    check(core.w(8) == b8, "magic removed: no more writes")
    core.reset(3)
    check(core.wait(core.acked, 1000), "ring back, epoch 3")
    check(core.wait(lambda: os.path.islink(link), 1000), "pty back")

    os.close(fd)
    d.send_signal(signal.SIGTERM)
    try:
        rc = d.wait(3)
    except subprocess.TimeoutExpired:
        d.kill()
        rc = None
    check(rc == 0, "SIGTERM: clean exit")
    check(core.w(5) == 0, "answer cleared at exit")
    check(not os.path.lexists(link), "pty link removed")
    check(not os.path.exists(ring + ".pid"), "pid file removed")
    log.close()
    print(open(ring + ".log").read(), end="")
    print("%s" % ("all passed" if not fails else "%d FAILED" % fails))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
