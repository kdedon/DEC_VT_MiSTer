#!/usr/bin/env python3
"""NVR images for the DEC_VT core (mounted on S0).

  mknvr.py [--force] [DIR]                             every model's default
  mknvr.py --model vt320 [--speed BAUD] [OUT]
  mknvr.py --model vt420 [--speed BAUD] [OUT]
  mknvr.py --model vt510 [OUT]
  mknvr.py --model vt520|vt525 [OUT]                   erased EEPROM
  mknvr.py --model vt520|vt525 --base IN [--ports S1 S2 S3 S4] [OUT]
  mknvr.py --model vt340|vt330 [--mono] [OUT]
  mknvr.py --model vt340|vt330 --base IN [--mono] [--keep-map] [OUT]
  mknvr.py --check FILE [--model M]

Without --model it writes VT320.nvr ... VT525.nvr into DIR (default .),
skipping files that exist unless --force. OUT defaults to MODEL.nvr.
--check verifies the checksummed blocks; without --model it uses FILE's
tag, else tries every model of FILE's size. The details of each layout
are in the per-model sections below.

Each file ends in a 512-byte tag sector: "DECVTNVR", the core's model code
(0 VT420, 1 VT320, 2 VT510, 3 VT520, 4 VT525, 5 VT340/VT330), the model
name. The core loads and saves a tagged file only for that model. --raw
omits the tag (bench images; the core takes an untagged file as made for
the model running when it is mounted).

VT320 (512 bytes). Bytes 0-127 are the ER5911 EEPROM; the rest is 0xFF.
The V1.1 firmware keeps its settings (RAM 1F00-1F3E) twice, in EEPROM
0x00-0x3F and 0x40-0x7F; each block ends in a checksum byte chosen so that
1 + sum(block) == 0 mod 256. At power-up it loads the first good block and
reports "VT320 NVR Error - 1" if neither is good. The setting bytes are the
firmware's defaults: RAM 1F00-1F3E after a power-up from an erased EEPROM.
--speed sets Comm1's speed, receive = transmit: settings byte 7 (RAM 1F07,
copied to IRAM 31h by 0:3E33) = 0xA0 + index into the 2681 CSR table at
0:41D0 (75 ... 19200; ACR[7] = 1); 0:4149 programs channel A from 31h
through 0:41AC (high nibble A = same).

VT420 (512 bytes). Bytes 0-127 are the ER5911 EEPROM; the rest is 0xFF.
The firmware (V1.4 and V1.3) checks three blocks at every start and
reports "VT420 NVR Error - 1" if any fails; each ends in a checksum byte
chosen so that 2 + sum(block) == 0 mod 256. 0x71-0x7F are unused (0xFF).
The setting bytes were saved by V1.3's Set-Up from an erased NVR (Global
Set-Up: On Line, S1=Comm1,S2=Comm2; Save in both sessions). V1.4 saves
the same except byte 0x0A (88h; 00 here, which V1.4 accepts). --speed
sets Comm1's transmit speed, receive = transmit: byte 0x05 = 0x80 + index
into the 2681 CSR table at 0:CD68 (300 ... 19200, then the C/T for
38400). The power-up copy (0:1B95) puts EEPROM byte n at RAM 0180+n;
0:CCA6 programs channel A from 0185 (low nibble transmit, high nibble
receive, 8 = same) through 0:CD44 (V1.4 addresses).

VT510 (24C16, 2048 bytes). The 23-032ED-00 firmware keeps 0x000-0x3FF
mirrored at XRAM 6A00-6DFF (0:E423) and never addresses 0x400-0x7FF (0xFF).
Each block ends in a checksum byte: seed + sum(block, checksum) == 0 mod
256 (read 0:E315, write 0:E377):

  0x000-0x07B  cs 0x07C  seed 4   (0:DF5A)
  0x07D-0x0A1  cs 0x0A2  seed 5   (0:DF68)
  0x0A3-0x0A6  cs 0x0A7  seed 6   (0:E07F)
  0x0A8-0x3FB  cs 0x3FC  seed 6   (0:E05D)
  0x3FD-0x3FE  no checksum         (0:DFE8)
  0x000-0x3FE  cs 0x3FF  seed 1   (whole image, 0:DFE2 / 0:E00F)

An erased NVR fails the whole-image check and Save settings checks before
it writes, so the firmware cannot build an image from an erased part. The
bytes are XRAM 6A00-6DFF after Set-Up "Restore factory defaults" from the
erased state; Save settings after a boot from this image writes nothing.
One field differs: 0x05D-0x07B, a 30-character power-up message (length
0x05D, text 0x05E; 0:F0F2) that Restore factory defaults leaves FF (255
FFh glyphs); here it is empty, as the clear at 0:CD09 writes it.

VT520/VT525 (24C16, 2048 bytes). 23-010ED-00 and 23-011ED-00 share the
layout; checksums as VT510 (descriptors 0:8DEA-0:8E88, 0:8DBD, 0:8DD5).
From an erased part (bit 7 of 0x1FE set, 0:AB25, 0:8F5E) power-up takes
the defaults with "Selftest OK"; otherwise a bad checksum (0:8B96) gives
"NVR Error - 1". Set-Up > Session > Save settings for all writes every
block; from an erased part the result is the factory image. --base copies
IN with Port Select changed: header bytes 0x015-0x018, one per session,
off, comm1, comm2 or comm3 (default comm1 x4, i.e. TD/SMP).

VT340/VT330 (2804, 512 bytes). Each block ends in a checksum byte chosen
so that 1 + sum(block) == 0 mod 256; the firmware reports "VT340 NVR Error
- 1" if any fails. From an erased part it cannot save a valid image in one
go; the setting bytes come from this Set-Up sequence: Recall Factory
Default, Global Dual Terminal = enabled, Save Current Settings, Enable
Sessions, F4, Save, Save User-Defined Keys, Save Color Map, Global Dual
Terminal = disabled, Save. The result is the factory settings in both
sessions. The VT330 firmware never reads or writes the colour map block
and has no Color Map field; its own save leaves the block erased, here it
holds the VT340's so one image serves both. --mono clears Global Set-Up
"Color Map" (byte 05Ah bit 4; clear = monochrome, the firmware then loads
a grey map). --base IN starts from IN instead, with Color Map = color
(unless --mono) and the factory colour map (16 entries of 4-bit R, G, B,
high nibble first, 06Eh-085h) unless --keep-map.
"""
import argparse
import os
import sys

