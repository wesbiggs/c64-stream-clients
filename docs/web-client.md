# The web client

Shows the C64's picture in a browser and sends your touches back to a TeensyROM+. It is for devices that [the iOS app](ios-app.md) doesn't run on, such as an iPad that stays on iOS 9.3, and there is nothing to install on them.

**State (January 2027):** an experiment. Tested in Chromium and against stand-ins, not on an old iPad yet. It has no sound, and it doesn't work with an Ultimate.

It has two parts: the page, and a small server that gets the picture from the C64's stream server and hands it on. The server can run on any Linux computer, best on the one with the stream server.

## Try it

On the computer that will serve the page, in this repository's folder:

```
gcc -O2 -o c64_web web/c64_web.c -lpthread
./c64_web
```

If the stream server or the TeensyROM+ is elsewhere, add `--stream ADDRESS` and `--tr ADDRESS`. Touch needs a TeensyROM+ with [MouseInput](protocol.md#mouseinput) in its firmware.

Then open `http://ADDRESS:8064/` in the iPad's browser. For the full screen, tap Share > Add to Home Screen, and start it from there. To keep the iPad from going dark, set Settings > General > Auto-Lock to Never.

- **Touch:** on the TeensyROM's menu, tap a line to highlight it and again to open it.
- **Menu** goes back to the TeensyROM's menu. The running program ends.
- **Borders** hides most of the border, for a larger screen. **Colors** changes the palette.
- **The small text** tells how well it goes: pictures a second (60 is all of them on NTSC, 50 on PAL), the network load, and how long the browser works on a picture. "WebGL" means that the graphics chip helps; add `?plain` to the address to try without.

> **Only use this on a network you trust.** The page has no password, and whoever opens it can control the C64.

## Run it as a service

```
sudo install c64_web /usr/local/bin/
sudo install -m 644 web/c64-web.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now c64-web
```

Options go into `/etc/default/c64-web`, as `OPTIONS=--stream ADDRESS`.

## How it works

- **Only changes are sent,** over a WebSocket: a still screen costs next to nothing, and text that scrolls over the whole screen in every picture came to 16 Mbit/s.
- **A slow browser gets fewer pictures, not late ones.** See [the protocol](protocol.md#between-the-web-page-and-its-server).
- **`web/c64_web.html`** is the page. It is built into the program, so build it again after a change. It must stay in ECMAScript 5 for Safari 9.

## Without a C64

```
python3 tools/fake_teensyrom.py --stream-port 6400 --tr-port 2113 &
./c64_web --stream-port 6400 --tr-port 2113
```

The stand-in shows a made-up picture with a pointer where you touched last.
