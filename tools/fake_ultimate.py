#!/usr/bin/env python3
"""A stand-in for an Ultimate 64: the parts of its REST interface that the clients use, a moving picture and a tone.

    fake_ultimate.py [--port 8064] [--old] [--password WORD] [--pal]

--old answers like firmware without machine:input. GET /test tells what it was sent and holds. The picture shows
a pointer where a mouse on port 1 would have put it, so touches can be checked by eye. Standard library only."""
import argparse
import json
import math
import re
import socket
import struct
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlsplit

KEYS = set("abcdefghijklmnopqrstuvwxyz0123456789") | set(
    "inst_del return cursor_left_right f7 f1 f3 f5 cursor_up_down left_shift plus minus period colon at comma pound star "
    "semicolon clr_home right_shift equals arrow_up slash arrow_left ctrl space commodore run_stop restore".split())
JOYSTICK = {"up", "down", "left", "right", "fire", "fire2", "fire3"}
BUTTONS = {"left", "right", "middle"}


class Machine:
    def __init__(self, pal):
        self.lock = threading.Lock()
        self.top, self.height, self.rate = (35, 272, 50.12) if pal else (20, 240, 59.826)
        self.streams = {}       # name -> address
        self.memory = bytearray(65536)
        self.log = []           # what happened, in words
        self.release()
        self.picture = None     # called for each picture instead, returns a color number for each pixel
        self.x, self.y = 200, 120   # where the program's pointer was before anyone moved it

    def release(self):
        self.keys, self.sticks, self.buttons = set(), {1: set(), 2: set()}, set()

    def state(self):
        return {"keyboard": {"inputs": sorted(self.keys)},
                "joysticks": [{"port": p, "inputs": sorted(self.sticks[p])} for p in (1, 2)],
                "mouse": {"attached": False, "inputs": sorted(self.buttons), "pending": 0}, "errors": []}

    def move(self, x, y):
        if not (type(x) is type(y) is int and abs(x) <= 127 and abs(y) <= 127):
            raise ValueError("a move out of range")
        self.x, self.y = min(max(self.x + x, 0), 319), min(max(self.y + y, 0), 199)

    def event(self, e):
        """Strict: what the real one would refuse, or what isn't in its description, is an error."""
        kind, members = e.get("kind"), set(e) - {"kind"}
        if kind == "release_all" and not members:
            self.release()
            return self.log.append("release all")
        if kind == "mouse" and members == {"move"}:
            return self.move(e["move"].get("x", 0), e["move"].get("y", 0))
        if kind == "mouse" and members == {"path"}:
            if not 1 <= len(e["path"]) <= 256:
                raise ValueError("path too long")
            for x, y in e["path"]:
                self.move(x, y)
            return
        names, held, most, extra = {"keyboard": (KEYS, self.keys, 8, set()), "mouse": (BUTTONS, self.buttons, 3, set()),
                                    "joystick": (JOYSTICK, self.sticks.get(e.get("port")), 7, {"port"})}[kind]
        inputs, how = e["inputs"], e["transition"]
        if members != {"inputs", "transition"} | extra or held is None or not 1 <= len(inputs) <= most \
                or len(set(inputs)) != len(inputs) or not set(inputs) <= names:
            raise ValueError(f"bad event {e}")
        if "restore" in inputs and (len(inputs) > 1 or how != "tap"):
            raise ValueError("restore can only be tapped, alone")
        if how == "press":
            held.update(inputs)
        elif how == "release":
            held.difference_update(inputs)
        elif how != "tap":
            raise ValueError("bad transition")
        where = f" at {self.x},{self.y}" if kind == "mouse" else f" port {e['port']}" if kind == "joystick" else ""
        self.log.append(f"{kind} {how} {'+'.join(inputs)}{where}")