# ---- VT320

V320_SETTINGS = bytes([
    0x00, 0x4A, 0x87, 0x3C, 0x85, 0x02, 0x00, 0xA8, 0x54, 0x57, 0x00, 0x00, 0x00,
]) + bytes([0x01] * 16) + bytes(63 - 13 - 16)
V320_SPEEDS = (75, 110, 150, 300, 600, 1200, 2400, 4800, 9600, 19200)


def vt320(speed):
    st = bytearray(V320_SETTINGS)
    st[7] = 0xA0 | V320_SPEEDS.index(speed)
    blk = bytes(st) + bytes([(-(1 + sum(st))) & 0xFF])
    return (blk * 2).ljust(512, b'\xff')


def check320(img):
    ok = len(img) == 512
    if not ok:
        print('%d bytes, expected 512' % len(img))
    for base in (0x00, 0x40):
        s = (1 + sum(img[base:base + 64])) & 0xFF
        print('block %02X: sum %02X %s' % (base, s, 'ok' if s == 0 else 'BAD'))
        ok &= s == 0
    return ok


# ---- VT420

V420_BLOCKS = (('common', 0x00, 0x31), ('session 1', 0x31, 0x51), ('session 2', 0x51, 0x71))
V420_COMMON = bytes([
    0x65,                    # 0x00
    0x46,                    # 0x01  bit 1 set by the Global Set-Up changes
                             #       (0x44 after a plain Default + Save)
    0x88, 0x1E, 0x1E, 0x85,  # 0x02-0x05
    0x54, 0x88, 0x85, 0x54,  # 0x06-0x09
    0x00, 0x00, 0x04, 0x50,  # 0x0A-0x0D
]) + bytes(0x2F - 0x0D)      # 0x0E-0x2F  zero
V420_SESSION = bytes([
    0x00,                    # +0x00
    0xC0,                    # +0x01  bit 4 = Light Screen (0xD0)
    0x25, 0x00, 0x24, 0x01,  # +0x02-0x05
    0x00, 0x00, 0x00, 0x02,  # +0x06-0x09
    0x98,                    # +0x0A
    0x00, 0x00, 0x00, 0x00,  # +0x0B-0x0E
]) + bytes([0x01] * 16)      # +0x0F-0x1E
V420_SPEEDS = (300, 600, 1200, 2400, 4800, 9600, 19200, 38400)


def sum420(data):
    return (2 + sum(data)) & 0xFF


def vt420(speed):
    def blk(d):
        return d + bytes([-sum420(d) & 0xFF])
    common = bytearray(V420_COMMON)
    common[0x05] = 0x80 | V420_SPEEDS.index(speed)
    return (blk(bytes(common)) + blk(V420_SESSION) * 2).ljust(512, b'\xff')


