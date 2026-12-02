"""MCS-51 reference instruction-set simulator for differential tests.

Machine-cycle model (Intel MCS-51 User's Manual):
  * an instruction occupies 1, 2 or 4 machine cycles (MC); its effects land
    at S6 of its last MC;
  * timers increment at S3 of every MC; T0/T1 counter inputs, INT pins and
    interrupt flags are sampled at S5P2;
  * flags sampled in MC n are polled in MC n+1; an interrupt is vectored
    (2-MC LCALL) when the polling MC is the last MC of an instruction, no
    equal/higher level is in service and the instruction was not RETI or a
    write to IE/IP.

Trace lines (one per instruction start, one per vectoring):
  I <mc> <pc> <acc> <b> <psw> <sp> <dptr>
  V <mc> <vector>
"""
import sys

CYC = [0] * 256
LEN = [1] * 256


def _tables():
    two = {0x02, 0x12, 0x22, 0x32, 0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80, 0x90,
           0x43, 0x53, 0x63, 0x72, 0x73, 0x75, 0x82, 0x83, 0x85, 0x92, 0x93, 0xA0, 0xA3,
           0xB0, 0xC0, 0xD0, 0xD5, 0xE0, 0xE2, 0xE3, 0xF0, 0xF2, 0xF3}
    for o in range(256):
        c = 1
        if o & 0x0F == 1 or o in two:
            c = 2
        if o in (0x86, 0x87) or 0x88 <= o <= 0x8F or o in (0xA6, 0xA7) or 0xA8 <= o <= 0xAF:
            c = 2
        if 0xB4 <= o <= 0xBF or 0xD8 <= o <= 0xDF:
            c = 2
        if o in (0x84, 0xA4):
            c = 4
        CYC[o] = c
    three = {0x02, 0x12, 0x10, 0x20, 0x30, 0x43, 0x53, 0x63, 0x75, 0x85, 0x90, 0xD5} | set(range(0xB4, 0xC0))
    twob = {0x05, 0x15, 0x24, 0x25, 0x34, 0x35, 0x40, 0x42, 0x44, 0x45, 0x50, 0x52, 0x54, 0x55,
            0x60, 0x62, 0x64, 0x65, 0x70, 0x72, 0x74, 0x76, 0x77, 0x80, 0x82, 0x86, 0x87,
            0x92, 0x94, 0x95, 0xA0, 0xA2, 0xA6, 0xA7, 0xB0, 0xB2, 0xC0, 0xC2, 0xC5, 0xD0, 0xD2,
            0xE5, 0xF5} | set(range(0x78, 0x80)) | set(range(0x88, 0x90)) | set(range(0xA8, 0xB0)) | set(range(0xD8, 0xE0))
    for o in range(256):
        if o & 0x0F == 1:
            LEN[o] = 2
        elif o in three:
            LEN[o] = 3
        elif o in twob:
            LEN[o] = 2


_tables()

P0, SP, DPL, DPH, PCON, TCON, TMOD, TL0, TL1, TH0, TH1 = 0x80, 0x81, 0x82, 0x83, 0x87, 0x88, 0x89, 0x8A, 0x8B, 0x8C, 0x8D
P1, SCON, SBUF, P2, IE, P3, IP, PSW, ACC, B = 0x90, 0x98, 0x99, 0xA0, 0xA8, 0xB0, 0xB8, 0xD0, 0xE0, 0xF0
RMW = {0x05, 0x15, 0xD5, 0x42, 0x43, 0x52, 0x53, 0x62, 0x63, 0x10, 0xB2, 0x92, 0xC2, 0xD2}


