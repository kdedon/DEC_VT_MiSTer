#!/usr/bin/env python3
"""boot0.rom (firmware) and boot1.rom (keyboard ROMs) for the DEC_VT core.

  mkbootrom.py [DIR] [-o OUT] [--kbd-out KOUT] [--partial] [--vt420 F] ...
  mkbootrom.py --check FILE    name the dump in each part of FILE
  mkbootrom.py --list          layout and known dumps
  mkbootrom.py --vt340 F|DIR --vt340-out FILE [--vt340-check DIR]

DIR is searched recursively; dumps are found by md5, not by name. Where
several known dumps fit a part, the first in --list is the default. An
option (--vt420 FILE ...) overrides the search; a dump of the right size
with an unknown md5 is accepted with a warning.

--vt340 takes VT340.rom or a directory holding the six VT340 chip dumps
(e1-e5 of the VT340-A cartridge, E49 character ROM 23-236E6), which are
converted here. --vt340-out writes only that 192 KB image; --vt340-check
compares its CPU images with a.bin, b0.bin and b1.bin from the C model
(ROMDUMP=DIR).

boot0.rom (-o): part n at n * 512 KB, the order of the core's SDRAM model
fields; 3 MB. VT330 runs the VT340 image. boot1.rom (--kbd-out, default
next to -o): LK201 ROM at 0, LK401 ROM at 4 KB; 8 KB.

Anything missing is an error. With --partial a missing part is zero (that
model does not start) and a file is written only if one of its parts is
found.
"""
import argparse
import hashlib
import os
import sys

PART = 0x80000

# key, file (0 boot0.rom, 1 boot1.rom), offset, size, label
PARTS = (
    ('vt420', 0, 0 * PART, 0x20000, 'VT420'),
    ('vt320', 0, 1 * PART, 0x10000, 'VT320'),
    ('vt510', 0, 2 * PART, 0x80000, 'VT510'),
    ('vt520', 0, 3 * PART, 0x80000, 'VT520'),
    ('vt525', 0, 4 * PART, 0x80000, 'VT525'),
    ('vt340', 0, 5 * PART, 0x30000, 'VT340/VT330'),
    ('lk201', 1, 0x0000, 0x1000, 'LK201 keyboard'),
    ('lk401', 1, 0x1000, 0x1000, 'LK401 keyboard'),
)
SIZE = (6 * PART, 0x2000)
SLOT = (PART, 0x1000)   # bytes from one part's offset to the next

# key -> [(md5, description)]; the first is the default
KNOWN = {
    'vt420': [
        ('ff36613f3f4cd4817baf9b33f946a3c7', '23-208E9-00 V1.4'),
        ('24e60a48d6503c05c74631306e5275f2', '23-068E9-00 V1.3'),
        ('08bfd6724d067a6af8b2ab2c45162faa', '2E-C394A-01 B1.4'),
    ],
    'vt320': [('e70cd4ac2a208bcf1b651d29e399a222', '23-054E7')],
    'vt510': [('9befcc17b266f583a1d7857a1318f955', '23-032ED-00')],
    'vt520': [('2bcb9dcfbffbeb4b095a29bf42d9cf9d', '23-010ED-00')],
    'vt525': [('cb7fc866336d1cb8dad544dd74f91ad5', '23-011ED-00')],
    'vt340': [('6e851d83cd184859a64d439dc6a37d88', 'VT340.rom (converted chips)')],
    'lk201': [('50e5f4c076d5832c0c83648604557744', '23-004M2-00')],
    'lk401': [('01f5bf3cf0935957ffb73fe5458f911a', '23-LK401')],
}