def check420(img):
    ok = len(img) == 512
    if not ok:
        print(f'{len(img)} bytes, expected 512')
    for name, start, end in V420_BLOCKS:
        s = sum420(img[start:end])
        if len(img) >= end and s == 0:
            print(f'{name:9} 0x{start:02X}-0x{end - 1:02X}: ok')
        else:
            erased = all(b == 0xFF for b in img[start:end])
            print(f'{name:9} 0x{start:02X}-0x{end - 1:02X}: FAIL (sum 0x{s:02X}{", erased" if erased else ""})')
            ok = False
    return ok


# ---- VT510

V510_BLOCKS = ((0x000, 0x07C, 4), (0x07D, 0x0A2, 5), (0x0A3, 0x0A7, 6), (0x0A8, 0x3FC, 6))
V510_WHOLE = (0x3FF, 1)
V510_DATA = {
    0x000: bytes.fromhex('015508054c000006801e1e01000000007f'),
    0x014: b'\x00',
    0x033: b'\x00',
    0x048: b'\x00',
    0x05D: bytes(31),
    0x07D: bytes.fromhex('1c0080a80440020e0e001200200010764002'),
    0x091: b'\x00' + b'\x01' * 15 + b'\x81',
    0x0A8: bytes.fromhex('db6a') + bytes(0x20) + bytes.fromhex('54') + b'\x55' * 16,
    0x3FD: b'\x00',
}


def vt510():
    img = bytearray(b'\xff' * 2048)
    for a, b in V510_DATA.items():
        img[a:a + len(b)] = b
    for start, cs, seed in V510_BLOCKS:
        img[cs] = -(seed + sum(img[start:cs])) & 0xFF
    img[V510_WHOLE[0]] = -(V510_WHOLE[1] + sum(img[:V510_WHOLE[0]])) & 0xFF
    return bytes(img)


def check510(img):
    ok = len(img) == 2048
    if not ok:
        print(f'{len(img)} bytes, expected 2048')
    for start, cs, seed in V510_BLOCKS + ((0, V510_WHOLE[0], V510_WHOLE[1]),):
        s = (seed + sum(img[start:cs + 1])) & 0xFF
        print(f'0x{start:03X}-0x{cs:03X}: {"ok" if s == 0 else f"FAIL (sum 0x{s:02X})"}')
        ok = ok and s == 0
    return ok


# ---- VT520 / VT525

PORTS = {'off': 0, 'comm1': 1, 'comm2': 2, 'comm3': 3}
# (name, start, length, seed); the checksum byte follows the block.
# 0x085-0x089 (0:8E14) is neither loaded at power-up nor saved: left 0xFF.
V520_BLOCKS = [('header', 0x000, 0x19, 2), ('global 3A', 0x03A, 0x2A, 1), ('global 65', 0x065, 0x1F, 1)]
for _s, _b in enumerate((0x08A, 0x102, 0x17A, 0x1F2), 1):
    V520_BLOCKS += [('session %d a' % _s, _b, 0x24, 2), ('session %d b' % _s, _b + 0x46, 0x11, 1),
                    ('session %d c' % _s, _b + 0x58, 0x1F, 1),
                    ('session %d d' % _s, 0x282 + 0x20 * (_s - 1), 0x1F, 2)]
V520_BLOCKS += [('font %d' % (_f + 1), _a, 0x07, 1) for _f, _a in enumerate((0x26A, 0x272, 0x27A))]
V520_BLOCKS += [('session ext', 0x400, 0x33, 1), ('UDK', 0x434, 0x3CB, 1)]


def vt520(base, sel):
    if base is None:
        return b'\xff' * 2048
    img = bytearray(base)
    if len(img) != 2048:
        sys.exit('base: not a 2 KB image')
    if (2 + sum(img[0:0x1A])) & 0xFF:
        sys.exit('base: header checksum bad')
    for i, s in enumerate(sel):
        img[0x15 + i] = PORTS[s]
    img[0x19] = -(2 + sum(img[0:0x19])) & 0xFF
    print('S1-S4: %s' % ' '.join(sel))
    return bytes(img)


