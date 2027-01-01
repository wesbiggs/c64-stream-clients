#!/usr/bin/env python3
"""A stand-in for a C64 with a TeensyROM+ and a stream server, as docs/protocol.md describes them: the stream commands on
one TCP port, the TeensyROM's commands on another, a moving picture and a tone.

    fake_teensyrom.py [--stream-port 64] [--tr-port 2112] [--pal]

The picture shows a pointer where the last touch was, so touches can be checked by eye. Standard library only.
Port 64 needs root on Linux, or another --stream-port."""
import argparse
import pathlib
import socketserver
import struct
import sys
import threading
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from fake_ultimate import Machine, play  # noqa: E402

ACK, FAIL = b"\xcc\x64", b"\x7f\x9b"


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = daemon_threads = True


class FakeTeensyROM:
    """`machine` holds what the streams show and who gets them, the rest what the TeensyROM was told."""

    def __init__(self, pal=False, bind="127.0.0.1", stream_port=0, tr_port=0):
        self.machine = Machine(pal)
        self.memory = bytearray(65536)
        self.commands = []          # every token
        self.stray = b""            # bytes that weren't a command: must stay empty
        self.mouse = []             # MouseInput's seven bytes, each time
        self.mouse_refusal = b""    # a line to refuse it with
        self.servers = [Server((bind, port), self.handler(talk)) for port, talk in ((stream_port, self.stream), (tr_port, self.teensyrom))]
        self.stream_port, self.tr_port = (s.server_address[1] for s in self.servers)
        for target, args in (self.servers[0].serve_forever, ()), (self.servers[1].serve_forever, ()), (play, (self.machine,)):
            threading.Thread(target=target, args=args, daemon=True).start()

    def close(self):
        for s in self.servers:
            s.shutdown()
            s.server_close()

    @staticmethod
    def handler(talk):
        class Handler(socketserver.StreamRequestHandler):
            def handle(self):
                def read(n):
                    data = self.rfile.read(n)
                    if len(data) < n:
                        raise EOFError
                    return data
                try:
                    while True:
                        talk(read, self.wfile.write, self.client_address[0])
                except (EOFError, OSError):
                    pass
        return Handler

    def stream(self, read, _, client):
        command, size = struct.unpack("<HH", read(4))
        body, m = read(size), self.machine
        name = {0: "video", 1: "audio"}.get(command & 15)
        if command >> 8 != 0xFF or not name:
            return
        with m.lock:
            if command >> 4 & 15 == 2:
                host, _, port = body[2:].decode().partition(":")
                if host == client:
                    m.streams[name] = (host, int(port))
                    m.log.append(f"{name} on")
            elif command >> 4 & 15 == 3 and m.streams.pop(name, None):
                m.log.append(f"{name} off")

    def teensyrom(self, read, write, _):
        first = read(1)
        if first != b"\x64":
            self.stray += first
            return
        token = read(1)[0]
        self.commands.append(0x6400 | token)
        if token == 0xFB:
            at, size = struct.unpack(">HH", read(4))
            self.memory[at:at + size] = read(size)
            write(ACK)
        elif token == 0xFD:
            at, size = struct.unpack(">HH", read(4))
            write(ACK + self.memory[at:at + size])
        elif token == 0xEE:
            write(b"Reset cmd received\n")
        elif token == 0xF7:
            write(ACK)
            told = read(7)
            self.mouse.append(told)
            if self.mouse_refusal:
                return write(FAIL + self.mouse_refusal)
            self.point(told)
            write(ACK)
        else:
            write(FAIL + b"Unknown\n")

    def point(self, told):
        """Moves the pointer to a touch."""
        flags, _, x, y, _ = struct.unpack(">BBHHB", told)
        m = self.machine
        if flags & 1:
            right, top, bottom = (198, 16, 299) if m.height == 272 else (206, 22, 262)
            with m.lock:
                m.x = min(max(round((x / 65535 * (right + 6) - 6 - 12) * 2), 0), 319)
                m.y = min(max(round(y / 65535 * (bottom - top) + top - 51), 0), 199)
                m.buttons = {"left"} if flags & 2 else set()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--stream-port", type=int, default=64)
    ap.add_argument("--tr-port", type=int, default=2112)
    ap.add_argument("--bind", default="0.0.0.0")
    ap.add_argument("--pal", action="store_true")
    args = ap.parse_args()
    FakeTeensyROM(args.pal, args.bind, args.stream_port, args.tr_port)
    print(f"stream commands on port {args.stream_port}, TeensyROM commands on port {args.tr_port}", flush=True)
    while True:
        time.sleep(60)


if __name__ == "__main__":
    main()
