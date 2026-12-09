#!/usr/bin/env python3
"""Telnet test peers for the vt_net bench, plain and TLS, on 127.0.0.1.

On connect: IAC DO TTYPE, DO NAWS, WILL ECHO, WILL SGA, then "HELLO\\r\\n".
Each data line gets "ECHO:<hex>\\r\\n". Lines ?TTYPE, ?NAWS report what the
client negotiated; SENDFF sends a 0xFF data byte; SENDBRK sends IAC BRK;
BYE closes. An IAC BRK from the client is answered with "BRK!\\r\\n".
"""
import argparse, socket, socketserver, ssl, sys, threading

IAC, DONT, DO, WONT, WILL, SB, SE, BRK = 255, 254, 253, 252, 251, 250, 240, 243
TTYPE, NAWS, ECHO, SGA = 24, 31, 1, 3


class Telnet(socketserver.BaseRequestHandler):
    ctx = None

    def handle(self):
        s = self.request
        if self.ctx:
            try:
                s = self.ctx.wrap_socket(s, server_side=True)
            except (ssl.SSLError, OSError):
                return
        self.s = s
        self.ttype, self.naws = "", ""
        s.sendall(bytes([IAC, DO, TTYPE, IAC, DO, NAWS, IAC, WILL, ECHO, IAC, WILL, SGA]) + b"HELLO\r\n")
        line, state, cmd, sb, cr = bytearray(), 0, 0, bytearray(), False
        while True:
            try:
                d = s.recv(4096)
            except OSError:
                return
            if not d:
                return
            for b in d:
                if state == 0:
                    if b == IAC:
                        state = 1
                    elif cr and b == 0:
                        cr = False
                    else:
                        cr = b == 13
                        if b == 13:
                            if not self.line(bytes(line)):
                                return
                            line = bytearray()
                        elif b != 10:
                            line.append(b)
                elif state == 1:
                    state = 0
                    if b == IAC:
                        line.append(b)
                    elif b == BRK:
                        s.sendall(b"BRK!\r\n")
                    elif b == SB:
                        sb, state = bytearray(), 3
                    elif b >= WILL:
                        cmd, state = b, 2
                elif state == 2:
                    state = 0
                    if cmd == WILL and b == TTYPE:
                        s.sendall(bytes([IAC, SB, TTYPE, 1, IAC, SE]))
                    elif cmd == DO and b not in (ECHO, SGA):
                        s.sendall(bytes([IAC, WONT, b]))
                    elif cmd == WONT and b == NAWS:
                        self.naws = "off"
                        s.sendall(bytes([IAC, DONT, NAWS]))
                    elif cmd == WILL and b == NAWS and self.naws == "off":
                        s.sendall(bytes([IAC, DO, NAWS]))
                elif state == 3:
                    if b == IAC:
                        state = 4
                    else:
                        sb.append(b)
                elif state == 4:
                    if b == SE:
                        state = 0
                        self.subneg(bytes(sb))
                    else:
                        sb.append(b)
                        state = 3

    def subneg(self, sb):
        if sb[:2] == bytes([TTYPE, 0]):
            self.ttype = sb[2:].decode("latin-1")
        elif sb[:1] == bytes([NAWS]) and len(sb) == 5:
            self.naws = "%d,%d" % ((sb[1] << 8) | sb[2], (sb[3] << 8) | sb[4])

    def line(self, l):
        s = self.s
        if l == b"?TTYPE":
            s.sendall(("TTYPE=%s\r\n" % self.ttype).encode())
        elif l == b"?NAWS":
            s.sendall(("NAWS=%s\r\n" % self.naws).encode())
        elif l == b"SENDFF":
            s.sendall(b"FF:" + bytes([IAC, IAC]) + b"\r\n")
        elif l == b"SENDBRK":
            s.sendall(bytes([IAC, BRK]))
        elif l == b"BYE":
            return False
        else:
            s.sendall(b"ECHO:" + l.hex().encode() + b"\r\n")
        return True


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--telnet", type=int, required=True)
    ap.add_argument("--tls", type=int, required=True)
    ap.add_argument("--cert", required=True)
    ap.add_argument("--key", required=True)
    a = ap.parse_args()
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(a.cert, a.key)

    class TlsTelnet(Telnet):
        pass
    TlsTelnet.ctx = ctx
    servers = [Server(("127.0.0.1", a.telnet), Telnet), Server(("127.0.0.1", a.tls), TlsTelnet)]
    for srv in servers[1:]:
        threading.Thread(target=srv.serve_forever, daemon=True).start()
    print("ready", flush=True)
    servers[0].serve_forever()


if __name__ == "__main__":
    sys.exit(main())
