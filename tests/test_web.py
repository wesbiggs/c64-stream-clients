#!/usr/bin/env python3
"""The web client's server against a stand-in for the C64, its stream server and its TeensyROM+. Needs gcc; no browser."""
import base64
import contextlib
import hashlib
import os
import pathlib
import random
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
sys.dont_write_bytecode = True
from fake_teensyrom import FakeTeensyROM  # noqa: E402


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def wait_for_port(port):
    for _ in range(200):
        with contextlib.suppress(OSError):
            return socket.create_connection(("127.0.0.1", port), timeout=1).close()
        time.sleep(0.05)
    raise AssertionError(f"nothing listens on port {port}")


class Viewer:
    """A browser: one that draws at once, unless `draws` is off."""

    def __init__(self, port, **headers):
        self.socket = socket.create_connection(("127.0.0.1", port), timeout=5)
        self.buffer, self.texts, self.draws = b"", [], True
        self.frame, self.height, self.pictures, self.bytes = bytearray(192 * 272), None, 0, 0
        headers = {"Host": f"127.0.0.1:{port}", "Origin": f"http://127.0.0.1:{port}", **headers}
        self.socket.sendall(("GET / HTTP/1.1\r\n" + "".join(f"{k}: {v}\r\n" for k, v in headers.items()) +
                             "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\n"
                             "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n").encode())
        while b"\r\n\r\n" not in self.buffer:
            data = self.socket.recv(4096)
            if not data:
                raise EOFError
            self.buffer += data
        self.head, _, self.buffer = self.buffer.partition(b"\r\n\r\n")

    def close(self):
        self.socket.close()

    def take(self, n):
        while len(self.buffer) < n:
            data = self.socket.recv(65536)
            if not data:
                raise EOFError
            self.buffer += data
        out, self.buffer = self.buffer[:n], self.buffer[n:]
        return out

    def send(self, data, kind=2):
        mask = os.urandom(4)
        self.socket.sendall(bytes([0x80 | kind, 0x80 | len(data)]) + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))

    def touch(self, down, x, y):
        self.send(struct.pack(">BBHH", 1, down, x, y))

    def read(self):
        """One message. Returns its kind."""
        kind, size = self.take(2)
        if size == 126:
            size = int.from_bytes(self.take(2), "big")
        data = self.take(size)
        if kind == 0x81:
            self.texts.append(data.decode())
        elif kind == 0x82:
            self.decode(data)
            self.pictures += 1
            self.bytes += len(data)
            if self.draws:
                self.send(b"\0")
        return kind & 15, data

    def decode(self, m):
        self.height, i, at = int.from_bytes(m[:2], "big"), 2, 0
        while i < len(m):
            kind, n = m[i] >> 6, (m[i] & 63) + 1
            i += 1
            if n == 64:
                n = int.from_bytes(m[i:i + 2], "big")
                i += 2
            if kind == 1:
                self.frame[at:at + n] = m[i:i + n]
                i += n
            elif kind == 2:
                self.frame[at:at + n] = m[i:i + 1] * n
                i += 1
            at += n
        assert at <= self.height * 192 and len(self.frame) == 192 * 272

    def shows(self):
        return bytes(p for b in self.frame[:192 * self.height] for p in (b & 15, b >> 4))

    def until(self, what, timeout=8):
        end = time.monotonic() + timeout
        while not what():
            if time.monotonic() > end:
                raise AssertionError(f"didn't happen; {self.texts[1:]}, {self.pictures} pictures")
            self.read()


class WebTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.dir = pathlib.Path(tmp.name)
        subprocess.run(["gcc", "-O2", "-Wall", "-Werror", "-o", cls.dir / "web", "web/c64_web.c", "-lpthread"], check=True, cwd=ROOT)

    def setUp(self, height=240):
        self.c64 = FakeTeensyROM(pal=height == 272)
        self.addCleanup(self.c64.close)
        self.port = free_port()
        self.serve(self.c64.tr_port)

    def serve(self, tr_port):
        self.web = subprocess.Popen([self.dir / "web", "--listen", "127.0.0.1", "--port", str(self.port), "--stream-port",
                                     str(self.c64.stream_port), "--tr-port", str(tr_port)], stderr=subprocess.DEVNULL)
        self.addCleanup(self.web.wait)
        self.addCleanup(self.web.kill)
        wait_for_port(self.port)

    def viewer(self, **headers):
        v = Viewer(self.port, **headers)
        self.addCleanup(v.close)
        return v

    def test_page(self):
        with socket.create_connection(("127.0.0.1", self.port)) as s:
            s.sendall(b"GET / HTTP/1.1\r\nHost: x\r\n\r\n")
            got = b"".join(iter(lambda: s.recv(65536), b""))
        self.assertEqual(got.partition(b"\r\n\r\n")[2], (ROOT / "web/c64_web.html").read_bytes())
        with socket.create_connection(("127.0.0.1", self.port)) as s:
            s.sendall(b"GET /favicon.ico HTTP/1.1\r\nHost: x\r\n\r\n")
            self.assertIn(b" 404 ", s.recv(100))

    def test_handshake(self):
        v = self.viewer()
        accept = base64.b64encode(hashlib.sha1(b"dGhlIHNhbXBsZSBub25jZQ==258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest())
        self.assertIn(b"Sec-WebSocket-Accept: " + accept, v.head)
        v.send(b"hello", kind=9)
        while (got := v.read())[0] != 10:
            pass
        self.assertEqual(got[1], b"hello")
        self.assertTrue(v.texts[0].startswith("palettes ultimate:000000,F7F7F7,"))
        self.assertIn(b" 403 ", self.viewer(Origin="http://elsewhere.example").head)
        others = [self.viewer() for _ in range(3)]
        self.assertTrue(all(b" 101 " in o.head for o in others))
        self.assertIn(b" 503 ", self.viewer().head)

    def test_pictures(self):
        """Noise, runs and small changes, in both sizes, must arrive exactly."""
        rng = random.Random(1)
        for height in 240, 272:
            if height == 272:
                self.setUp(height)
            v = self.viewer()
            still = bytearray(384 * height)
            pictures = [bytes(still), rng.randbytes(384 * height).translate(bytes(i & 15 for i in range(256)))]
            for _ in range(12):
                for _ in range(rng.randrange(1, 60)):
                    at, n = rng.randrange(len(still)), rng.choice((1, 2, 3, 5, 8, 100, 126, 128, 130, 3000))
                    still[at:at + n] = (bytes([rng.randrange(16)]) * n)[:len(still) - at]
                pictures.append(bytes(still))
            for p in pictures:
                self.c64.machine.picture = lambda p=p: p
                v.until(lambda p=p: v.height == height and v.pictures and v.shows() == p)
            v.until(lambda: "state playing" in v.texts)

    def test_rate(self):
        """All pictures of a moving screen, and no more on the way than a slow browser can draw."""
        rows = [bytes(random.Random(i).choices(range(16), k=384)) for i in range(8)]
        sent = 0

        def scroll():
            nonlocal sent
            sent += 1
            return b"".join(rows[(y + sent) % 8] for y in range(240))
        self.c64.machine.picture = scroll
        v = self.viewer()
        v.until(lambda: v.pictures > 5)
        sent_before, before = sent, v.pictures
        v.until(lambda: v.pictures == before + 150)
        self.assertGreater(150 / (sent - sent_before), 0.85)
        v.draws = False
        before = v.pictures
        time.sleep(0.5)
        v.socket.settimeout(0.5)
        with self.assertRaises(TimeoutError):
            while True:
                v.read()
        self.assertLessEqual(v.pictures - before, 2)

    def test_stream_only_while_someone_watches(self):
        log = self.c64.machine.log
        time.sleep(0.5)
        self.assertEqual(log, [])
        v = self.viewer()
        v.until(lambda: v.pictures > 5)
        v.close()
        time.sleep(0.7)
        self.assertEqual(log, ["video on", "video off"])
        v = self.viewer()
        v.until(lambda: v.pictures > 5)
        self.web.send_signal(signal.SIGTERM)
        self.assertEqual(self.web.wait(5), 0)
        time.sleep(0.2)
        self.assertEqual(log, ["video on", "video off"] * 2)

    def test_touch(self):
        tr = self.c64
        v = self.viewer()
        v.until(lambda: v.pictures > 2)
        middle = round(192 / 384 * 65535), round(120 / 240 * 65535)
        begin = time.monotonic()
        v.touch(1, *middle)
        v.touch(0, *middle)
        while len(tr.mouse) < 2 and time.monotonic() < begin + 3:
            time.sleep(0.005)
        self.assertGreater(time.monotonic() - begin, 0.05)       # held long enough to be seen
        down, up = tr.mouse
        self.assertEqual((down[:2], up), (b"\x03\x00", b"\x01" + down[1:]))
        # The middle of the C64's screen: pen X 92 of -6 to 206, line 151 of 22 to 262
        self.assertAlmostEqual(int.from_bytes(down[2:4], "big") / 65535, 98 / 212, places=4)
        self.assertAlmostEqual(int.from_bytes(down[4:6], "big") / 65535, 129 / 240, places=4)

        # However many moves come, the first and the last place count, and the finger comes up at the end
        tr.mouse.clear()
        for i in range(400):
            v.touch(1, 10000 + i * 100, 30000)
        v.touch(0, 49900, 30000)
        time.sleep(1.5)
        xs = [int.from_bytes(m[2:4], "big") for m in tr.mouse]
        self.assertEqual([m[0] for m in tr.mouse], [3] * (len(xs) - 1) + [1])
        self.assertEqual(xs, sorted(xs))
        for x, at in (xs[0], 10000), (xs[-2], 49900), (xs[-1], 49900):
            self.assertAlmostEqual(x / 65535, (12 + (at / 65535 * 384 - 32) / 2 + 6) / 212, places=4)

        # The menu's gesture, as TouchGesture.h wants it
        tr.mouse.clear()
        v.send(b"\2")
        time.sleep(0.8)
        self.assertEqual([m[0] for m in tr.mouse], [3, 3, 3, 1])
        self.assertGreater(int.from_bytes(tr.mouse[0][4:6], "big") / 65535, 0.85)

        # A browser that goes away lets go
        tr.mouse.clear()
        v.touch(1, *middle)
        time.sleep(0.2)
        v.close()
        time.sleep(0.5)
        self.assertEqual([m[0] for m in tr.mouse], [3, 1])
        self.assertEqual(tr.stray, b"")

    def test_problems(self):
        tr = self.c64
        tr.mouse_refusal = b"Busy!\n"
        v = self.viewer()
        v.touch(1, 1, 1)
        v.until(lambda: "problem TeensyROM: Busy!" in v.texts)
        tr.mouse_refusal = b""
        v.touch(0, 1, 1)
        time.sleep(0.5)
        self.assertEqual([m[0] for m in tr.mouse], [3, 1])
        self.assertEqual(tr.stray, b"")

    def test_no_teensyrom(self):
        self.web.kill()
        self.web.wait()
        self.serve(free_port())         # nothing listens there
        v = self.viewer()
        v.touch(1, 1, 1)
        v.until(lambda: "problem Can't reach the TeensyROM" in v.texts)
        v.until(lambda: v.pictures > 2)


if __name__ == "__main__":
    unittest.main()
