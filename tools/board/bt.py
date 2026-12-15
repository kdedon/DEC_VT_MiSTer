#!/usr/bin/env python3
"""Host helpers for scripts/board-release.sh.

  bt.py cfg MODEL [--comm2] [--comm3] OUT    OSD status (DEC_VT_v2.CFG, as Main loads it)
  bt.py mgl RBF NVRPATH OUT                  launcher: rbf, NVR on S0 (no setname: DEC_VT's config)
  bt.py ref FRAME OUT.png                    bench frame in the board's colours
  bt.py cmp SHOT.png REF [DIFF.png]          pixel compare; exit 1 if any differ
  bt.py ppm SHOT.png OUT.ppm                 screenshot as PPM (dldchk.py)
  bt.py same A.png B.png                     exit 0 if the two shots are equal
  bt.py refs W DIR                           the regress run W's last frames as DIR/<check>.png
  bt.py da STREAM ANSWERS                    one DA answer per DA request
  bt.py play [opts] --bridge CMD -- PROG ...  run PROG on a pty joined to the terminal
  bt.py soko LEVELDIR OUT                    play script solving every level
  bt.py dsr REC EXPECTED                     dsr_multiple's reports against EXPECTED
  bt.py modes GOT EXPECTED                   checkmode tables, row by row

Bench frames: tb/core PPM (background, normal, bold in its own palette),
tb/vt520 PGM (levels 0, 85, 170, 255) and the VT525's PPM (RAMDAC colour).
The board shows the same rasters through crt_tint with every effect off
(Border Off, Phosphor Amber): level n to knot n.  PNG references are
board screenshots, used as they are.
"""
import os
import re
import sys

from PIL import Image

# crt_tint amber knots: levels 0, 85, 170, 255
AMBER = [(0x0A, 0x0A, 0x0A), (0x5A, 0x3F, 0x07), (0xAA, 0x75, 0x04), (0xFF, 0xB3, 0x0B)]
# tb/core's frame palette: background, normal (pix 1), bold (pix 2)
CORE = {(10, 10, 10): AMBER[0], (207, 159, 64): AMBER[2], (249, 218, 76): AMBER[3]}

MODELS = {'vt320': 0, 'vt330': 1, 'vt340': 2, 'vt420': 3, 'vt510': 4, 'vt520': 5, 'vt525': 6}


