#!/usr/bin/env python3
"""The iOS app's receiver and input against stand-ins for both kinds of device. Needs Swift; no Mac, no hardware."""
import json
import os
import pathlib
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
sys.dont_write_bytecode = True
from fake_teensyrom import FakeTeensyROM  # noqa: E402


def wait_for_port(port, host="127.0.0.1"):
    for _ in range(200):
        try:
            return socket.create_connection((host, port), timeout=1).close()
        except OSError:
            time.sleep(0.05)
    raise AssertionError(f"nothing listens on port {port}")


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class LinkTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.tmp.cleanup)
        cls.dir = pathlib.Path(cls.tmp.name)
        package = ["swift", "build", "--package-path", str(ROOT / "ios/C64Link"), "--product", "c64link"]
        subprocess.run(package, check=True, stdout=subprocess.DEVNULL)
        where = subprocess.run([*package, "--show-bin-path"], check=True, capture_output=True, text=True).stdout.strip()
        cls.tool = pathlib.Path(where) / "c64link"

    def spawn(self, *args):
        p = subprocess.Popen([str(a) for a in args], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.addCleanup(p.wait)
        self.addCleanup(p.kill)
        return p

    def link(self, *args, **env):
        run = subprocess.run([self.tool, *args], capture_output=True, text=True, timeout=60, env={**os.environ, **env})
        self.assertEqual(run.returncode, 0, run.stderr)
        return run.stdout

    # --- the Ultimate ---

    def ultimate(self, *options):
        port = free_port()
        self.spawn(sys.executable, ROOT / "tools/fake_ultimate.py", "--bind", "127.0.0.1", "--port", port, *options)
        wait_for_port(port)
        self.at = f"127.0.0.1:{port}"

    def told(self):
        with urllib.request.urlopen(f"http://{self.at}/test") as r:
            return json.load(r)

    def test_ultimate_input(self):
        self.ultimate()
        self.assertEqual(self.link("find", self.at), "ultimate stand-in\n")
        out = self.link("do", self.at, "touch:132:70", "drag:42:30:92:50", "move:10:-5", "click", "rightclick",
                        "joy:2:up+fire", "joy:2:up", "joy:2:", "type:Hi", "key:restore+run_stop", "key:q+commodore", "menu", "reset")
        self.assertEqual(out, "")
        self.assertEqual(self.told()["log"], [
            "mouse press left at 100,50", "mouse release left at 100,50",
            "mouse press left at 10,10", "mouse release left at 60,30",
            "mouse press left at 70,25", "mouse release left at 70,25",
            "mouse press right at 70,25", "mouse release right at 70,25",
            "joystick press fire+up port 2", "joystick release fire port 2", "joystick release up port 2",
            "keyboard press left_shift+h", "keyboard release h+left_shift", "keyboard press i", "keyboard release i",
            "keyboard press run_stop", "keyboard tap restore", "keyboard release run_stop",
            "keyboard press commodore+q", "keyboard release q+commodore",
            "menu_button", "reset", "release all"])

    def test_ultimate_lets_go_at_the_end(self):
        self.ultimate()
        self.link("do", self.at, "joy:1:left")
        told = self.told()
        self.assertEqual(told["joysticks"][0]["inputs"], [])
        self.assertEqual(told["log"][-1], "release all")

    def test_old_ultimate_types_through_the_kernal(self):
        self.ultimate("--old")
        out = self.link("do", self.at, "type:list", "touch:100:100")
        self.assertIn("doesn't take touches", out)
        with urllib.request.urlopen(f"http://{self.at}/v1/machine:readmem?address=0277&length=4") as r:
            self.assertEqual(r.read(), b"LIST")

    def test_password(self):
        self.ultimate("--password", "secret")
        self.assertIn("password", self.link("do", self.at, "click"))
        self.assertEqual(self.link("do", self.at, "click", C64LINK_PASSWORD="secret"), "")

    def test_ultimate_stream(self):
        for options, height, rate in ((), 240, 59.8), (("--pal",), 272, 50.1):
            with self.subTest(height=height):
                self.ultimate(*options)
                self.watch(self.at, height, rate)
                self.assertEqual(self.told()["streams"], [])       # stopped at the end
                pixels = (self.dir / "shot.ppm").read_bytes()[-384 * height * 3:]
                top = {240: 20, 272: 35}[height]
                bars = [pixels[(top * 384 + 32 + x) * 3:][:3].hex() for x in (30, 310)]
                self.assertEqual(bars, ["f7f7f7", "b2b2b2"])

    def watch(self, address, height, rate, **env):
        out = self.link("watch", address, "4", str(self.dir / "shot.ppm"), **env)
        self.assertIn("playing\n", out)
        words = out.splitlines()[-1].split()
        got = dict(zip(words[::2], map(float, words[1::2])))
        self.assertEqual(got["height"], height)
        self.assertGreater(got["pictures"], 3 * rate, out)
        self.assertLess(got["pictures"], 4.2 * rate, out)
        return got

    # --- a TeensyROM+ with a stream server ---

    def teensyrom(self, **options):
        c64 = FakeTeensyROM(**options)
        self.addCleanup(c64.close)
        return c64, {"C64LINK_STREAM_PORT": str(c64.stream_port)}

    def test_teensyrom_stream(self):
        for pal, height, rate in (False, 240, 59.8), (True, 272, 50.1):
            with self.subTest(height=height):
                c64, env = self.teensyrom(pal=pal)
                got = self.watch("127.0.0.1", height, rate, **env)
                self.assertAlmostEqual(got["sound"], 3000 / 32768, delta=0.01)
                self.assertEqual(c64.machine.streams, {})        # stopped at the end
                self.assertEqual((self.dir / "shot.ppm").read_bytes()[-3:].hex(), "6d6aef")

    def test_teensyrom_input(self):
        """On the TeensyROM's real port, since the app knows no other."""
        with socket.socket() as probe:
            if probe.connect_ex(("127.0.0.1", 2112)) == 0:
                self.skipTest("something already listens on port 2112")
        tr, env = self.teensyrom(tr_port=2112)
        self.assertEqual(self.link("find", "127.0.0.1", **env), "teensyrom TeensyROM+\n")

        self.assertEqual(self.link("do", "127.0.0.1", "touch:192:120", "move:3:-2", "click", "type:Run", "key:return", **env), "")
        self.assertEqual(tr.memory[0x277:0x27B], b"\xd2UN\r")
        self.assertEqual(tr.memory[0xC6], 4)
        down, up, move, press, release = tr.mouse
        self.assertEqual(down[:2], b"\x03\x00")
        self.assertEqual(up, b"\x01" + down[1:])
        # The middle of the C64's screen: pen X 92 of -6 to 206, line 151 of 22 to 262
        self.assertAlmostEqual(int.from_bytes(down[2:4], "big") / 65535, 98 / 212, places=4)
        self.assertAlmostEqual(int.from_bytes(down[4:6], "big") / 65535, 129 / 240, places=4)
        self.assertEqual(move, b"\0\0" + (12).to_bytes(2, "big") + (-8).to_bytes(2, "big", signed=True) + b"\0")
        self.assertEqual((press, release), (b"\0\1\0\0\0\0\0", bytes(7)))

        tr.mouse.clear()
        self.link("do", "127.0.0.1", "menu", **env)
        ys = [int.from_bytes(m[4:6], "big") / 65535 for m in tr.mouse]
        self.assertEqual([m[0] for m in tr.mouse], [3, 3, 3, 1])
        self.assertGreater(ys[0], 0.85)           # as TouchGesture.h wants it
        self.assertGreater(ys[0] - ys[-1], 0.25)

        tr.mouse_refusal = b"No USB mouse under this Special IO\r\n"
        out = self.link("do", "127.0.0.1", "move:1:1", "wait:0.5", "joy:2:up", **env)
        self.assertIn("without the TeensyROM's USB mouse", out)
        self.assertIn("can't act as a joystick", out)
        self.link("do", "127.0.0.1", "reset", **env)
        self.assertEqual(tr.commands[-1], 0x64EE)
        self.assertEqual(tr.stray, b"")


if __name__ == "__main__":
    unittest.main()