def handler(machine, old, password):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *_):
            pass

        def answer(self, status=200, data=None, kind="application/json"):
            body = data if isinstance(data, bytes) else json.dumps(data or {"errors": []}).encode()
            self.send_response(status)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def refuse(self, status, why):
            self.answer(status, {"errors": [why]})

        def go(self):
            body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
            url = urlsplit(self.path)
            q = {k: v[0] for k, v in parse_qs(url.query).items()}
            path, m = unquote(url.path), machine
            what = (self.command, path)
            with m.lock:
                if what == ("GET", "/test"):
                    return self.answer(data={"log": m.log, "pointer": [m.x, m.y], "streams": sorted(m.streams), **m.state()})
                if password and self.headers.get("X-Password") != password:
                    return self.refuse(403, "Forbidden.")
                if what == ("GET", "/v1/info"):
                    return self.answer(data={"product": "Ultimate 64 (stand-in)", "firmware_version": "3.15", "fpga_version": "122",
                                             "hostname": "stand-in", "errors": []})
                if (found := re.fullmatch(r"/v1/streams/(video|audio):(start|stop)", path)) and self.command == "PUT":
                    name, how = found.groups()
                    if how == "start":
                        host, _, port = q["ip"].partition(":")
                        m.streams[name] = (host, int(port or (11000 if name == "video" else 11001)))
                    else:
                        m.streams.pop(name, None)
                    return self.answer()
                if what in (("PUT", "/v1/machine:reset"), ("PUT", "/v1/machine:menu_button")):
                    m.log.append(path[12:])
                    return self.answer()
                if what == ("GET", "/v1/machine:readmem"):
                    at = int(q["address"], 16)
                    return self.answer(data=bytes(m.memory[at:at + int(q.get("length", 256))]), kind="application/octet-stream")
                if what == ("PUT", "/v1/machine:writemem"):
                    at, data = int(q["address"], 16), bytes.fromhex(q["data"])
                    m.memory[at:at + len(data)] = data
                    return self.answer()
                if path == "/v1/machine:input" and not old:
                    if self.command == "POST":
                        try:
                            if self.headers.get("Content-Type") != "application/json" or len(body) > 4096:
                                raise ValueError("bad body")
                            events = json.loads(body)["events"]
                            if not 1 <= len(events) <= 64:
                                raise ValueError("`events` must contain 1..64 entries.")
                            for e in events:
                                m.event(e)
                        except (ValueError, KeyError, TypeError) as e:
                            m.log.append(f"REFUSED {e!r}")
                            return self.refuse(400, str(e))
                    return self.answer(data=m.state())
                self.refuse(404, "Not found")

        do_GET = do_PUT = do_POST = go
    return Handler


def background(m):
    """Color numbers of a made-up screen: 16 bars, a grid of cells and light blue borders."""
    rows = []
    for y in range(m.height):
        row = bytearray([14] * 384)
        if 0 <= y - m.top < 200:
            line = y - m.top
            for x in range(320):
                if line < 32:
                    row[32 + x] = x // 20
                else:
                    row[32 + x] = 11 if x % 40 == 0 or (line - 32) % 24 == 0 else 6
        rows.append(row)
    return rows


ARROW = ["1000000", "1100000", "1110000", "1111000", "1111100", "1111110", "1111000", "1001100", "0001100", "0000110"]


def play(m):
    out = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    still, number, seq, sound_seq, sample = background(m), 0, 0, 0, 0
    begin = time.monotonic()
    while True:
        with m.lock:
            streams, x, y, pressed = dict(m.streams), m.x, m.y, bool(m.buttons)
        rows = still
        if "video" in streams:
            if m.picture:
                pixels = m.picture()
                rows = [pixels[at:at + 384] for at in range(0, len(pixels), 384)]
                m.height = len(rows)
        if "video" in streams and not m.picture:
            rows = [bytearray(r) for r in still]
            box = number % 304
            for dy in range(8):
                rows[m.top + 184 + dy][32 + box:48 + box] = b"\x07" * 16
            for dy, bits in enumerate(ARROW):
                for dx, bit in enumerate(bits):
                    if bit == "1" and y + dy < 200 and x + dx < 320:
                        rows[m.top + y + dy][32 + x + dx] = 2 if pressed else 1
        if "video" in streams:
            for line in range(0, m.height, 4):
                last = 0x8000 if line + 4 == m.height else 0
                pixels = b"".join(rows[line:line + 4])
                packed = bytes(a | b << 4 for a, b in zip(pixels[::2], pixels[1::2]))
                out.sendto(struct.pack("<HHHHBBH", seq & 0xFFFF, number & 0xFFFF, line | last, 384, 4, 4, 0) + packed, streams["video"])
                seq += 1
        while sample < (time.monotonic() - begin) * 47940:
            if "audio" in streams:
                tone = [int(3000 * math.sin((sample + i) * 2 * math.pi * 440 / 47940)) for i in range(192)]
                out.sendto(struct.pack("<H", sound_seq & 0xFFFF) + b"".join(struct.pack("<hh", v, v) for v in tone), streams["audio"])
            sound_seq += 1
            sample += 192
        number += 1
        time.sleep(max(0, begin + number / m.rate - time.monotonic()))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", type=int, default=8064)
    ap.add_argument("--bind", default="0.0.0.0")
    ap.add_argument("--old", action="store_true")
    ap.add_argument("--pal", action="store_true")
    ap.add_argument("--password", default="")
    args = ap.parse_args()
    machine = Machine(args.pal)
    threading.Thread(target=play, args=(machine,), daemon=True).start()
    server = ThreadingHTTPServer((args.bind, args.port), handler(machine, args.old, args.password))
    print(f"http://{args.bind}:{server.server_port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