def setbits(st, hi, lo, v):
    for i in range(hi - lo + 1):
        b = lo + i
        st[b // 8] = (st[b // 8] & ~(1 << (b % 8))) | (((v >> i) & 1) << (b % 8))


def cmd_cfg(a):
    model, out = a[0], a[-1]
    st = bytearray(16)
    setbits(st, 21, 19, MODELS[model])
    setbits(st, 15, 13, 2)                       # Comm1: Network (vt-netd)
    setbits(st, 18, 16, 3 if '--comm2' in a else 0)
    setbits(st, 24, 22, 3 if '--comm3' in a else 0)
    setbits(st, 51, 51, 1)                       # Network lines: Raw (pty)
    setbits(st, 57, 56, 1)                       # Border: Off (the text area)
    # all else 0: Amber, every CRT effect off, LED overlay off, LK201
    open(out, 'wb').write(bytes(st))


def cmd_mgl(a):
    rbf, nvr, out = a
    open(out, 'w').write(
        '<mistergamedescription>\n'
        '\t<rbf>%s</rbf>\n'
        '\t<file delay="1" type="s" index="0" path="%s"/>\n'
        '</mistergamedescription>\n' % (rbf, nvr))


def load(p):
    """RGB rows of a bench frame or screenshot, in board colours."""
    d = open(p, 'rb').read(2)
    im = Image.open(p)
    w, h = im.size
    if d == b'P5':
        lv = {0: AMBER[0], 85: AMBER[1], 170: AMBER[2], 255: AMBER[3]}
        px = list(im.convert('L').getdata())
        bad = set(px) - set(lv)
        if bad:
            raise SystemExit('%s: levels %s not in 0/85/170/255' % (p, sorted(bad)[:4]))
        return w, h, [lv[v] for v in px]
    px = list(im.convert('RGB').getdata())
    if d == b'P6' and set(px) <= set(CORE):
        return w, h, [CORE[v] for v in px]
    return w, h, px


def cmd_ref(a):
    w, h, px = load(a[0])
    im = Image.new('RGB', (w, h))
    im.putdata(px)
    im.save(a[1])


def cmd_cmp(a):
    sw, sh, s = load(a[0])
    rw, rh, r = load(a[1])
    # tb/vt520 dumps a fixed 802 x 480: a shorter raster (VT510, 432 lines)
    # leaves background below it
    if sw == rw and sh < rh and set(r[sw * sh:]) == {AMBER[0]}:
        rh, r = sh, r[:sw * sh]
    if (sw, sh) != (rw, rh):
        print('size %dx%d, reference %dx%d' % (sw, sh, rw, rh))
        return 1
    bad = [i for i in range(len(s)) if s[i] != r[i]]
    if not bad:
        print('0 of %d px differ' % len(s))
        return 0
    xs = [i % sw for i in bad]
    ys = [i // sw for i in bad]
    print('%d of %d px differ, x %d-%d, y %d-%d' % (len(bad), len(s), min(xs), max(xs), min(ys), max(ys)))
    if len(a) > 2:
        im = Image.new('RGB', (sw, sh))
        im.putdata([(255, 0, 0) if s[i] != r[i] else tuple(c // 3 for c in r[i]) for i in range(len(s))])
        im.save(a[2])
    return 1


def cmd_ppm(a):
    Image.open(a[0]).convert('RGB').save(a[1], 'PPM')


def cmd_same(a):
    x, y = Image.open(a[0]).convert('RGB'), Image.open(a[1]).convert('RGB')
    return 0 if x.size == y.size and x.tobytes() == y.tobytes() else 1


def last(d, pat):
    f = sorted(n for n in os.listdir(d) if re.fullmatch(pat, n)) if os.path.isdir(d) else []
    return os.path.join(d, f[-1]) if f else None


# check -> (regress chunk directory, frame); only where the bench's last
# frame is the settled screen the board check ends on
SIMREFS = {
    'boot-vt320': ('vt320', r'frame_\d+\.ppm'),
    'boot-vt510': ('vt510', r'f_end\.pgm'),
    'boot-vt520': ('vt520', r'f_end\.pgm'),
    'boot-vt525': ('vt525', r'f_end\.ppm'),
    'dld-vt420': ('vt420-dld', r'frame_\d+\.ppm'),
    'dld-vt320': ('vt320-dld', r'frame_\d+\.ppm'),
    'dld-vt520': ('vt520-dld', r'f_end\.pgm'),
    'dld-vt525': ('vt525-dld', r'f_end\.ppm'),
    'ascii-vt520': ('vt520-ascii', r'f_16000\.pgm'),
    'baud-vt420': ('vt420-baud', r'frame_\d+\.ppm'),
    'baud-vt320': ('vt320-baud', r'frame_\d+\.ppm'),
}


def cmd_refs(a):
    w, out = a
    os.makedirs(out, exist_ok=True)
    for c, (d, pat) in sorted(SIMREFS.items()):
        f = last(os.path.join(w, d), pat)
        if f:
            cmd_ref([f, os.path.join(out, c + '.png')])
            print('%-12s %s' % (c, f))
        else:
            print('%-12s no frame in %s' % (c, os.path.join(w, d)))


def cmd_da(a):
    s, ans = open(a[0], 'rb').read(), open(a[1], 'rb').read()
    n = len(re.findall(rb'\x1b\[0?c', s))
    got = re.findall(rb'\x1b\[\?[0-9;]*c', ans)
    other = re.sub(rb'\x1b\[\?[0-9;]*c|[\x11\x13]', b'', ans)
    print('%d DA requests, %d answers%s' % (n, len(got), ', other bytes %r' % other[:16] if other else ''))
    return 0 if len(got) == n and len(set(got)) <= 1 and not other else 1


def cmd_play(a):
    """Run PROG on a host pty whose other end is the terminal: BRIDGE (a
    shell command, ssh to the board) carries PROG's output to the line's pty
    and the terminal's answers back.  --keys runs a script, one directive a
    line, while the bytes flow:
      idle S     wait until PROG has written nothing for S seconds
                 (counted from the last keys at the earliest)
      sleep S    wait S seconds
      keys TEXT  type TEXT (Python escapes) as if from the keyboard
      shot NAME  print "shot NAME", go on after a line on stdin
      stop       stop recording
      exit S     wait up to S seconds for PROG to exit
      end        stop PROG
    --rec FILE keeps every byte PROG wrote to the terminal.  --sync N holds
    PROG's output end to end, as a serial line's flow control would: after
    N bytes, at the end of a write outside any escape sequence, a DSR
    (CSI 5 n) follows and PROG's output stays stopped (TCOOFF) until the
    terminal's CSI 0 n comes back, which is not passed on; after 2 s
    without it PROG goes on and the answer is still removed.  Prints
    "done RC BYTES" at the end."""
    import codecs
    import fcntl
    import pty
    import select
    import signal
    import subprocess
    import termios
    import time
    o = {'--rec': None, '--stdout': None, '--keys': None, '--cwd': '/', '--timeout': '600', '--bridge': None,
         '--sync': None}
    env = {'PATH': '/usr/bin:/bin', 'HOME': '/nonexistent', 'LC_ALL': 'C', 'TERM': 'vt220'}
    i = 0
    while a[i] != '--':
        if a[i] == '--env':
            k, v = a[i + 1].split('=', 1)
            env[k] = v
        else:
            o[a[i]] = a[i + 1]
        i += 2
    prog = a[i + 1:]
    script = [ln.split(None, 1) for ln in open(o['--keys']).read().splitlines() if ln.strip()] if o['--keys'] else []
    br = subprocess.Popen(['/bin/sh', '-c', o['--bridge']], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    m, sl = pty.openpty()
    out = open(o['--stdout'], 'wb') if o['--stdout'] else sl

    def ctty():
        fcntl.ioctl(0, termios.TIOCSCTTY, 0)
    pr = subprocess.Popen(prog, stdin=sl, stdout=out, stderr=sl, cwd=o['--cwd'], env=env,
                          start_new_session=True, preexec_fn=ctty)
    sync = int(o['--sync']) if o['--sync'] is not None else None
    if sync is None:
        os.close(sl)
    rec = open(o['--rec'], 'wb') if o['--rec'] else None
    bin_, bout = br.stdin.fileno(), br.stdout.fileno()
    for fd in (m, bin_, bout):
        os.set_blocking(fd, False)
    to_term, to_prog = bytearray(), bytearray()
    t_end = time.monotonic() + float(o['--timeout'])
    last = time.monotonic()
    nbytes = 0
    alive = True
    waiting = None          # (kind, deadline or value)
    # --sync: escape-sequence state at the end of PROG's output (0 ground,
    # 1 ESC, 2 CSI, 3 string, 4 ESC in a string), bytes since the last DSR,
    # answers still to remove, the stop's deadline, bridge bytes held back
    sy = {'st': 0, 'n': 0, 'strip': 0, 'stop': None, 'hold': b''}
    ANS = (b'\x1b[0n', b'\x9b0n')

    def esc_state(st, d):
        for c in d:
            if st == 0:
                st = 1 if c == 0x1B else 3 if c in (0x90, 0x9D, 0x9E, 0x9F, 0x98) else 2 if c == 0x9B else 0
            elif st == 1:
                st = 2 if c == 0x5B else 3 if c in (0x50, 0x5D, 0x5E, 0x5F, 0x58) else 1 if 0x20 <= c <= 0x2F else 0
            elif st == 2:
                st = 0 if 0x40 <= c <= 0x7E else 2
            elif st == 3:
                st = 4 if c == 0x1B else 0 if c in (0x9C, 0x07) else 3
            else:
                st = 0 if c == 0x5C else 3
        return st

    def resume():
        sy['stop'] = None
        termios.tcflow(sl, termios.TCOON)

    def unsync(d):
        # remove our DSR answers; a partial one at the end waits for more
        d = sy['hold'] + d
        sy['hold'] = b''
        while sy['strip']:
            i = min([j for j in (d.find(a) for a in ANS) if j >= 0], default=-1)
            if i < 0:
                break
            d = d[:i] + d[i + (4 if d[i] == 0x1B else 3):]
            sy['strip'] -= 1
            if sy['stop'] is not None:
                resume()
        if sy['strip']:
            for a in ANS:
                for k in range(len(a) - 1, 0, -1):
                    if d.endswith(a[:k]):
                        sy['hold'], d = d[-k:], d[:-k]
                        return d
        return d

    def pump(dt):
        nonlocal last, nbytes, alive, rec
        if sync is not None and sy['stop'] is not None and time.monotonic() > sy['stop']:
            resume()
        rd = alive and (sync is None or sy['stop'] is None)
        r = [bout] + ([m] if rd else [])
        w = ([bin_] if to_term else []) + ([m] if to_prog and alive else [])
        if waiting and waiting[0] == 'shot':
            r.append(0)
        rr, ww, _ = select.select(r, w, [], dt)
        if m in rr:
            try:
                d = os.read(m, 65536)
            except OSError:
                d = b''
            if d:
                to_term.extend(d)
                nbytes += len(d)
                last = time.monotonic()
                if rec:
                    rec.write(d)
                if sync is not None:
                    sy['st'] = esc_state(sy['st'], d)
                    sy['n'] += len(d)
                    if sy['st'] == 0 and sy['n'] >= sync:
                        to_term.extend(b'\x1b[5n')
                        sy['n'] = 0
                        sy['strip'] += 1
                        sy['stop'] = time.monotonic() + 2
                        termios.tcflow(sl, termios.TCOOFF)
            else:
                alive = False
        elif sync is not None and rd and m not in rr and pr.poll() is not None:
            alive = False   # the slave stays open here: no hang-up to see
        if bout in rr:
            d = os.read(bout, 65536)
            if not d:
                raise SystemExit('bridge closed')
            to_prog.extend(unsync(d) if sync is not None else d)
        if bin_ in ww:
            del to_term[:os.write(bin_, to_term)]
        if m in ww:
            try:
                del to_prog[:os.write(m, to_prog)]
            except OSError:
                to_prog.clear()
        return 0 in rr
    rc = None
    try:
        for d in script + [['exit', '5'], ['end']]:
            op, arg = d[0], (d[1] if len(d) > 1 else '')
            if op == 'idle':
                while alive and time.monotonic() - last < float(arg) and time.monotonic() < t_end:
                    pump(0.1)
            elif op == 'sleep':
                t = time.monotonic() + float(arg)
                while time.monotonic() < t:
                    pump(0.1)
            elif op == 'keys':
                to_prog.extend(codecs.decode(arg, 'unicode_escape').encode('latin-1'))
                while to_prog and alive:
                    pump(0.1)
                last = time.monotonic()
            elif op == 'shot':
                print('shot', arg, flush=True)
                waiting = ('shot', arg)
                while not pump(0.1):
                    pass
                sys.stdin.readline()
                waiting = None
            elif op == 'stop':
                if rec:
                    rec.close()
                rec = None
            elif op == 'exit':
                t = time.monotonic() + float(arg)
                while alive and time.monotonic() < t:
                    pump(0.1)
            elif op == 'end':
                break
            if time.monotonic() > t_end:
                print('timeout', file=sys.stderr)
                break
        t = time.monotonic() + 10
        while to_term and time.monotonic() < t:
            pump(0.1)
    finally:
        if sync is not None:
            termios.tcflow(sl, termios.TCOON)
        if pr.poll() is None:
            os.killpg(pr.pid, signal.SIGKILL)
        rc = pr.wait()
        br.stdin.close()
        try:
            br.wait(10)
        except subprocess.TimeoutExpired:
            br.kill()
        if rec:
            rec.close()
    print('done', rc, nbytes, flush=True)
    return 0


def soko_level(txt):
    """Push-optimal solution of one level as w/a/s/d keys."""
    from collections import deque
    rows = txt.rstrip('\n').split('\n')
    wall, goal, box, me = set(), set(), set(), None
    for y, r in enumerate(rows):
        for x, ch in enumerate(r):
            if ch == '#':
                wall.add((x, y))
            if ch in '.*+':
                goal.add((x, y))
            if ch in '$*':
                box.add((x, y))
            if ch in '@+':
                me = (x, y)
    w, h = max(len(r) for r in rows), len(rows)
    dirs = ((0, -1, 'w'), (0, 1, 's'), (-1, 0, 'a'), (1, 0, 'd'))

    def free(c):
        return 0 <= c[0] < w and 0 <= c[1] < h and c not in wall

    live, q = set(goal), deque(goal)     # cells a box can still go to a goal from
    while q:
        c = q.popleft()
        for dx, dy, _ in dirs:
            f, p = (c[0] - dx, c[1] - dy), (c[0] - 2 * dx, c[1] - 2 * dy)
            if f not in live and free(f) and free(p):
                live.add(f)
                q.append(f)

    def walk(src, boxes):   # cell -> path from src
        p = {src: ''}
        q = deque([src])
        while q:
            c = q.popleft()
            for dx, dy, k in dirs:
                n = (c[0] + dx, c[1] + dy)
                if n not in p and free(n) and n not in boxes:
                    p[n] = p[c] + k
                    q.append(n)
        return p
    start = (frozenset(box), me)
    seen = {start: None}
    q = deque([start])
    while q:
        st = q.popleft()
        boxes, pos = st
        if boxes <= goal:
            keys = []
            while seen[st]:
                st, path = seen[st]
                keys.append(path)
            return ''.join(reversed(keys))
        reach = walk(pos, boxes)
        for b in sorted(boxes):
            for dx, dy, k in dirs:
                fr, to = (b[0] - dx, b[1] - dy), (b[0] + dx, b[1] + dy)
                if fr not in reach or to not in live or to in boxes:
                    continue
                n = ((boxes - {b}) | {to}, b)
                if n not in seen:
                    seen[n] = (st, reach[fr] + k)
                    q.append(n)
    raise SystemExit('no solution')


def cmd_soko(a):
    """Play script: first screen, then per level the solving keys, a shot of
    the completed level and N for the next; Q at the end."""
    d, out = a
    names = sorted(n for n in os.listdir(d) if n.endswith('.sok'))
    s = ['idle 3', 'shot start']
    for i, n in enumerate(names):
        s += ['keys ' + soko_level(open(os.path.join(d, n)).read()), 'idle 2', 'shot %s' % n[:-4]]
        s += ['keys n', 'idle 2'] if i < len(names) - 1 else ['keys q', 'exit 10']
    open(out, 'w').write('\n'.join(s) + '\n')


def plain(p):
    """Text lines of a byte stream: escape sequences and CRs removed."""
    t = re.sub(rb'\x1b\[[0-9;?>!$ ]*[@-~]|\x1b[ -/]*[0-~]|\r', b'', open(p, 'rb').read())
    return t.decode('latin-1').split('\n')


def cmd_dsr(a):
    pick = re.compile(r'^(DSR-|ANSI |DEC )')
    got = [ln.rstrip() for ln in plain(a[0]) if pick.match(ln)]
    exp = [ln.rstrip() for ln in open(a[1], encoding='latin-1').read().split('\n') if pick.match(ln)]
    bad = [(e, g) for e, g in zip(exp, got) if e != g]
    for e, g in bad:
        print('expected %s\n     got %s' % (e, g))
    print('%d reports, %d differ%s' % (len(exp), len(bad), '' if len(got) == len(exp) else ', %d lines read' % len(got)))
    return 0 if got and len(got) == len(exp) and not bad else 1


def cmd_modes(a):
    def rows(p):
        r = {}
        for ln in open(p, encoding='latin-1'):
            f = ln.split('|')
            if len(f) > 2 and f[0].strip().isdigit():
                r[int(f[0])] = f[1].strip()
        return r
    got, exp = rows(a[0]), rows(a[1])
    bad = ['%d: %s, expected %s' % (k, got.get(k, '-'), exp.get(k, '-'))
           for k in sorted(set(got) | set(exp)) if got.get(k) != exp.get(k)]
    for b in bad:
        print(b)
    print('%d modes, %d differ' % (len(exp), len(bad)))
    return 0 if got and not bad else 1


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    f = globals().get('cmd_' + sys.argv[1])
    if not f:
        print(__doc__)
        return 2
    return f(sys.argv[2:]) or 0


if __name__ == '__main__':
    sys.exit(main())
