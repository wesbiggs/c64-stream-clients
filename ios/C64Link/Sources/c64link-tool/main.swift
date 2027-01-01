// Tries the app's receiver and input from a terminal, on a Mac or Linux. See docs/ios-app.md.
import C64Link
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let usage = """
usage: c64link find ADDRESS
       c64link watch ADDRESS SECONDS [PICTURE.ppm]
       c64link do ADDRESS ACTION...
actions, in order: touch:X:Y  drag:X:Y:X:Y  move:DX:DY  click  rightclick  key:NAME[+MODIFIER...]  type:TEXT
                   joy:PORT:up+fire (joy:PORT: lets go)  wait:SECONDS  menu  reset
X and Y are pixels of the 384x240 (PAL: 272) picture. C64LINK_PASSWORD holds the Ultimate's password.
"""
var arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2 else { fail(usage) }
let command = arguments.removeFirst(), address = arguments.removeFirst()
let environment = ProcessInfo.processInfo.environment
let password = environment["C64LINK_PASSWORD"] ?? ""
let streamPort = environment["C64LINK_STREAM_PORT"].flatMap { UInt16($0) } ?? 64 // for tests

let found: (kind: Device.Kind, name: String)
do { found = try Discovery.kind(of: address, password: password, streamPort: streamPort) } catch { fail(error.localizedDescription) }
let device = Device(name: found.name, address: address, kind: found.kind, password: password)

switch command {
case "find":
    print("\(found.kind.rawValue) \(found.name)")

case "watch":
    guard let seconds = arguments.first.flatMap(Double.init) else { fail(usage) }
    let lock = NSLock()
    var count = 0, last: Picture?
    let session = StreamSession(device: device, streamPort: streamPort) { picture in
        lock.withLock {
            count += 1
            last = picture
        }
    }
    session.onState = { print($0) }
    session.start()
    // Takes the sound as a sound card would
    var left = [Float](repeating: 0, count: 480), right = left, loudest: Float = 0, silent = 0
    let end = Date().addingTimeInterval(seconds)
    var next = Date()
    while Date() < end {
        next += 0.01
        Thread.sleep(until: next)
        session.sound.take(into: &left, &right, count: 480, rate: 48000)
        let peak = left.map(abs).max()!
        loudest = max(loudest, peak)
        if peak == 0 { silent += 1 }
    }
    session.stop()
    Thread.sleep(forTimeInterval: 0.5)
    lock.withLock {
        print("pictures \(count) height \(last?.height ?? 0) sound \(loudest) silent \(silent)")
        if arguments.count > 1, let last {
            var ppm = Data("P6 \(Picture.width) \(last.height) 255\n".utf8)
            for p in last.pixels {
                let color = Palette.all[0].colors[Int(p)]
                ppm.append(contentsOf: [UInt8(color >> 16), UInt8(color >> 8 & 255), UInt8(color & 255)])
            }
            try? ppm.write(to: URL(fileURLWithPath: arguments[1]))
        }
    }

case "do":
    let link = device.input(isPAL: { environment["C64LINK_PAL"] != nil })
    link.onProblem = { if let problem = $0 { print("problem: \(problem)") } }
    for action in arguments {
        let parts = action.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let rest = parts.count > 1 ? parts[1] : "", n = rest.split(separator: ":").compactMap { Double($0) }
        switch parts[0] {
        case "touch" where n.count == 2:
            link.touch(down: true, x: n[0], y: n[1])
            link.touch(down: false, x: n[0], y: n[1])
        case "drag" where n.count == 4:
            for i in 0 ... 10 {
                let part = Double(i) / 10
                link.touch(down: true, x: n[0] + (n[2] - n[0]) * part, y: n[1] + (n[3] - n[1]) * part)
                Thread.sleep(forTimeInterval: 0.016)
            }
            link.touch(down: false, x: n[2], y: n[3])
        case "move" where n.count == 2: link.move(dx: n[0], dy: n[1])
        case "click", "rightclick":
            let button: MouseButton = parts[0] == "click" ? .left : .right
            link.button(button, down: true)
            link.button(button, down: false)
        case "key":
            let names = rest.split(separator: "+").compactMap { C64Key(rawValue: String($0)) }
            guard let key = names.first else { fail("unknown key in \(action)") }
            link.key(key, modifiers: Set(names.dropFirst()), down: true)
            link.key(key, down: false)
        case "type":
            for character in rest {
                guard let (key, shift) = C64Key.forCharacter(character) else { fail("the C64 has no \(character)") }
                link.key(key, modifiers: shift ? [.leftShift] : [], down: true)
                link.key(key, down: false)
            }
        case "joy":
            let halves = rest.split(separator: ":", omittingEmptySubsequences: false)
            guard halves.count == 2, let port = Int(halves[0]) else { fail(usage) }
            link.joystick(port: port, held: Set(halves[1].split(separator: "+").compactMap { JoystickInput(rawValue: String($0)) }))
        case "wait" where n.count == 1: Thread.sleep(forTimeInterval: n[0])
        case "menu": link.menu()
        case "reset": link.reset()
        default: fail(usage)
        }
    }
    link.stop()
    if !link.finish(timeout: 30) { fail("the device took too long") }

default: fail(usage)
}