# VT340 chips, 32 KB each, in VT340.rom order:
#   0x00000 e1   CPU A code 0000-7FFF
#   0x08000 e2   CPU A code 8000-FFFF
#   0x10000 e3   CPU B code 0000-7FFF
#   0x18000 e4   CPU B code 8000-FFFF, B P3.3 = 1
#   0x20000 e5   CPU B code 8000-FFFF, B P3.3 = 0
#   0x28000 e49  character ROM
CHIP = 0x8000
CHIPS = ('e1', 'e2', 'e3', 'e4', 'e5', 'e49')
CHIP_FILES = ('e1.bin', 'e2.bin', 'e3.bin', 'e4.bin', 'e5.bin', 'vt340e49.bin')
SEEDS = {'e1': 7, 'e2': 8, 'e3': 7, 'e4': 8, 'e5': 9}
# chip -> (bitsavers dump md5, corrected image md5)
CHIP_MD5 = {
    'e1': ('8c1749da98fc47544f604a634cd524a5', '301b84870b1376c0d96457db2e175978'),
    'e2': ('1fa95a59260886bae76114f78358bf4a', '40927963e9ae98c748b8fb74facacac2'),
    'e3': ('40c0ba2113760dd33f7b762eef963bcb', 'ba43db9dc3610929c179965ee490786e'),
    'e4': ('b1b5a85d0ba24090ba046dc8249c2e76', '84b167764d63c7750caa0d524386c477'),
    'e5': ('c2b1a5a54fa0e2e45c1fb45580026258', 'c42d0473da177936933837144ce425bd'),
    'e49': ('27e546be9fc854b0ce0066135ff53faf', None),
}
# (chip, offset, new byte, context address, expected context bytes)
FIXES = (
    # e3 1A59 MOV DPTR,#1B41: register table pointer, dump repeats 12h
    ('e3', 0x1A5B, 0x41, 0x1A5A, b'\x1B\x12\x12'),
    # e4 E22D command 21h parameter count 2, dump repeats 69h
    ('e4', 0x622D, 0x02, 0x622D, b'\x69\x69\xC5'),
)

SIZES = {size for *_, size, _ in PARTS} | {CHIP}


def md5(b):
    return hashlib.md5(b).hexdigest()


def identify(key, data):
    h = md5(data)
    for k_md5, desc in KNOWN[key]:
        if h == k_md5:
            return desc
    return None


def rol8(v):
    return ((v << 1) | (v >> 7)) & 0xFF


def ror8(v):
    return ((v >> 1) | (v << 7)) & 0xFF


def checksum(img, seed):
    x = seed
    for b in img:
        x ^= rol8(b)
    return x


def unskew(f):
    """The bitsavers reader latched each byte one address late, and at the
    end of each 256-byte page the high address had already advanced:
    ROM[k] = file[k+1], except ROM[p*100h+FFh] = file[p*100h]. ROM[00FF] is
    lost; repair() rebuilds it from the firmware's checksum."""
    rom = bytearray(f[1:]) + b'\0'
    for p in range(1, 0x80):
        rom[p * 0x100 + 0xFF] = f[p * 0x100]
    rom[0xFF] = 0
    return rom


def repair(name, data):
    seed = SEEDS[name]
    raw, fixed = CHIP_MD5[name]
    h = md5(data)
    # The raw e5 dump sums to 0 too, so a known dump is always remapped.
    if h == fixed or (h != raw and checksum(data, seed) == 0):
        return bytearray(data)
    rom = unskew(data)
    for cname, off, val, at, ctx in FIXES:
        if cname != name:
            continue
        here = bytes(rom[at:at + len(ctx)])
        if here == ctx:
            rom[off] = val
        else:
            print('%s: %04X context %s, fix not applied' % (name, off, here.hex()))
    rom[0xFF] = ror8(checksum(rom, seed))
    return rom


def vt340_image(chips):
    """chips: name -> data (32 KB each)."""
    roms = {n: repair(n, chips[n]) for n in CHIPS[:5]}
    bad = [n for n in CHIPS[:5] if checksum(roms[n], SEEDS[n]) != 0]
    if bad:
        sys.exit('VT340 chips: checksum not 0: %s' % ' '.join(bad))
    return b''.join(bytes(roms[n]) for n in CHIPS[:5]) + chips['e49']


def walk(top):
    """md5 -> first path under top, for files of a plausible size."""
    found, seen = {}, set()
    for root, dirs, files in os.walk(top, followlinks=True):
        real = os.path.realpath(root)
        if real in seen:
            dirs[:] = []
            continue
        seen.add(real)
        dirs.sort()
        for f in sorted(files):
            p = os.path.join(root, f)
            try:
                if os.path.getsize(p) not in SIZES:
                    continue
                with open(p, 'rb') as fh:
                    found.setdefault(md5(fh.read()), p)
            except OSError:
                pass
    return found


