# C64 stream clients

See a real Commodore 64 on an iPad, an iPhone or in a web browser, and use the device as its touch screen.

![The web client with the stand-in's picture: the C64's 16 colors, a grid, and a pointer where the last touch was](docs/web-client.png)

| | [C64 Touch](docs/ios-app.md), for iPad and iPhone | [Web client](docs/web-client.md) |
|---|---|---|
| Runs on | iOS and iPadOS 17 or newer | Browsers, also as old as Safari on iOS 9 |
| Picture | Yes | Yes |
| Sound | Yes | Not yet |
| Ultimate 64, C64 Ultimate | Yes | Not yet |
| TeensyROM+ with a stream server | Yes | Yes |
| Touch | Yes | Yes |
| Trackpad, keyboard, joystick | Yes | No |

**State (January 2027):** both are tested in simulators, in Chromium and against stand-ins. They have not run on real hardware yet.

**[The protocol](docs/protocol.md)** describes what the clients speak, for anyone who wants to write another client or a server that works with these.

> **Only use this on a network you trust.** The streams aren't encrypted, and whoever reaches the C64's ports can control it.

## What is here

| | |
|---|---|
| `ios/C64Link` | Swift package without dependencies: the streams, the sound and the input. Also runs on Linux, with the tool `c64link` |
| `ios/C64Touch` | The app: SwiftUI, and Metal for the picture |
| `web/` | The page, and its server in C |
| `tools/` | Stand-ins for an Ultimate and for a TeensyROM+ with a stream server |

## Tests

```
swift test --package-path ios/C64Link   # Mac or Linux
python3 tests/test_ios_link.py          # the app's network code against the stand-ins; needs Swift
python3 tests/test_web.py               # the web client's server; needs gcc
```

GitHub also runs the app in an iPad and an iPhone simulator when `ios/` changes.

## Related projects

[C64 Ultimate Toolbox](https://github.com/amiantos/c64-ultimate-toolbox) is an open source viewer for the Mac. Its way of using the Ultimate's input was a guide, but no code was taken from it. [c64stream](https://github.com/chrisgleissner/c64stream) brings the same streams into OBS.

## License

[MIT](LICENSE)
