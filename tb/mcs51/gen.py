"""Random MCS-51 programs for the RTL-vs-ISS differential bench.

  gen.py <seed> <out.bin> [alu|irq]

alu: straight-line random code over every opcode class (ALU, bit, branch,
     call/return, stack, MOVX/MOVC, JMP @A+DPTR, MUL/DIV/DA).
irq: the same body under Timer 0/1 interrupts (modes 1/2, random IP),
     INT0, IE/IP writes in the body, nested ISRs, then a stop.
"""
import random
import sys


class Asm:
    def __init__(self):
        self.b = bytearray()
        self.labels = {}
        self.fix = []
        self.n = 0

    def org(self, a):
        assert a >= len(self.b), (hex(a), hex(len(self.b)))
        self.b += bytes(a - len(self.b))

    def here(self):
        return len(self.b)

    def label(self, name=None):
        if name is None:
            self.n += 1
            name = 'L%d' % self.n
        self.labels[name] = self.here()
        return name

    def new(self):
        self.n += 1
        return 'L%d' % self.n

    def e(self, *bs):
        for x in bs:
            if isinstance(x, tuple):
                kind, name = x
                self.fix.append((len(self.b), kind, name, len(self.b)))
                self.b += b'\0\0' if kind == 'a16' else b'\0'
            else:
                self.b.append(x & 0xFF)

    def done(self):
        for pos, kind, name, _ in self.fix:
            t = self.labels[name]
            if kind == 'a16':
                self.b[pos] = t >> 8
                self.b[pos + 1] = t & 0xFF
            elif kind == 'rel':
                # relative to the end of the instruction: find it from the next fix rule
                end = self.ends[pos]
                d = t - end
                assert -128 <= d <= 127, (name, d)
                self.b[pos] = d & 0xFF
            elif kind == 'a11':
                op = self.b[pos - 1]
                end = pos + 1
                assert (t & 0xF800) == (end & 0xF800)
                self.b[pos - 1] = op | ((t >> 3) & 0xE0)
                self.b[pos] = t & 0xFF
        return bytes(self.b)

    ends = {}

    def ins(self, *bs):
        start = len(self.b)
        self.e(*bs)
        end = len(self.b)
        for f in self.fix:
            if start <= f[0] < end and f[1] == 'rel':
                self.ends[f[0]] = end


SAFE_SFR_RW = [0xE0, 0xF0, 0x82, 0x83, 0x8A, 0x8B, 0x8C, 0x8D, 0xD0]
SAFE_BIT_SFR = [0xE0, 0xF0, 0xD0]


ISR = [False]


def rdir(r):
    if r.random() < 0.8:
        return r.randrange(0x08 if ISR[0] else 0x00, 0x70)
    return r.choice([x for x in SAFE_SFR_RW if not (ISR[0] and x in (0x82, 0x83, 0xD0))])


def rbit(r):
    if r.random() < 0.7:
        return r.randrange(0x00, 0x80)
    base = r.choice(SAFE_BIT_SFR[:2] if ISR[0] else SAFE_BIT_SFR)
    b = base + r.randrange(8)
    if base == 0xD0 and (b & 7) == 0:
        b += 1          # PSW.0 (P) is read-only
    return b