def chip_of(h):
    for n, hs in CHIP_MD5.items():
        if h in hs:
            return n
    return None


def find_chips(found):
    """name -> path for the VT340 chips in a walk result."""
    chips = {}
    for h, p in found.items():
        n = chip_of(h)
        if n and n not in chips:
            chips[n] = p
    return chips


def read(path, size, label):
    with open(path, 'rb') as f:
        data = f.read()
    if len(data) != size:
        sys.exit('%s: %d bytes, expected %d for %s' % (path, len(data), size, label))
    return data


def vt340_dir(d):
    """VT340 image from a directory: chips by md5, else by file name."""
    chips = find_chips(walk(d))
    low = {f.lower(): f for f in os.listdir(d)}
    data, notes = {}, []
    for n, fn in zip(CHIPS, CHIP_FILES):
        if n not in chips:
            if fn not in low:
                sys.exit('%s: no VT340 chip %s (%d bytes, md5 %s)' % (d, n, CHIP, CHIP_MD5[n][0]))
            chips[n] = os.path.join(d, low[fn])
            notes.append('warning: %s: unknown dump for chip %s' % (chips[n], n))
        data[n] = read(chips[n], CHIP, 'VT340 chip ' + n)
    for s in notes:
        print(s)
    return vt340_image(data)


def load_override(key, path, size, label):
    """(data, description) for an explicit option."""
    if key == 'vt340' and os.path.isdir(path):
        data = vt340_dir(path)
    else:
        data = read(path, size, label)
    desc = identify(key, data)
    if desc is None:
        print('warning: %s: unknown dump for %s, md5 %s' % (path, label, md5(data)))
        desc = 'unknown dump'
    return data, desc


def missing(key, size, label):
    lines = ['missing %s:' % label]
    for i, (h, desc) in enumerate(KNOWN[key]):
        lines.append('  %s%s, %d bytes, md5 %s' % ('or ' if i else '', desc, size, h))
    if key == 'vt340':
        lines.append('  or the six chips (%d bytes each):' % CHIP)
        for n in CHIPS:
            raw, fixed = CHIP_MD5[n]
            lines.append('    %-3s md5 %s%s' % (n, raw, ' (corrected: %s)' % fixed if fixed else ''))
    return '\n'.join(lines)


def build(a):
    found = walk(a.dir) if a.dir else {}
    parts, problems = {}, []
    for key, fi, off, size, label in PARTS:
        over = getattr(a, key)
        if over:
            data, desc = load_override(key, over, size, label)
            parts[key] = data
            print('%-15s %s  %s' % (label, desc, over))
            continue
        hits = [(desc, found[h]) for h, desc in KNOWN[key] if h in found]
        if hits:
            desc, path = hits[0]
            parts[key] = read(path, size, label)
            print('%-15s %s  %s' % (label, desc, path))
            if len(hits) > 1:
                print('%-15s default; --%s FILE picks one of:' % ('', key))
                for h in hits[1:]:
                    print('%-15s   %s  %s' % ('', *h))
            continue
        if key == 'vt340':
            chips = find_chips(found)
            if len(chips) == len(CHIPS):
                parts[key] = vt340_image({n: read(chips[n], CHIP, 'VT340 chip ' + n) for n in CHIPS})
                dirs = {os.path.dirname(p) for p in chips.values()}
                src = dirs.pop() if len(dirs) == 1 else ' '.join(chips[n] for n in CHIPS)
                print('%-15s %s  %s' % (label, 'converted from the chips', src))
                continue
        problems.append(missing(key, size, label))
    for p in problems:
        print(p, file=sys.stderr)
    if problems and not a.partial:
        sys.exit('nothing written (--partial writes the parts found)')
    outs = (a.out, a.kbd_out or os.path.join(os.path.dirname(a.out), 'boot1.rom'))
    for fi, out in enumerate(outs):
        if not any(key in parts for key, f, *_ in PARTS if f == fi):
            continue
        img = bytearray(SIZE[fi])
        for key, f, off, size, label in PARTS:
            if f == fi and key in parts:
                img[off:off + size] = parts[key]
        with open(out, 'wb') as f:
            f.write(img)
        print('wrote %s (%d bytes)' % (out, SIZE[fi]))