def check520(img):
    ok = len(img) == 2048
    if not ok:
        print('%d bytes, expected 2048' % len(img))
        img = img[:2048].ljust(2048, b'\xff')
    for name, a, n, seed in V520_BLOCKS:
        s = (seed + sum(img[a:a + n + 1])) & 0xFF
        erased = all(b == 0xFF for b in img[a:a + n + 1])
        print('%-12s 0x%03X-0x%03X: %s' % (name, a, a + n, 'ok' if s == 0 else
                                            'FAIL (sum 0x%02X%s)' % (s, ', erased' if erased else '')))
        ok = ok and s == 0
    return ok


# ---- VT340 / VT330

V340_BLOCKS = (('session 1', 0x000, 0x05A), ('global', 0x05A, 0x06E), ('colour map', 0x06E, 0x087),
               ('session 2', 0x087, 0x0E1), ('answerback/keys', 0x0E1, 0x200))
# Factory map as the firmware's self-test writes it (R, G, B).
FACTORY = ((0, 0, 0), (3, 3, 12), (12, 2, 2), (3, 12, 3), (12, 3, 12), (3, 12, 12), (12, 12, 3),
           (7, 7, 7), (4, 4, 4), (5, 5, 9), (9, 4, 4), (5, 9, 5), (9, 5, 9), (5, 9, 9), (9, 9, 5),
           (12, 12, 12))
V340_SESSION = bytes([
    0x00, 0x17, 0x90, 0x20,  # +0x00-0x03
    0x98, 0x87, 0x00, 0x80,  # +0x04-0x07
    0x13,                    # +0x08
]) + bytes(9) + bytes([      # +0x09-0x11  zero
    0xB0,                    # +0x12  session 2: 0xB2
    0xD8, 0x01, 0x0D,        # +0x13-0x15
]) + bytes(0x14) + bytes([0x01] * 16) + bytes(0x1F)  # +0x16-0x29 zero, +0x2A-0x39, +0x3A-0x58 zero
V340_GLOBAL = bytes([
    0x30,                    # 0x5A  bit 4 = Color Map color
    0x04,                    # 0x5B  bit 2 = Dual Terminal disabled
    0xA8, 0x19, 0x25, 0x00,  # 0x5C-0x5F
    0xA8, 0x19, 0x25, 0x00,  # 0x60-0x63
    0x00, 0x00, 0x57, 0x00,  # 0x64-0x67
    0x00, 0x00, 0x00, 0x02,  # 0x68-0x6B
    0x80,                    # 0x6C
])
V340_KEYS = {0x0FF: 0xFF}    # the rest of 0x0E1-0x1FE is zero


def fix340(img):
    for _, s, e in V340_BLOCKS:
        img[e - 1] = (-(1 + sum(img[s:e - 1]))) & 0xFF


def bad340(img):
    return [n for n, s, e in V340_BLOCKS if (1 + sum(img[s:e])) & 0xFF]


def map340():
    n = [v for rgb in FACTORY for v in rgb]
    return bytes((n[i] << 4) | n[i + 1] for i in range(0, 48, 2))


def vt340(base, mono, keep):
    if base is None:
        img = bytearray(512)
        img[0x000:0x059] = V340_SESSION
        img[0x05A:0x06D] = V340_GLOBAL
        img[0x06E:0x086] = map340()
        img[0x087:0x0E0] = V340_SESSION
        img[0x087 + 0x12] = 0xB2
        for a, v in V340_KEYS.items():
            img[a] = v
        if mono:
            img[0x05A] &= ~0x10
        fix340(img)
        return bytes(img)
    img = bytearray(base)
    if len(img) != 512 or bad340(img):
        sys.exit('base: not a valid VT340 NVR image')
    img[0x05A] = img[0x05A] & ~0x10 if mono else img[0x05A] | 0x10
    if not keep:
        img[0x06E:0x086] = map340()
    fix340(img)
    return bytes(img)


def check340(img):
    bad = bad340(img) if len(img) == 512 else ['size']
    print('bad: ' + ', '.join(bad) if bad else 'ok')
    return not bad


# ---- tag

MAGIC = b'DECVTNVR'
CODES = {'vt420': 0, 'vt320': 1, 'vt510': 2, 'vt520': 3, 'vt525': 4, 'vt340': 5, 'vt330': 5}


def tag(m):
    return (MAGIC + bytes([CODES[m]]) + m.upper().encode()).ljust(512, b'\0')


def untag(img):
    """(image, model code or None)"""
    if len(img) in (1024, 2560) and img[-512:-504] == MAGIC:
        return img[:-512], img[-504]
    return img, None


CHECKS = {'vt320': check320, 'vt330': check340, 'vt340': check340, 'vt420': check420,
          'vt510': check510, 'vt520': check520, 'vt525': check520}