def body(a, r, n, subs, irq=False):
    for _ in range(n):
        k = r.random()
        rn = r.randrange(8)
        ri = r.randrange(2)
        if k < 0.30:
            hi = r.choice([0x0, 0x1, 0x2, 0x3, 0x4, 0x5, 0x6, 0x9, 0xC, 0xE, 0xF, 0xD])
            col = r.choice(['imm', 'dir', 'ri', 'rn'])
            if col == 'imm' and hi in (0x2, 0x3, 0x4, 0x5, 0x6, 0x9):
                a.ins((hi << 4) | 4, r.randrange(256))
            elif col == 'imm' or col == 'dir':
                a.ins((hi << 4) | 5, rdir(r))
            elif hi == 0xD and col != 'ri':
                a.ins(0x00)
            elif col == 'ri':
                a.ins(0x78 | ri, r.randrange(0x20, 0x100) if r.random() < 0.5 else r.randrange(0x20, 0x70))
                p = a.b[-1]
                if 0x70 <= p < 0xA0:
                    a.b[-1] = 0x30
                a.ins((hi << 4) | 6 | ri)
            else:
                a.ins((hi << 4) | 8 | rn)
        elif k < 0.38:
            c = r.randrange(9)
            if c == 0:
                a.ins(0x75, rdir(r), r.randrange(256))
            elif c == 1:
                a.ins(0x85, rdir(r), rdir(r))
            elif c == 2:
                a.ins(0x88 | rn, rdir(r))
            elif c == 3:
                a.ins(0xA8 | rn, rdir(r))
            elif c == 4:
                a.ins(0x78 | ri, r.randrange(0x20, 0x70))
                a.ins(0x86 | ri, rdir(r))
            elif c == 5:
                a.ins(0x78 | ri, r.randrange(0x20, 0x70))
                a.ins(0xA6 | ri, rdir(r))
            elif c == 6:
                a.ins(0x78 | ri, r.randrange(0xA0, 0x100))
                a.ins(0x76 | ri, r.randrange(256))
            elif c == 7:
                a.ins(0x78 | rn, r.randrange(256))
            else:
                a.ins(r.choice([0x42, 0x52, 0x62]), rdir(r))
                a.ins(r.choice([0x43, 0x53, 0x63]), rdir(r), r.randrange(256))
        elif k < 0.48:
            op = r.choice([0x72, 0x82, 0xA0, 0xB0, 0xA2, 0x92, 0xB2, 0xC2, 0xD2, 0xB3, 0xC3, 0xD3])
            if op in (0xB3, 0xC3, 0xD3):
                a.ins(op)
            else:
                a.ins(op, rbit(r))
        elif k < 0.58:
            op = r.choice([0x03, 0x13, 0x23, 0x33, 0x04, 0x14, 0xC4, 0xD4, 0xE4, 0xF4, 0x84, 0xA4, 0x00, 0xA5] + ([] if ISR[0] else [0xA3]))
            a.ins(op)
        elif k < 0.70:
            # conditional forward branch over one 2-byte instruction
            lbl = a.new()
            c = r.randrange(10)
            if c == 0:
                a.ins(0x40, ('rel', lbl))
            elif c == 1:
                a.ins(0x50, ('rel', lbl))
            elif c == 2:
                a.ins(0x60, ('rel', lbl))
            elif c == 3:
                a.ins(0x70, ('rel', lbl))
            elif c == 4:
                a.ins(r.choice([0x20, 0x30, 0x10]), rbit(r), ('rel', lbl))
            elif c == 5:
                a.ins(0xB4, r.randrange(256), ('rel', lbl))
            elif c == 6:
                a.ins(0xB5, rdir(r), ('rel', lbl))
            elif c == 7:
                a.ins(0xB8 | rn, r.randrange(256), ('rel', lbl))
            elif c == 8:
                a.ins(0x78 | ri, r.randrange(0x20, 0x70))
                a.ins(0xB6 | ri, r.randrange(256), ('rel', lbl))
            elif a.here() < 0x7F0 and r.random() < 0.5:
                a.ins(0x01, ('a11', lbl))
            else:
                a.ins(0x80, ('rel', lbl))
            a.ins(0x74, r.randrange(256))
            a.label(lbl)
        elif k < 0.75:
            # bounded DJNZ loop
            n2 = r.randrange(1, 6)
            if r.random() < 0.5:
                rr = r.choice([2, 3, 4, 5, 6, 7]) if not ISR[0] else r.choice([2, 3])
                a.ins(0x78 | rr, n2)
                top = a.label()
                a.ins(0x04)
                a.ins(0xD8 | rr, ('rel', top))
            else:
                d = r.randrange(0x30, 0x70)
                a.ins(0x75, d, n2)
                top = a.label()
                a.ins(0x24, r.randrange(256))
                a.ins(0xD5, d, ('rel', top))
        elif k < 0.80 and subs:
            s = r.choice(subs)
            if r.random() < 0.5 or a.here() > 0x700:
                a.ins(0x12, ('a16', s))
            else:
                a.ins(0x11, ('a11', s))
        elif k < 0.85:
            if ISR[0]:
                a.ins(0x00)
                continue
            d = rdir(r)
            a.ins(0xC0, d)
            a.ins(0x04)
            a.ins(0xD0, rdir(r))
        elif k < 0.95 and ISR[0]:
            a.ins(0x00)
        elif k < 0.91:
            c = r.randrange(6)
            if c == 0:
                a.ins(0x90, r.randrange(256), r.randrange(256))
                a.ins(0xF0)
                a.ins(0x04)
                a.ins(0xE0)
            elif c == 1:
                a.ins(0x75, 0xA0, r.randrange(256))
                a.ins(0x78 | ri, r.randrange(256))
                a.ins(0xF2 | ri)
                a.ins(0xE2 | ri)
            elif c == 2:
                a.ins(0x90, 0x00, r.randrange(0x40))
                a.ins(0x93)
            elif c == 3:
                a.ins(0x74, r.randrange(8))
                a.ins(0x83)
            elif c == 4:
                a.ins(0x90, r.randrange(256), r.randrange(256))
                a.ins(0xE0)
            else:
                a.ins(0x75, 0xA0, r.randrange(256))
                a.ins(0x78 | ri, r.randrange(256))
                a.ins(0xE2 | ri)
        elif k < 0.95:
            tbl = a.new()
            end = a.new()
            a.ins(0x90, ('a16', tbl))
            a.ins(0x74, 2 * r.randrange(3))
            a.ins(0x73)
            a.label(tbl)
            for _ in range(3):
                a.ins(0x80, ('rel', end))
            a.label(end)
        elif irq:
            c = r.randrange(4)
            if c == 0:
                a.ins(0xC2, 0xAF)       # CLR EA
                a.ins(0x00)
                a.ins(0xD2, 0xAF)       # SETB EA
            elif c == 1:
                a.ins(0x75, 0xB8, r.randrange(0x20))
            elif c == 2:
                a.ins(0x75, 0xA8, 0x80 | r.randrange(0x10))
            else:
                a.ins(0xD0 - 0x10, 0xA8)  # PUSH IE
                a.ins(0xD0, 0xA8)         # POP IE
        else:
            a.ins(0x00)


