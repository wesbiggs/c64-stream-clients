# The protocol

What C64 Touch and the web client speak with a C64. There are two kinds of device:

| | Picture and sound | Touch, mouse, keys |
|---|---|---|
| **Ultimate:** an Ultimate 64 or C64 Ultimate | [Ultimate streams](#picture-and-sound), [started over REST](#start-and-stop-on-an-ultimate) | [`machine:input`](#input-on-an-ultimate) over REST |
| **TeensyROM+** beside a stream server | The same streams, [started on TCP port 64](#start-and-stop-on-a-stream-server) | [TeensyROM commands](#input-on-a-teensyrom) on TCP port 2112 |

A **stream server** is any program that has the C64's picture and sends it in the Ultimate's format. It and the TeensyROM's commands must be reachable at the same address, since the app asks for one address only.

The web client has a server of its own in between, and [another protocol](#between-the-web-page-and-its-server) from there to the browser.

The stream formats and the Ultimate's REST interface are not ours. This page describes the parts that the clients use. The sources are the [stream description of the c64stream plugin](https://github.com/chrisgleissner/c64stream/blob/main/doc/c64/c64u-stream-spec.md), the [Ultimate's OpenAPI description](https://github.com/GideonZ/1541ultimate/blob/master/doc/api/rest_api_openapi_u64.yaml) and the [TeensyROM's ControlComms.md](https://github.com/SensoriumEmbedded/TeensyROM/blob/main/docs/ControlComms.md).

## Which kind of device is it?

1. `GET /v1/info` on HTTP port 80, or the port in the address. JSON with a `product`, or status 403 (it wants its password), means an Ultimate.
2. Otherwise, a TCP connection to port 64 that opens means a stream server.

## Picture and sound

Two UDP streams go to ports that the client picks. Numbers are little-endian. The picture takes about 24 Mbit/s and the sound 1.5 Mbit/s.

### Video: 780 bytes a packet

| Bytes | |
|---|---|
| 0–1 | Packet number, counts up |
| 2–3 | Picture number, counts up |
| 4–5 | Number of the first line in this packet. Bit 15 is set in the last packet of a picture |
| 6–7 | Pixels in a line: 384 |
| 8 | Lines in a packet: 4 |
| 9 | Bits for a pixel: 4 |
| 10–11 | Encoding: 0 |
| 12–779 | Four lines of 192 bytes. Each byte is two pixels, the left one in the low half |

A pixel is a C64 color number from 0 to 15, not a color. The client picks the palette.

A picture has 240 lines on NTSC (about 59.8 pictures a second) or 272 on PAL (about 50.1). Nothing announces which: the last line of the picture tells. The 320x200 screen starts at pixel 32, line 20 on NTSC and line 35 on PAL. C64 pixels aren't square: show them 0.75 as wide as high on NTSC, and 0.9365 on PAL.

What the clients do about losses:

- Lines that don't arrive keep what they had in the picture before.
- A packet with a new picture number ends the picture before, even if its last packet is missing.
- A packet that is up to 8 pictures old was overtaken, and is dropped. A larger step back is a stream that started again.

### Audio: 770 bytes a packet

| Bytes | |
|---|---|
| 0–1 | Packet number, counts up |
| 2–769 | 192 samples: left and right, signed 16 bits each |

The rate is 47940 Hz on NTSC and 47983 Hz on PAL. It follows the C64's clock, so a player has to adapt. The app stretches the sound by up to 1% to keep its buffer, normally 50 ms, filled evenly.

### Start and stop on a stream server

Commands on TCP port 64, the older interface of the Ultimate. Nothing is answered.

| | Bytes |
|---|---|
| Start | `20 FF` (video) or `21 FF` (audio), length of the rest (2 bytes), duration (2 bytes, 0: without end), then the destination as text, `192.168.0.20:21000` |
| Stop | `30 FF` (video) or `31 FF` (audio), `00 00` |

For a stream server that should work with these clients:

- **Send only to the address that asks.** Otherwise anyone could aim the stream at others. The clients always name their own address.
- **Send from the address that was asked.** The web client's server drops packets from elsewhere.
- **Serve more than one receiver** if you can, one for each address, and let a stop end only the stream to the address it comes from.
- **Stop when nobody receives** (ICMP "port unreachable"), because a client can vanish without a goodbye.

### Start and stop on an Ultimate

```
PUT /v1/streams/video:start?ip=192.168.0.20:21000
PUT /v1/streams/audio:start?ip=192.168.0.20:21001
PUT /v1/streams/video:stop
PUT /v1/streams/audio:stop
```

If it has a network password, every request needs it in the header `X-Password`. The Ultimate streams over its Ethernet port only, and to one receiver at a time.

### When the picture stops

After 1.5 seconds without a picture, the clients ask again, and then every 4 seconds. If an Ultimate's picture stops three times within 20 seconds of its start, another program probably takes it, and the app stops asking.

## Input on a TeensyROM

Commands on TCP port 2112, the TeensyROM's own. It can also be a program that passes them on, for example over USB serial. Tokens are two bytes, `64` and the command. Addresses, lengths and coordinates have the high byte first.

| Command | Sent | Answer |
|---|---|---|
| **MouseInput** | `64 F7`, wait for the answer, then [7 bytes](#mouseinput) | Ack, then another ack |
| **Read memory** | `64 FD`, address, length | Ack, then the bytes |
| **Write memory** | `64 FB`, address, length, the bytes | Ack |
| **Reset** | `64 EE` | A line of text |

An ack is `CC 64`. A refusal is `7F 9B` and a line of text that says why; the connection stays usable. After anything else, or a text with `Timeout!`, the clients close the connection and open another.

> MouseInput isn't in the TeensyROM's official firmware as of January 2027, so touch needs firmware built from a branch that has it, such as [`feat/lightpen-dma` in this fork](https://github.com/wesbiggs/TeensyROM/blob/feat/lightpen-dma/docs/ControlComms.md). The other commands need a TeensyROM+.

### MouseInput

| Byte | |
|---|---|
| 0 | Flags. Bit 0: the coordinates are a place, for touch. Bit 1, with bit 0: the finger is down. 0: the coordinates are a movement, for a mouse |
| 1 | Mouse buttons. Bit 0: left, bit 1: right |
| 2–3 | X |
| 4–5 | Y |
| 6 | 0 |

So a touch is flags 3 for finger down and each movement, then flags 1 at the last place.

**Send the 7 bytes only after the first ack.** Firmware without the command would take them for other commands.

**A place** goes from 0 to 65535 over what the TeensyROM takes for the visible frame, in the units of the VIC's light pen registers:

| | 0 | 65535 | The 320x200 screen starts at |
|---|---|---|---|
| X, light pen position (2 pixels a step) | -6 | 206 (NTSC), 198 (PAL) | 12 |
| Y, raster line | 22 (NTSC), 16 (PAL) | 262 (NTSC), 299 (PAL) | 51 |

For the pixel (x, y) of the streamed NTSC picture:

```
X = ((12 + (x - 32) / 2) + 6) / 212 * 65535
Y = ((51 + y - 20) - 22) / 240 * 65535
```

The middle of the screen, pixel (192, 120), is X 30295 and Y 35225.

**A movement** is signed. The firmware divides it by a setting, normally 4, so the app multiplies C64 pixels by 4.

**Back to the menu** is the firmware's own gesture, a swipe up from the bottom border. The clients send finger down at Y 63000, 48000 and 32768, and then up, all at X 32768.

### Keys

The TeensyROM can't press keys. The app types into the KERNAL's keyboard buffer instead: it reads the count at `$C6`, and while that is under 10, writes the PETSCII code to `$0277` + count and then the count + 1 to `$C6`. This reaches BASIC and programs that read keys through the KERNAL, but not most games, and not RUN/STOP or RESTORE.

There is no joystick: its lines aren't on the cartridge port.

## Input on an Ultimate

`POST /v1/machine:input` takes a list of events, which the Ultimate carries out in order:

```json
{"events": [
  {"kind": "mouse", "path": [[-127, -84], [-127, -85], [-127, -85]]},
  {"kind": "mouse", "path": [[100, 50]]},
  {"kind": "mouse", "inputs": ["left"], "transition": "press"},
  {"kind": "joystick", "port": 2, "inputs": ["up", "fire"], "transition": "press"},
  {"kind": "keyboard", "inputs": ["left_shift", "2"], "transition": "press"},
  {"kind": "keyboard", "inputs": ["restore"], "transition": "tap"},
  {"kind": "release_all"}
]}
```

- `transition` is `press`, `release` or `tap`. What is pressed stays pressed until it is released.
- A step of a mouse's `path` is at most 127 each way.
- `restore` can only be tapped, alone in its event.

It needs Ultimate 64 firmware 3.15 or C64 Ultimate firmware 1.2, and 1.2.1 there for the mouse. `GET /v1/machine:input` with status 404 or 501 means that the firmware is older. Then the app types [through the KERNAL](#keys), with these:

```
GET /v1/machine:readmem?address=00C6&length=1
PUT /v1/machine:writemem?address=0277&data=41
```

**Touch** has to go through a 1351 mouse, which knows only steps. So the app pushes the pointer 381 pixels left and 254 up, into the corner, then moves it to the finger, and presses the left button. After that it knows where the pointer is. After 20 seconds without a touch it starts from the corner again, since the program may have moved the pointer. Programs that speed the mouse up will miss.

**Reset and menu** are `PUT /v1/machine:reset` and `PUT /v1/machine:menu_button`.

## Timing

- **Hold a press for at least 60 ms.** Programs look at the mouse, the light pen and the keys about once a picture.
- **One command at a time.** While one is on its way, further movement is added up, and only the latest place is sent next. The first place of a touch and its end are never skipped.
- **Let go at the end.** When a client closes or goes to the background, it releases what it holds.

## Between the web page and its server

Plain HTTP and a WebSocket on one port, normally 8064. The server talks to the C64 as above. It asks for the picture only while a browser is connected. Numbers have the high byte first here.

`GET /` is the page. A WebSocket handshake on the same path starts the connection. The server refuses it with 403 when the `Origin` is another site, and with 503 when four browsers are connected already.

### From the server, as text

| | |
|---|---|
| `palettes NAME:RRGGBB,...;NAME:...` | Once, at the start: 16 colors for each palette |
| `state playing`, `state waiting`, `state failed` | There is a picture; none comes; the stream server doesn't answer |
| `problem WORDS` | A touch didn't work, in words for the user |

### From the server, as binary: a picture

Two bytes of height, 240 or 272. Then operations, which change the last picture into this one from its first byte on. The picture is packed as in the [video stream](#video-780-bytes-a-packet), 192 bytes a line, and is all 0 when the connection starts.

An operation starts with a byte. The high two bits are its kind, and the low six its length minus 1. If those are 63, the length is in the next two bytes.

| Kind | |
|---|---|
| 0 | These bytes stay as they are |
| 1 | The bytes follow |
| 2 | One byte follows, which fills the length |

What the operations don't reach stays as it is.

### From the browser, as binary

| Bytes | |
|---|---|
| `00` | A picture has been drawn |
| `01`, down (0 or 1), X (2 bytes), Y (2 bytes) | A touch. 0 to 65535 over the whole picture, with its borders |
| `02` | Back to the TeensyROM's menu |

The server sends at most two pictures that haven't been drawn yet. So a slow browser gets fewer pictures instead of late ones. A browser that doesn't draw for 15 seconds is disconnected.

## Security

None of this is encrypted, and only an Ultimate can have a password. Whoever reaches these ports can watch and control the C64. Use it on a network you trust.
