# iPad and iPhone app

C64 Touch shows the C64's picture on an iPad or iPhone, plays its sound, and sends your fingers and keys back. It works with a [TeensyROM+](https://github.com/SensoriumEmbedded/TeensyROM) beside a stream server, and with an Ultimate 64 or C64 Ultimate.

**State (January 2027):** tested in iPad and iPhone simulators and against stand-ins, not on real hardware yet.

## What works with which device

| | TeensyROM+ | Ultimate |
|---|---|---|
| Picture and sound | Yes | Yes, while the Ultimate is on Ethernet |
| **Touch** | A real touch screen: TeensyROM menu, GEOS, Minesweeper, light pen programs | Moves a 1351 mouse to your finger and presses its button |
| **Trackpad** | Programs with the TeensyROM's USB mouse driver, such as GEOS | Programs that use a 1351 mouse in port 1 |
| **Joystick** | No: the joystick lines aren't on the cartridge port | Yes, port 1 or 2 |
| **Keyboard** | Programs that read keys through the KERNAL, such as BASIC. Not games, RUN/STOP or RESTORE | All keys, and they can be held |
| Reset and menu | Yes | Yes |

What each side needs:

- **TeensyROM+:** firmware with [MouseInput](protocol.md#mouseinput) for touch and trackpad, which the official one doesn't have as of January 2027. [This fork's `feat/lightpen-dma`](https://github.com/wesbiggs/TeensyROM/blob/feat/lightpen-dma/docs/ControlComms.md) has it. Its TCP listener must be on.
- **Stream server:** a program that has the C64's picture and sends it [as the protocol describes](protocol.md#start-and-stop-on-a-stream-server). The app has one address for both, so the TeensyROM's commands must be reachable there too, on TCP port 2112.
- **Ultimate:** Web Remote Control Service on, in its Network Services menu. Firmware 1.2 (C64 Ultimate) or 3.15 (Ultimate 64) for the joystick and real keys, and 1.2.1 for touch and trackpad on a C64 Ultimate. With older firmware, keys are typed through the KERNAL. The Ultimate sends to one receiver at a time.

The iPad needs good WiFi: the stream takes about 24 Mbit/s without pauses. Use 5 GHz.

The app needs iOS or iPadOS 17. For older ones there is [the web client](web-client.md).

## Install it

You need a Mac with Xcode 16 or newer, and an Apple ID. A free one is enough, but then the app has to be installed again every 7 days.

1. Open `ios/C64Touch.xcodeproj`.
2. Select the project, then the target **C64Touch**, and choose your **Team** under **Signing & Capabilities**. If Xcode says that the identifier is taken, change **Bundle Identifier**.
3. Connect the iPad or iPhone, select it at the top of the window, and press Run. The first time, iOS asks you to turn on Developer Mode, and to trust your Apple ID under Settings > General > VPN & Device Management.
4. In the app, tap **Find devices**, or **Add by address** (`c64.local`, for example). Allow access to the local network when iOS asks.

## Use it

The buttons, from the left or the top: back to the devices, what fingers do, keyboard, picture (borders, scan lines, colors), sound, and the C64's menu and reset.

- **Touch, on the TeensyROM's menu:** tap a line to highlight it and again to open it. Swipe left or right to turn the page. Swipe up from the bottom border to go back to the menu from a program, or use the button.
- **Touch, on an Ultimate:** the app can't know where the program's pointer is. So the first touch, and the first after 20 seconds, pushes the pointer into the top left corner and then moves it to your finger. A program that speeds its mouse up will miss. Use Trackpad there.
- **Trackpad:** move with one finger, tap to click, tap with two fingers for the right button. Tap and then drag at once to hold the button.
- **Keyboard:** SHIFT, C= and CTRL stay down until the next key. A keyboard that is connected to the iPad works too: Esc is RUN/STOP, Page Up is RESTORE, and Option is C=.

If touches land beside your finger on the TeensyROM, a saved touch calibration for another screen is the likely cause. Calibrate again with the iPad: Utilities > Light Pen Setup on the TeensyROM, press **C** on the C64, and touch the yellow cross in the app at both places.

## Try the connection from a Mac or Linux

The same code runs in a terminal. This shows whether a problem is in the app or on the way:

```
cd ios/C64Link
swift run c64link find c64.local
swift run c64link watch c64.local 10 picture.ppm
swift run c64link do c64.local touch:192:120 type:LIST key:return
```

`watch` counts the pictures of 10 seconds (about 598 on NTSC) and saves the last one. `do` lists its actions when you give it a wrong one.

## How it works

- **`ios/C64Link`** holds everything but the screens: the stream, evening out the sound, the TeensyROM's and the Ultimate's input. It has no dependencies.
- **`ios/C64Touch`** is the app: SwiftUI, and Metal for the picture.
- **The stream** is the Ultimate's format, a color number for each pixel, so the app picks the colors and draws sharp pixels. The app asks a stream server on TCP port 64, and the Ultimate through its web API.
- **Touches** go to the TeensyROM on port 2112 as MouseInput (`64 F7`), or to the Ultimate as `machine:input`. While one is on its way, further movement is added up.

[The protocol](protocol.md) has the details.

> **Only use this on a network you trust.** The stream and the TeensyROM have no password.

## Without a C64

`tools/fake_ultimate.py` is a stand-in for an Ultimate: run it on a computer, and add that computer's address with `:8064` in the app. `tools/fake_teensyrom.py` is one for a TeensyROM+ with a stream server; it needs `sudo` on Linux, for port 64.

## Tests

```
swift test --package-path ios/C64Link   # Mac or Linux
python3 tests/test_ios_link.py          # against the stand-ins; needs Swift
```

GitHub runs the app in an iPad and an iPhone simulator, against the stand-in for an Ultimate.