def vt340_out(a):
    if not a.vt340:
        sys.exit('--vt340-out needs --vt340')
    if os.path.isdir(a.vt340):
        img = vt340_dir(a.vt340)
    else:
        img = read(a.vt340, 6 * CHIP, 'VT340')
    with open(a.vt340_out, 'wb') as f:
        f.write(img)
    print('wrote %s, md5 %s' % (a.vt340_out, md5(img)))
    if not a.vt340_check:
        return 0
    ok = True
    c = [img[i * CHIP:(i + 1) * CHIP] for i in range(5)]
    for fn, ref in (('a.bin', c[0] + c[1]), ('b0.bin', c[2] + c[3]), ('b1.bin', c[2] + c[4])):
        with open(os.path.join(a.vt340_check, fn), 'rb') as f:
            dump = f.read()
        diff = [i for i in range(max(len(dump), len(ref)))
                if i >= len(dump) or i >= len(ref) or dump[i] != ref[i]]
        print('%s: %s' % (fn, 'identical' if not diff else
                          '%d bytes differ, first %04X' % (len(diff), diff[0])))
        ok = ok and not diff
    return 0 if ok else 1


def check(path):
    with open(path, 'rb') as f:
        img = f.read()
    fi = 1 if len(img) <= SIZE[1] else 0
    if len(img) > SIZE[fi]:
        sys.exit('%s: %d bytes, more than %d' % (path, len(img), SIZE[fi]))
    img = img.ljust(SIZE[fi], b'\0')
    known = 0
    for key, f, off, size, label in PARTS:
        if f != fi:
            continue
        part = img[off:off + size]
        tail = img[off + size:off + SLOT[fi]]
        if not any(part):
            s = 'empty'
        else:
            desc = identify(key, part)
            known += desc is not None
            s = desc or 'unknown, md5 ' + md5(part)
        if any(tail):
            s += ' (data after the part)'
        print('%-15s %s' % (label, s))
    return 0 if known else 1


def listing():
    print('file       offset    bytes   part            known dumps (first = default)')
    for key, f, off, size, label in PARTS:
        for i, (h, desc) in enumerate(KNOWN[key]):
            head = 'boot%d.rom  %06X  %7d   %-15s' % (f, off, size, label) if i == 0 else ' ' * 44
            print('%s %s  %s' % (head, h, desc))
        if key == 'vt340':
            for n in CHIPS:
                raw, fixed = CHIP_MD5[n]
                print(' ' * 44, '%s  chip %s, %d bytes' % (raw, n, CHIP))
                if fixed:
                    print(' ' * 44, '%s  chip %s, corrected' % (fixed, n))


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0],
                                 formatter_class=argparse.RawDescriptionHelpFormatter,
                                 epilog=__doc__.split('\n', 2)[2])
    ap.add_argument('dir', nargs='?', help='folder tree searched for dumps')
    ap.add_argument('-o', '--out', default='boot0.rom', help='firmware image')
    ap.add_argument('--kbd-out', metavar='FILE', help='keyboard ROM image (default boot1.rom next to --out)')
    ap.add_argument('--partial', action='store_true', help='leave missing parts empty')
    for key, *_ in PARTS:
        ap.add_argument('--' + key, metavar='F|DIR' if key == 'vt340' else 'FILE')
    ap.add_argument('--vt340-out', metavar='FILE', help='write only the VT340 image')
    ap.add_argument('--vt340-check', metavar='DIR', help='compare with the C model ROMDUMP files')
    ap.add_argument('--check', metavar='FILE', help='name the dump in each part')
    ap.add_argument('--list', action='store_true', help='layout and known dumps')
    a = ap.parse_args()
    if a.list:
        listing()
    elif a.check:
        sys.exit(check(a.check))
    elif a.vt340_out:
        sys.exit(vt340_out(a))
    else:
        build(a)


if __name__ == '__main__':
    main()