class Cpu:
    def __init__(self, code, iram_size=256):
        self.code = code
        self.xram = bytearray(65536)
        self.iram = bytearray(256)
        self.iram_size = iram_size
        self.sfr = {a: 0 for a in (SP, DPL, DPH, PCON, TCON, TMOD, TL0, TL1, TH0, TH1, SCON, SBUF, IE, IP, PSW, ACC, B)}
        self.sfr.update({P0: 0xFF, P1: 0xFF, P2: 0xFF, P3: 0xFF, SP: 7})
        self.pin = {P0: 0xFF, P1: 0xFF, P2: 0xFF, P3: 0xFF}
        self.pc = 0
        self.mc = 0
        self.insv = [False, False]       # lo, hi
        self.samp = 0                    # flags sampled in the latest MC
        self.poll = 0                    # flags sampled the MC before
        self.prev_pin = 0xFF             # P3 at the previous S5P2
        self.t0_edge = False
        self.t1_edge = False
        self.out = []
        self.pin_hook = None             # pin_hook(cpu) -> may change self.pin

    # ------------------------------------------------------------ memory
    def rd_dir(self, a, rmw=False):
        if a < 0x80:
            return self.iram[a]
        if a in (P0, P1, P2, P3):
            return self.sfr[a] if rmw else (self.sfr[a] & self.pin[a])
        if a == PSW:
            return (self.sfr[PSW] & 0xFE) | self.parity()
        if a == IE:
            return self.sfr[IE] & 0xBF
        if a == IP:
            return self.sfr[IP] & 0x3F
        return self.sfr.get(a, 0xFF)

    def wr_dir(self, a, v, mask=0xFF):
        v &= 0xFF
        if a < 0x80:
            self.iram[a] = (self.iram[a] & ~mask | v & mask) & 0xFF
            return
        if a in self.sfr:
            self.sfr[a] = (self.sfr[a] & ~mask | v & mask) & 0xFF
            if a in (IE, IP):
                self.block = True

    def rd_ind(self, a):
        return self.iram[a] if a < self.iram_size else 0xFF

    def wr_ind(self, a, v):
        if a < self.iram_size:
            self.iram[a] = v & 0xFF

    def parity(self):
        return bin(self.sfr[ACC]).count('1') & 1

    @property
    def a(self):
        return self.sfr[ACC]

    @a.setter
    def a(self, v):
        self.sfr[ACC] = v & 0xFF

    def cy(self):
        return self.sfr[PSW] >> 7

    def set_cy(self, c):
        self.sfr[PSW] = (self.sfr[PSW] & 0x7F) | (c << 7)

    def rn_addr(self, n):
        return ((self.sfr[PSW] >> 3) & 3) * 8 + n

    def push(self, v):
        self.sfr[SP] = (self.sfr[SP] + 1) & 0xFF
        self.wr_ind(self.sfr[SP], v)

    def pop(self):
        v = self.rd_ind(self.sfr[SP])
        self.sfr[SP] = (self.sfr[SP] - 1) & 0xFF
        return v

    def fetch(self):
        v = self.code[self.pc & 0xFFFF] if (self.pc & 0xFFFF) < len(self.code) else 0xFF
        self.pc = (self.pc + 1) & 0xFFFF
        return v

    # ---------------------------------------------------------- one MC
    def flags(self):
        t, s, ie = self.sfr[TCON], self.sfr[SCON], 0
        ie |= (t >> 1) & 1
        ie |= ((t >> 5) & 1) << 1
        ie |= ((t >> 3) & 1) << 2
        ie |= ((t >> 7) & 1) << 3
        ie |= ((s & 3) != 0) << 4
        return ie

    def mc_tick(self):
        if self.pin_hook:
            self.pin_hook(self)
        tcon, tmod = self.sfr[TCON], self.sfr[TMOD]
        p3 = self.sfr[P3] & self.pin[P3]
        # S3: timers
        m0, m1 = tmod & 3, (tmod >> 4) & 3
        run0 = (tcon >> 4) & 1 and (not tmod & 0x08 or (p3 >> 2) & 1)
        if run0 and (not tmod & 0x04 or self.t0_edge):
            self.tinc(0, m0)
        self.t0_edge = False
        if m0 == 3 and (tcon >> 6) & 1:
            th0 = (self.sfr[TH0] + 1) & 0xFF
            self.sfr[TH0] = th0
            if th0 == 0:
                self.sfr[TCON] |= 0x80
        run1 = ((tcon >> 6) & 1 or m0 == 3) and (not tmod & 0x80 or (p3 >> 3) & 1)
        if m1 != 3 and run1 and (not tmod & 0x40 or self.t1_edge):
            self.tinc(1, m1, tf=(m0 != 3))
        self.t1_edge = False
        # S5P2: samples (interrupt flags before the INT pin update)
        self.poll = self.samp
        self.samp = self.flags()
        tcon = self.sfr[TCON]
        if (self.prev_pin >> 4) & 1 and not (p3 >> 4) & 1:
            self.t0_edge = True
        if (self.prev_pin >> 5) & 1 and not (p3 >> 5) & 1:
            self.t1_edge = True
        for bit, it, iebit in ((2, 0x01, 0x02), (3, 0x04, 0x08)):
            if tcon & it:
                if (self.prev_pin >> bit) & 1 and not (p3 >> bit) & 1:
                    tcon |= iebit
            else:
                tcon = tcon | iebit if not (p3 >> bit) & 1 else tcon & ~iebit
        self.sfr[TCON] = tcon
        self.prev_pin = p3
        self.mc += 1

    def tinc(self, n, mode, tf=True):
        tl, th = (TL0, TH0) if n == 0 else (TL1, TH1)
        ovf = False
        if mode == 0:
            lo5 = (self.sfr[tl] + 1) & 0x1F
            self.sfr[tl] = (self.sfr[tl] & 0xE0) | lo5
            if lo5 == 0:
                self.sfr[th] = (self.sfr[th] + 1) & 0xFF
                ovf = self.sfr[th] == 0
        elif mode == 1:
            v = ((self.sfr[th] << 8) | self.sfr[tl]) + 1
            ovf = v > 0xFFFF
            v &= 0xFFFF
            self.sfr[th], self.sfr[tl] = v >> 8, v & 0xFF
        elif mode == 2:
            v = self.sfr[tl] + 1
            ovf = v > 0xFF
            self.sfr[tl] = self.sfr[th] if ovf else v
        else:
            v = self.sfr[tl] + 1
            ovf = v > 0xFF
            self.sfr[tl] = v & 0xFF
        if ovf and tf:
            self.sfr[TCON] |= 0x20 if n == 0 else 0x80

    # ------------------------------------------------------- interrupt
    def irq_decide(self):
        ie, ip = self.sfr[IE], self.sfr[IP]
        if not ie & 0x80:
            return None
        req = self.poll & ie & 0x1F
        if not req:
            return None
        hi = req & ip
        sel = hi if hi else req
        lvl = 1 if hi else 0
        if self.insv[1] or (lvl == 0 and self.insv[0]):
            return None
        src = (sel & -sel).bit_length() - 1
        return src, lvl

    def take(self, src, lvl):
        self.insv[lvl] = True
        if src == 1:
            self.sfr[TCON] &= ~0x20
        elif src == 3:
            self.sfr[TCON] &= ~0x80
        elif src == 0 and self.sfr[TCON] & 0x01:
            self.sfr[TCON] &= ~0x02
        elif src == 2 and self.sfr[TCON] & 0x04:
            self.sfr[TCON] &= ~0x08
        self.out.append('V %d %04X' % (self.mc, src * 8 + 3))
        for _ in range(2):
            self.mc_tick()
        self.push(self.pc & 0xFF)
        self.push(self.pc >> 8)
        self.pc = src * 8 + 3
        self.block = False

    # ------------------------------------------------------- one insn
    def step(self):
        s = self.sfr
        self.out.append('I %d %04X %02X %02X %02X %02X %04X' % (
            self.mc, self.pc, s[ACC], s[B], (s[PSW] & 0xFE) | self.parity(), s[SP], (s[DPH] << 8) | s[DPL]))
        op = self.fetch()
        b1 = self.fetch() if LEN[op] > 1 else 0
        b2 = self.fetch() if LEN[op] > 2 else 0
        for _ in range(CYC[op]):
            self.mc_tick()
        self.block = False
        self.execute(op, b1, b2)
        d = self.irq_decide()
        if d and not self.block:
            self.take(*d)
            d = self.irq_decide()
            while d:
                self.take(*d)
                d = self.irq_decide()
        return op

    def rel(self, r):
        return (self.pc + (r - 256 if r & 0x80 else r)) & 0xFFFF

    def bit_addr(self, bb):
        return (bb & 0xF8, bb & 7) if bb & 0x80 else (0x20 + (bb >> 3), bb & 7)

    def rd_bit(self, bb, rmw=False):
        a, n = self.bit_addr(bb)
        return (self.rd_dir(a, rmw) >> n) & 1

    def wr_bit(self, bb, v):
        a, n = self.bit_addr(bb)
        self.wr_dir(a, v << n, 1 << n)

    def addsub(self, x, sub, carry):
        a, c = self.a, (self.cy() if carry else 0)
        if sub:
            r = a - x - c
            cy = 1 if r < 0 else 0
            ac = 1 if (a & 0xF) - (x & 0xF) - c < 0 else 0
            c6 = 1 if (a & 0x7F) - (x & 0x7F) - c < 0 else 0
        else:
            r = a + x + c
            cy = 1 if r > 0xFF else 0
            ac = 1 if (a & 0xF) + (x & 0xF) + c > 0xF else 0
            c6 = 1 if (a & 0x7F) + (x & 0x7F) + c > 0x7F else 0
        self.a = r & 0xFF
        ov = c6 ^ cy
        self.sfr[PSW] = (self.sfr[PSW] & 0x3B) | (cy << 7) | (ac << 6) | (ov << 2)

    def execute(self, op, b1, b2):
        s = self.sfr
        hi, lo = op >> 4, op & 0xF
        if lo == 1:
            tgt = (self.pc & 0xF800) | ((op >> 5) << 8) | b1
            if op & 0x10:
                self.push(self.pc & 0xFF)
                self.push(self.pc >> 8)
            self.pc = tgt
            return
        if lo >= 4 and not (lo == 4 and hi in (0, 1, 7, 8, 0xA, 0xB, 0xC, 0xD, 0xE, 0xF)) and op != 0xA5:
            # memory operand M
            if lo == 5:
                rd = lambda rmw=False: self.rd_dir(b1, rmw)
                wr = lambda v: self.wr_dir(b1, v)
            elif lo in (6, 7):
                ri = self.iram[self.rn_addr(lo & 1)]
                rd = lambda rmw=False: self.rd_ind(ri)
                wr = lambda v: self.wr_ind(ri, v)
            else:
                ra = self.rn_addr(lo & 7)
                rd = lambda rmw=False: self.iram[ra]
                wr = lambda v: self.wr_ind(ra, v)
            src = b1 if lo == 4 else None
            if hi == 0:
                wr(rd(True) + 1)
            elif hi == 1:
                wr(rd(True) - 1)
            elif hi in (2, 3, 9):
                self.addsub(src if lo == 4 else rd(), hi == 9, hi != 2)
            elif hi == 4:
                self.a = self.a | (src if lo == 4 else rd())
            elif hi == 5:
                self.a = self.a & (src if lo == 4 else rd())
            elif hi == 6:
                self.a = self.a ^ (src if lo == 4 else rd())
            elif hi == 7:
                wr(b2 if lo == 5 else b1)
            elif hi == 8:
                v = rd()
                self.wr_dir(b2 if lo == 5 else b1, v)
            elif hi == 0xA:
                wr(self.rd_dir(b1))
            elif hi == 0xB:
                x, y = (self.a, rd()) if lo == 5 else (rd(), b1)
                self.set_cy(1 if x < y else 0)
                if x != y:
                    self.pc = self.rel(b2)
            elif hi == 0xC:
                v = rd()
                wr(self.a)
                self.a = v
            elif hi == 0xD:
                if lo in (6, 7):
                    v = rd()
                    wr((v & 0xF0) | (self.a & 0x0F))
                    self.a = (self.a & 0xF0) | (v & 0x0F)
                else:
                    v = (rd(True) - 1) & 0xFF
                    wr(v)
                    if v != 0:
                        self.pc = self.rel(b2 if lo == 5 else b1)
            elif hi == 0xE:
                self.a = rd()
            elif hi == 0xF:
                wr(self.a)
            return
        if op in (0x00, 0xA5):
            pass
        elif op == 0x02:
            self.pc = (b1 << 8) | b2
        elif op == 0x12:
            self.push(self.pc & 0xFF)
            self.push(self.pc >> 8)
            self.pc = (b1 << 8) | b2
        elif op in (0x22, 0x32):
            h = self.pop()
            l = self.pop()
            self.pc = (h << 8) | l
            if op == 0x32:
                self.block = True
                if self.insv[1]:
                    self.insv[1] = False
                else:
                    self.insv[0] = False
        elif op == 0x03:
            self.a = (self.a >> 1) | ((self.a & 1) << 7)
        elif op == 0x13:
            c = self.a & 1
            self.a = (self.a >> 1) | (self.cy() << 7)
            self.set_cy(c)
        elif op == 0x23:
            self.a = ((self.a << 1) | (self.a >> 7)) & 0xFF
        elif op == 0x33:
            c = self.a >> 7
            self.a = ((self.a << 1) | self.cy()) & 0xFF
            self.set_cy(c)
        elif op == 0x04:
            self.a = self.a + 1
        elif op == 0x14:
            self.a = self.a - 1
        elif op == 0x10:
            if self.rd_bit(b1, True):
                self.wr_bit(b1, 0)
                self.pc = self.rel(b2)
        elif op == 0x20:
            if self.rd_bit(b1):
                self.pc = self.rel(b2)
        elif op == 0x30:
            if not self.rd_bit(b1):
                self.pc = self.rel(b2)
        elif op == 0x40:
            if self.cy():
                self.pc = self.rel(b1)
        elif op == 0x50:
            if not self.cy():
                self.pc = self.rel(b1)
        elif op == 0x60:
            if self.a == 0:
                self.pc = self.rel(b1)
        elif op == 0x70:
            if self.a != 0:
                self.pc = self.rel(b1)
        elif op == 0x80:
            self.pc = self.rel(b1)
        elif op in (0x42, 0x43, 0x52, 0x53, 0x62, 0x63):
            x = self.a if lo == 2 else b2
            v = self.rd_dir(b1, True)
            v = v | x if hi == 4 else (v & x if hi == 5 else v ^ x)
            self.wr_dir(b1, v)
        elif op == 0x72:
            self.set_cy(self.cy() | self.rd_bit(b1))
        elif op == 0x82:
            self.set_cy(self.cy() & self.rd_bit(b1))
        elif op == 0xA0:
            self.set_cy(self.cy() | (1 - self.rd_bit(b1)))
        elif op == 0xB0:
            self.set_cy(self.cy() & (1 - self.rd_bit(b1)))
        elif op == 0xA2:
            self.set_cy(self.rd_bit(b1))
        elif op == 0x92:
            self.wr_bit(b1, self.cy())
        elif op == 0xB2:
            self.wr_bit(b1, 1 - self.rd_bit(b1, True))
        elif op == 0xC2:
            self.wr_bit(b1, 0)
        elif op == 0xD2:
            self.wr_bit(b1, 1)
        elif op == 0xB3:
            self.set_cy(1 - self.cy())
        elif op == 0xC3:
            self.set_cy(0)
        elif op == 0xD3:
            self.set_cy(1)
        elif op == 0x73:
            self.pc = (((s[DPH] << 8) | s[DPL]) + self.a) & 0xFFFF
        elif op == 0x74:
            self.a = b1
        elif op == 0x84:
            a, b = self.a, s[B]
            if b == 0:
                s[PSW] = (s[PSW] & 0x7B) | 0x04
            else:
                self.a, s[B] = a // b, a % b
                s[PSW] &= 0x7B
        elif op == 0xA4:
            p = self.a * s[B]
            self.a, s[B] = p & 0xFF, p >> 8
            s[PSW] = (s[PSW] & 0x7B) | (0x04 if p > 0xFF else 0)
        elif op == 0x90:
            s[DPH], s[DPL] = b1, b2
        elif op == 0xA3:
            d = (((s[DPH] << 8) | s[DPL]) + 1) & 0xFFFF
            s[DPH], s[DPL] = d >> 8, d & 0xFF
        elif op == 0xB4:
            self.set_cy(1 if self.a < b1 else 0)
            if self.a != b1:
                self.pc = self.rel(b2)
        elif op == 0xC0:
            v = self.rd_dir(b1)
            self.push(v)
        elif op == 0xD0:
            v = self.pop()
            self.wr_dir(b1, v)
        elif op == 0xC4:
            self.a = ((self.a << 4) | (self.a >> 4)) & 0xFF
        elif op == 0xD4:
            a, c = self.a, self.cy()
            if (a & 0xF) > 9 or s[PSW] & 0x40:
                a += 6
            if (a >> 4) > 9 or a > 0xFF or c:
                a += 0x60
            if a > 0xFF:
                self.set_cy(1)
            self.a = a & 0xFF
        elif op == 0xE4:
            self.a = 0
        elif op == 0xF4:
            self.a = ~self.a
        elif op in (0xE0, 0xE2, 0xE3):
            ad = (s[DPH] << 8) | s[DPL] if op == 0xE0 else (s[P2] << 8) | self.iram[self.rn_addr(op & 1)]
            self.a = self.xram[ad]
            s[P0] = 0xFF
        elif op in (0xF0, 0xF2, 0xF3):
            ad = (s[DPH] << 8) | s[DPL] if op == 0xF0 else (s[P2] << 8) | self.iram[self.rn_addr(op & 1)]
            self.xram[ad] = self.a
            s[P0] = 0xFF
        elif op == 0x83:
            ad = (self.pc + self.a) & 0xFFFF
            self.a = self.code[ad] if ad < len(self.code) else 0xFF
        elif op == 0x93:
            ad = (((s[DPH] << 8) | s[DPL]) + self.a) & 0xFFFF
            self.a = self.code[ad] if ad < len(self.code) else 0xFF
        else:
            raise ValueError('op %02X' % op)


def run(code, max_mc, iram_size=256, stop_on_loop=True, pin_hook=None):
    cpu = Cpu(code, iram_size)
    cpu.pin_hook = pin_hook
    while True:
        if cpu.mc >= max_mc:
            s = cpu.sfr
            cpu.out.append('I %d %04X %02X %02X %02X %02X %04X' % (
                cpu.mc, cpu.pc, s[ACC], s[B], (s[PSW] & 0xFE) | cpu.parity(), s[SP], (s[DPH] << 8) | s[DPL]))
            break
        pc = cpu.pc
        op = cpu.step()
        if stop_on_loop and op == 0x80 and cpu.pc == pc and not cpu.sfr[IE] & 0x80:
            cpu.step()
            break
    return cpu


if __name__ == '__main__':
    code = bytearray(open(sys.argv[1], 'rb').read())
    cpu = run(code, int(sys.argv[2]) if len(sys.argv) > 2 else 200000)
    print('\n'.join(cpu.out))
    print('R ' + ''.join('%02X' % v for v in cpu.iram))
