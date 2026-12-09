#!/usr/bin/env python3
"""Host stream for the line-rate benches.

  mkbaud.py OUT [--sweep CODES] [--at CODES] [--frames N] [--rows R] [--scroll] [--smooth N]
            [--no-pause] [--final-text FILE]

Sections, each ended by a DA request (CSI c) so the terminal's answer marks
when it has processed the section:
  sweep    (VT5xx) per DECSCS code: CSI 1;code*r, a pause, a line of text,
           DA, a pause for the answer; the bench host follows the channel's
           rate (+commfollow)
  --at     (VT5xx) the sections below once per DECSCS code, named <name>@<code>
  top      N full-screen redraws as `top` sends them: CUP per row, SGR 7
           header, EL, changing numbers
  jump     2.5 screens of numbered lines (LF at the bottom margin),
           then IL/DL bursts
  smooth   N numbered lines (default 12) with DECSCLM set
  final    a fixed page, the screen the checker reads at the end

FFh n is a bench pause of n ms (+commflow, tb_core +hostfile); --no-pause
leaves pauses out (reference models, a real host).
Prints the section list (name, first byte, last byte) to stdout.
"""
import argparse

ESC = '\x1b'
CSI = ESC + '['
DA = CSI + 'c'
DECSCS = {1: 300, 2: 600, 3: 1200, 4: 2400, 5: 4800, 6: 9600, 7: 19200, 8: 38400, 9: 57600,
          10: 76800, 11: 115200}
# DECSCS takes effect 100-220 ms after the sequence (VT510, VT525)
SWITCH = 300


def top_frame(k, rows):
    out = [CSI + 'H']
    procs = rows - 7
    hdr = [
        'top - 12:%02d:%02d up 3 days,  4:%02d,  2 users,  load average: 0.%02d, 0.%02d, 0.%02d'
        % (k // 60, k % 60, k % 60, 10 + k % 80, 20 + k % 70, 30 + k % 60),
        'Tasks: %3d total,   1 running, %3d sleeping,   0 stopped,   0 zombie' % (100 + k, 99 + k),
        '%%Cpu(s): %4.1f us,  1.%d sy,  0.0 ni, %4.1f id,  0.0 wa,  0.0 hi,  0.0 si' % (3 + k % 7, k % 10, 90 - k % 7),
        'MiB Mem :  1024.0 total,   %5.1f free,   %5.1f used,   300.0 buff/cache' % (400 + k, 300 - k % 50),
        'MiB Swap:     0.0 total,     0.0 free,     0.0 used.   600.0 avail Mem',
        '',
    ]
    for r, t in enumerate(hdr):
        out.append(CSI + '%d;1H' % (r + 1) + t + CSI + 'K')
    out.append(CSI + '%d;1H' % (len(hdr) + 1) + CSI + '7m' +
               '    PID USER      PR  NI    VIRT    RES  %CPU  %MEM     TIME+ COMMAND' + CSI + 'K' + CSI + 'm')
    for p in range(procs):
        pid = 1000 + (p * 37 + k * 11) % 9000
        out.append(CSI + '%d;1H' % (len(hdr) + 2 + p) +
                   '%7d %-8s  20   0 %7d %6d %5.1f %5.1f %3d:%05.2f %s'
                   % (pid, ('root', 'kevin', 'daemon')[p % 3], 9000 + p * 101 + k, 3000 + p * 7,
                      (p * 3 + k) % 50 / 10, (p * 7 + k) % 90 / 10, p, (k * 1.37 + p) % 60,
                      ('sshd', 'bash', 'top', 'cron', 'MiSTer', 'vt-netd')[p % 6]) + CSI + 'K')
    out.append(CSI + 'J')
    return ''.join(out)


def numbered(tag, n, w=72):
    s = []
    for i in range(n):
        body = '%s %03d ' % (tag, i)
        body += ''.join(chr(0x21 + (i * 7 + j) % 94) for j in range(w - len(body)))
        s.append(body + '\r\n')
    return ''.join(s)


def final_page(rows):
    lines = ['BAUD TEST END'] + ['%02d ' % r + ''.join(chr(0x30 + (r * 5 + j) % 75) for j in range(60))
                                 for r in range(1, rows - 1)]
    return CSI + '?4l' + CSI + 'm' + CSI + '2J' + ''.join(CSI + '%d;1H' % (r + 1) + t for r, t in enumerate(lines))


def final_text(rows):
    lines = ['BAUD TEST END'] + ['%02d ' % r + ''.join(chr(0x30 + (r * 5 + j) % 75) for j in range(60))
                                 for r in range(1, rows - 1)]
    return lines


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('out')
    ap.add_argument('--sweep', default='', help='DECSCS codes, e.g. 1,2,3,...,11 (then back to the last)')
    ap.add_argument('--at', default='', help='DECSCS codes to run the redraw and scroll sections at')
    ap.add_argument('--frames', type=int, default=4)
    ap.add_argument('--rows', type=int, default=24)
    ap.add_argument('--scroll', action='store_true')
    ap.add_argument('--smooth', type=int, default=12)
    ap.add_argument('--no-pause', action='store_true')
    ap.add_argument('--final-text', help='write the expected final page here')
    a = ap.parse_args()

    def pause(ms):
        out = b''
        while ms > 0 and not a.no_pause:
            out += bytes([0xFF, min(ms, 255)])
            ms -= 255
        return out

    def answer_ms(code):
        # a DA answer (about 50 bytes) at the new rate, and some margin
        return 50 * 10 * 1000 // DECSCS[code] * 5 // 4 + 60

    data = bytearray()
    secs = []

    def sec(name, body):
        s = len(data)
        data.extend(body)
        secs.append((name, s, len(data) - 1))

    if a.sweep:
        for c in [int(x) for x in a.sweep.split(',')]:
            sec('sweep%d' % c, (CSI + "1;%d*r" % c).encode() + pause(SWITCH) +
                ('\r\nDECSCS %d: the quick brown fox 0123456789\r\n' % c + DA).encode() + pause(answer_ms(c)))
    for at in [int(x) for x in a.at.split(',')] if a.at else [None]:
        tag = '' if at is None else '@%d' % at
        if at is not None:
            sec('rate' + tag, (CSI + "1;%d*r" % at).encode() + pause(SWITCH) + DA.encode() + pause(answer_ms(at)))
        sec('clear' + tag, (CSI + '?4l' + CSI + '2J' + DA).encode())
        for k in range(a.frames):
            sec('top%d%s' % (k, tag), (top_frame(k, a.rows) + DA).encode())
        if a.scroll:
            sec('jump' + tag, (CSI + '?4l' + CSI + '2J' + CSI + 'H' + numbered('jump', a.rows * 5 // 2) + DA).encode())
            il = ''.join(CSI + '5;1H' + CSI + '3L' + 'inserted %d' % i + CSI + '12;1H' + CSI + '2M' for i in range(12))
            sec('ildl' + tag, (il + DA).encode())
            sec('smooth' + tag, (CSI + '?4h' + CSI + '%d;1H' % a.rows + numbered('smooth', a.smooth) + DA).encode())
    sec('final', (final_page(a.rows) + DA).encode())
    open(a.out, 'wb').write(data)
    if a.final_text:
        open(a.final_text, 'w').write('\n'.join(final_text(a.rows)) + '\n')
    for n, s, e in secs:
        print(n, s, e)


if __name__ == '__main__':
    main()