SIZES = {'vt320': 512, 'vt330': 512, 'vt340': 512, 'vt420': 512, 'vt510': 2048, 'vt520': 2048, 'vt525': 2048}


def check(path, model):
    img, code = untag(open(path, 'rb').read())
    if code is not None:
        names = [m for m in CHECKS if CODES[m] == code and m != 'vt330']
        print('tag: %s' % (names[0].upper() if names else 'unknown code %d' % code))
        if model and CODES[model] != code:
            print('tag does not match %s' % model)
            return False
        model = model or (names[0] if names else None)
        if not model:
            return False
    if model:
        return CHECKS[model](img)
    models = [m for m in CHECKS if SIZES[m] == len(img) and m not in ('vt330', 'vt525')]
    if not models:
        print('%s: %d bytes, no model uses that size' % (path, len(img)))
        return False
    ok = False
    for m in models:
        print('--- %s' % m)
        ok |= CHECKS[m](img)
    return ok


def build(m, a, base):
    if m in ('vt320', 'vt420'):
        speeds = V320_SPEEDS if m == 'vt320' else V420_SPEEDS
        speed = a.speed or 9600
        if speed not in speeds:
            sys.exit('%s speeds: %s' % (m, ' '.join(map(str, speeds))))
        return vt320(speed) if m == 'vt320' else vt420(speed)
    if m == 'vt510':
        return vt510()
    if m in ('vt520', 'vt525'):
        return vt520(base, a.ports or ['comm1'] * 4)
    return vt340(base, a.mono, a.keep_map)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0],
                                 formatter_class=argparse.RawDescriptionHelpFormatter,
                                 epilog=__doc__.split('\n', 2)[2])
    ap.add_argument('out', nargs='?', metavar='OUT|DIR')
    ap.add_argument('--model', choices=sorted(CHECKS))
    ap.add_argument('--check', metavar='FILE', help='verify the checksummed blocks')
    ap.add_argument('--speed', type=int, help='Comm1 speed (vt320, vt420)')
    ap.add_argument('--base', metavar='IN', help='image to start from (vt340, vt330, vt520, vt525)')
    ap.add_argument('--ports', nargs=4, choices=sorted(PORTS), metavar='S',
                    help='Port Select for sessions 1-4 (vt520, vt525 with --base)')
    ap.add_argument('--mono', action='store_true', help='Color Map = monochrome (vt340, vt330)')
    ap.add_argument('--keep-map', action='store_true', help="keep the base image's colour map (vt340, vt330)")
    ap.add_argument('--raw', action='store_true', help='no tag sector')
    ap.add_argument('--force', action='store_true', help='overwrite existing files (no --model)')
    a = ap.parse_args()
    if a.check:
        return 0 if check(a.check, a.model) else 1
    m = a.model
    if not m:
        for opt in ('speed', 'base', 'ports', 'mono', 'keep_map'):
            if getattr(a, opt):
                ap.error('--%s needs --model' % opt.replace('_', '-'))
        d = a.out or '.'
        if not os.path.isdir(d):
            ap.error('%s: not a directory' % d)
        for m in ('vt320', 'vt330', 'vt340', 'vt420', 'vt510', 'vt520', 'vt525'):
            out = os.path.join(d, m.upper() + '.nvr')
            if os.path.exists(out) and not a.force:
                print('skipped', out, '(exists)')
                continue
            with open(out, 'wb') as f:
                f.write(build(m, a, None) + (b'' if a.raw else tag(m)))
            print('wrote', out)
        return 0
    if a.force:
        ap.error('--force applies without --model only')
    allowed = {'vt320': {'speed'}, 'vt420': {'speed'}, 'vt510': set(), 'vt520': {'base', 'ports'},
               'vt525': {'base', 'ports'}, 'vt340': {'base', 'mono', 'keep_map'},
               'vt330': {'base', 'mono', 'keep_map'}}[m]
    for opt in ('speed', 'base', 'ports', 'mono', 'keep_map'):
        if getattr(a, opt) and opt not in allowed:
            ap.error('--%s does not apply to %s' % (opt.replace('_', '-'), m))
    if a.ports and not a.base:
        ap.error('--ports needs --base')
    if a.keep_map and not a.base:
        ap.error('--keep-map needs --base')
    base = untag(open(a.base, 'rb').read())[0] if a.base else None
    img = build(m, a, base)
    out = a.out or m.upper() + '.nvr'
    with open(out, 'wb') as f:
        f.write(img + (b'' if a.raw else tag(m)))
    print('wrote', out)
    return 0


if __name__ == '__main__':
    sys.exit(main())
