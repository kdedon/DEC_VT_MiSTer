"""Differential test: random programs on the RTL bench vs iss51.py.

  run_diff.py <rtl_binary> <workdir> <first_seed> <count> [alu|irq]
"""
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen      # noqa: E402
import iss51    # noqa: E402


def pins(seed, kind):
    if kind != 'irq':
        return {}
    import random
    r = random.Random(seed * 7 + 1)
    p = {}
    if r.random() < 0.6:
        p['int0at'] = r.randrange(50, 3000)
        p['int0len'] = r.choice([1, 2, 3, 8, 40])
    if r.random() < 0.3:
        p['t0sq'] = r.randrange(2, 9)
    return p


def main():
    rtl, work, first, count = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
    kind = sys.argv[5] if len(sys.argv) > 5 else 'alu'
    os.makedirs(work, exist_ok=True)
    fails = 0
    for seed in range(first, first + count):
        b = os.path.join(work, 'p%d.bin' % seed)
        code = gen.gen(seed, kind)
        open(b, 'wb').write(code)
        open(b + '.hex', 'w').write('\n'.join('%02X' % v for v in code) + '\n')
        pp = pins(seed, kind)

        def hook(cpu, pp=pp):
            p3 = 0xFF
            if 't0sq' in pp and (cpu.mc // pp['t0sq']) % 2 == 1:
                p3 &= ~0x10
            if 'int0at' in pp and pp['int0at'] <= cpu.mc < pp['int0at'] + pp['int0len']:
                p3 &= ~0x04
            cpu.pin[iss51.P3] = p3
        maxmc = 400000
        cpu = iss51.run(bytearray(code), maxmc, pin_hook=hook)
        exp = cpu.out + ['R ' + ''.join('%02X' % v for v in cpu.iram)]
        tr = os.path.join(work, 't%d.txt' % seed)
        args = [rtl, '+code=' + b + '.hex', '+trace=' + tr, '+maxmc=%d' % maxmc]
        args += ['+%s=%d' % kv for kv in pp.items()]
        subprocess.run(args, check=True, stdout=subprocess.DEVNULL)
        got = open(tr).read().split('\n')
        got = [g.upper() for g in got if g]
        bad = None
        for i in range(max(len(exp), len(got))):
            e = exp[i] if i < len(exp) else '<end>'
            g = got[i] if i < len(got) else '<end>'
            if e != g:
                bad = (i, e, g)
                break
        nv = sum(1 for l in exp if l[0] == 'V')
        if bad:
            fails += 1
            print('seed %d FAIL at line %d (%s)\n  iss %s\n  rtl %s' % (seed, bad[0], pp, bad[1], bad[2]))
            for l in exp[max(0, bad[0] - 4):bad[0]]:
                print('  ctx', l)
        else:
            print('seed %d ok: %d lines, %d vectors, %d MC %s' % (seed, len(exp), nv, cpu.mc, pp))
    print('PASS' if fails == 0 else 'FAIL %d' % fails)
    sys.exit(1 if fails else 0)


if __name__ == '__main__':
    main()