def gen(seed, kind):
    r = random.Random(seed)
    a = Asm()
    a.ins(0x02, ('a16', 'main'))
    isr_lbls = {}
    if kind == 'irq':
        for v, nm in ((0x03, 'i0'), (0x0B, 't0'), (0x13, 'i1'), (0x1B, 't1')):
            a.org(v)
            a.ins(0x02, ('a16', nm))
    a.org(0x40)
    # data for MOVC
    for _ in range(0x40):
        a.e(r.randrange(256))
    subs = []
    for i in range(3):
        subs.append(a.label('sub%d' % i))
        body(a, r, r.randrange(3, 12), [])
        a.ins(0x22)
    for pg in range(1, 7):
        a.ins(0x02, ('a16', 'main'))
        a.org(pg * 0x100 + 0x80) if a.here() <= pg * 0x100 + 0x80 else None
        subs.append(a.label('psub%d' % pg))
        body(a, r, 2, [])
        a.ins(0x22)
    if kind == 'irq':
        for nm, cnt in (('i0', 0x70), ('t0', 0x71), ('i1', 0x72), ('t1', 0x73)):
            a.label(nm)
            a.ins(0xC0, 0xE0)              # PUSH ACC
            a.ins(0xC0, 0xD0)              # PUSH PSW
            a.ins(0x05, cnt)               # INC cnt
            a.ins(0x75, 0xD0, 0x08)        # register bank 1
            ISR[0] = True
            body(a, r, r.randrange(2, 10), [])
            ISR[0] = False
            if nm == 't0' and r.random() < 0.5:
                a.ins(0x75, 0x8C, r.randrange(0xF0, 0x100))
            a.ins(0xD0, 0xD0)
            a.ins(0xD0, 0xE0)
            a.ins(0x32)
    a.label('main')
    a.ins(0x75, 0x81, 0x74 if kind == 'irq' else 0x6F)
    if kind == 'irq':
        a.ins(0x75, 0x89, r.choice([0x22, 0x21, 0x12, 0x11, 0x02, 0x01]))
        a.ins(0x75, 0x8C, r.randrange(0xC0, 0x100))
        a.ins(0x75, 0x8A, r.randrange(256))
        a.ins(0x75, 0x8D, r.randrange(0xC0, 0x100))
        a.ins(0x75, 0x8B, r.randrange(256))
        a.ins(0x75, 0x88, 0x50 | r.choice([0, 1, 4, 5]))   # TR1 TR0, IT0/IT1
        a.ins(0x75, 0xB8, r.randrange(0x20))
        a.ins(0x75, 0xA8, 0x80 | r.randrange(0x10))
    body(a, r, 400 if kind == 'alu' else 1500, subs, irq=(kind == 'irq'))
    a.ins(0xC2, 0xAF)
    a.ins(0x75, 0x88, 0x00)
    stop = a.label()
    a.ins(0x80, ('rel', stop))
    return a.done()


if __name__ == '__main__':
    seed, out = int(sys.argv[1]), sys.argv[2]
    kind = sys.argv[3] if len(sys.argv) > 3 else 'alu'
    code = gen(seed, kind)
    open(out, 'wb').write(code)
    with open(out + '.hex', 'w') as f:
        f.write('\n'.join('%02X' % v for v in code) + '\n')
