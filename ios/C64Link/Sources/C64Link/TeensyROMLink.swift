import Foundation

/// Input for a C64 with a TeensyROM+, through its TCP command port or a program that passes the commands on.
///
/// Protocol: docs/protocol.md
public final class TeensyROMLink: InputLink {
    private static let ack: [UInt8] = [0xCC, 0x64], fail: [UInt8] = [0x7F, 0x9B]

    private let host: String, port: UInt16
    private let pal: () -> Bool
    private var connection: TCPConnection?
    private var pressedAt = Date.distantPast
    private var touching = false
    private var place: (x: UInt16, y: UInt16) = (0, 0)
    private var buttons: UInt8 = 0
    private var rest = (x: 0.0, y: 0.0)

    /// The firmware divides mouse movement by a setting, normally 4.
    public static let mouseDivider = 4.0

    /// `isPAL` says which picture the touches are on.
    public init(host: String, port: UInt16 = 2112, isPAL: @escaping () -> Bool) {
        self.host = host
        self.port = port
        pal = isPAL
        super.init()
        start(name: "TeensyROM input")
    }

    override func begin() { onAbilities?(InputAbilities(joystick: false, realKeys: false)) }

    override func end() { connection = nil }

    override func perform(_ action: InputAction) throws {
        switch action {
        case let .touch(down, x, y):
            let to = PictureGeometry(isPAL: pal(), showsBorders: true).teensyROM(x: x, y: y)
            try touch(down, to.x, to.y)
        case let .move(dx, dy):
            rest.x += dx * Self.mouseDivider
            rest.y += dy * Self.mouseDivider
            let x = Int16(max(-32767, min(32767, rest.x.rounded(.towardZero))))
            let y = Int16(max(-32767, min(32767, rest.y.rounded(.towardZero))))
            rest.x -= Double(x)
            rest.y -= Double(y)
            if x != 0 || y != 0 { try mouse(flags: 0, UInt16(bitPattern: x), UInt16(bitPattern: y)) }
        case let .button(button, down):
            let bit: UInt8 = button == .left ? 1 : 2
            if !down { holdLongEnough() }
            buttons = down ? buttons | bit : buttons & ~bit
            if down { pressedAt = Date() }
            try mouse(flags: 0, 0, 0)
        case .joystick:
            throw LinkError("The TeensyROM can't act as a joystick")
        case let .key(key, modifiers, down):
            guard down, !key.isModifier else { return }
            guard let character = key.petscii(with: modifiers) else { throw LinkError("The TeensyROM can't press this key") }
            try KernalTyper(read: readMemory, write: writeMemory).type(character)
        case .reset:
            // Answered with a line of text, and the connection may drop while the TeensyROM restarts
            let link = try connected()
            try link.write([0x64, 0xEE])
            Thread.sleep(forTimeInterval: 0.3)
            connection = nil
        case .menu:
            // The firmware's own gesture, a swipe up from the bottom border
            try touch(true, 32768, 63000)
            try touch(true, 32768, 48000)
            try touch(true, 32768, 32768)
            try touch(false, 32768, 32768)
        case .releaseAll:
            guard touching || buttons != 0 else { return }
            if touching { try touch(false, place.x, place.y) }
            if buttons != 0 {
                buttons = 0
                try mouse(flags: 0, 0, 0)
            }
        }
    }

    private func holdLongEnough() {
        let left = Self.shortestPress - Date().timeIntervalSince(pressedAt)
        if left > 0 { Thread.sleep(forTimeInterval: left) }
    }

    private func touch(_ down: Bool, _ x: UInt16, _ y: UInt16) throws {
        if down && !touching { pressedAt = Date() }
        if !down { holdLongEnough() }
        touching = down
        place = (x, y)
        try mouse(flags: down ? 3 : 1, x, y)
    }

    // MARK: - Commands

    /// An answer that says no leaves the connection in step; anything else doesn't, so the next command gets a new one.
    private func command<T>(_ body: (TCPConnection) throws -> T) throws -> T {
        let link = try connected()
        do {
            return try body(link)
        } catch let refusal as Refusal {
            throw LinkError(refusal.message)
        } catch {
            connection = nil
            throw error
        }
    }

    private struct Refusal: Error { let message: String }

    private func connected() throws -> TCPConnection {
        if let connection { return connection }
        let new = try TCPConnection(host: host, port: port)
        connection = new
        return new
    }

    private func reply(_ link: TCPConnection, timeout: TimeInterval = 7) throws {
        let token = try link.read(2, timeout: timeout)
        if token == Self.ack { return }
        guard token == Self.fail else {
            throw LinkError(token == Array("Un".utf8) ? "This TeensyROM firmware doesn't have touch and mouse input" : "The TeensyROM's answer was out of step")
        }
        var text: [UInt8] = []
        while text.last != 10, text.count < 200, let byte = try? link.read(1, timeout: 0.3) { text += byte }
        let line = String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if line.contains("Timeout!") { throw LinkError("The TeensyROM missed part of a command") } // so start over
        throw Refusal(message: Self.explain(line))
    }

    private static func explain(_ line: String) -> String {
        if line.contains("No USB mouse") { return "This program runs without the TeensyROM's USB mouse. Set Special IO to USB Mouse In, or use Touch." }
        if line.contains("Busy") { return "The TeensyROM is busy with a program that can't be controlled" }
        return line.isEmpty ? "The TeensyROM refused" : "TeensyROM: \(line)"
    }

    /// Nothing goes after the token until the first answer: firmware without the command would take it for others.
    private func mouse(flags: UInt8, _ x: UInt16, _ y: UInt16) throws {
        try command { link in
            try link.write([0x64, 0xF7])
            try reply(link)
            try link.write([flags, buttons, UInt8(x >> 8), UInt8(x & 0xFF), UInt8(y >> 8), UInt8(y & 0xFF), 0])
            try reply(link)
        }
    }

    private func readMemory(_ address: UInt16, _ count: Int) throws -> [UInt8] {
        try command { link in
            try link.write([0x64, 0xFD, UInt8(address >> 8), UInt8(address & 0xFF), UInt8(count >> 8), UInt8(count & 0xFF)])
            try reply(link)
            return try link.read(count, timeout: 7)
        }
    }

    private func writeMemory(_ address: UInt16, _ bytes: [UInt8]) throws {
        try command { link in
            try link.write([0x64, 0xFB, UInt8(address >> 8), UInt8(address & 0xFF), UInt8(bytes.count >> 8), UInt8(bytes.count & 0xFF)] + bytes)
            try reply(link)
        }
    }
}
