"""Host side of the core-netflow run: once the bench has dumped <start
file> (a frame past the terminal's power-up), write a flood (smooth scroll
on, then short numbered lines) into vt-netd's pty as fast as the pty takes
it, keeping the termios vt-netd gave it.
  netflood.py <pty link> <start file> <bytes> <copy of the data>
Holds the pty open until killed."""
import os
import sys
import time

link, start, size, copy = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]

while not os.path.islink(link):
    time.sleep(0.5)
fd = os.open(link, os.O_RDWR | os.O_NOCTTY)
while not os.path.exists(start):
    time.sleep(1)
data = b'\x1b[?4h'
n = 0
while len(data) < size:
    data += b'L%05d\r\n' % n
    n += 1
data = data[:size]
with open(copy, 'wb') as fh:
    fh.write(data)
print('flood: %d bytes' % len(data), flush=True)
o = 0
while o < len(data):
    o += os.write(fd, data[o:])
print('flood: all written', flush=True)
while True:
    time.sleep(3600)
