import Foundation

public enum JoystickInput: String, CaseIterable, Sendable { case up, down, left, right, fire }
public enum MouseButton: String, CaseIterable, Sendable { case left, right }

/// What a device can take. The app shows only the controls that work.
public struct InputAbilities: Equatable, Sendable {
    public var joystick: Bool
    /// Keys can be held, and reach every program. Otherwise they are typed through the KERNAL's buffer.
    public var realKeys: Bool

    public init(joystick: Bool, realKeys: Bool) {
        self.joystick = joystick
        self.realKeys = realKeys
    }
}

/// Something the user did, on its way to the C64. Places are pixels of the whole picture.
enum InputAction: Equatable {
    case touch(down: Bool, x: Double, y: Double)
    case move(dx: Double, dy: Double) // of the mouse, in C64 pixels
    case button(MouseButton, down: Bool)
    case joystick(port: Int, held: Set<JoystickInput>)
    case key(C64Key, modifiers: Set<C64Key>, down: Bool)
    case reset
    case menu
    case releaseAll
}

/// Sends what the user does to a device, in order, on a thread of its own. While one command is on its way, movement
/// adds up, so a slow network makes the pointer lag less, and presses and releases are all kept.
public class InputLink {
    /// Called on the link's thread: a problem to show, or nil once things work.
    public var onProblem: ((String?) -> Void)?
    /// Called on the link's thread when it turns out that the device can do less, or more.
    public var onAbilities: ((InputAbilities) -> Void)?

    private let condition = NSCondition()
    private var queue: [InputAction] = []
    private var stopping = false
    private var stopped = false
    /// A press must last until the C64 has looked: programs read the mouse and the light pen once a picture or so.
    static let shortestPress = 0.06

    init() {}

    public func touch(down: Bool, x: Double, y: Double) { enqueue(.touch(down: down, x: x, y: y)) }
    public func move(dx: Double, dy: Double) { enqueue(.move(dx: dx, dy: dy)) }
    public func button(_ button: MouseButton, down: Bool) { enqueue(.button(button, down: down)) }
    public func joystick(port: Int, held: Set<JoystickInput>) { enqueue(.joystick(port: port, held: held)) }
    public func key(_ key: C64Key, modifiers: Set<C64Key> = [], down: Bool) { enqueue(.key(key, modifiers: modifiers, down: down)) }
    public func reset() { enqueue(.reset) }
    /// The TeensyROM's menu, or the Ultimate's.
    public func menu() { enqueue(.menu) }
    /// Lets go of everything, for when the app goes out of sight.
    public func releaseAll() { enqueue(.releaseAll) }

    func start(name: String) {
        // The thread keeps the link alive until stop()
        let thread = Thread { self.run() }
        thread.name = name
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Releases what is held, then ends.
    public func stop() {
        condition.lock()
        queue.append(.releaseAll)
        stopping = true
        condition.signal()
        condition.unlock()
    }

    /// Waits until everything is sent, and after `stop` until it has ended.
    public func finish(timeout: TimeInterval = 5) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        while !(queue.isEmpty && !busy) || (stopping && !stopped) { if !condition.wait(until: end) { return false } }
        return true
    }
    private var busy = false

    func enqueue(_ action: InputAction) {
        condition.lock()
        defer { condition.unlock() }
        guard !stopping else { return }
        Self.add(action, to: &queue)
        condition.signal()
    }

    static func add(_ action: InputAction, to queue: inout [InputAction]) {
        switch (queue.last, action) {
        case let (.touch(before, _, _), .touch(down, _, _)) where before == down:
            // The place where a finger lands counts: a swipe is told by where it began. So only later ones merge.
            if down, queue.count < 2 || !isTouch(queue[queue.count - 2], down: true) { break }
            queue[queue.count - 1] = action
            return
        case let (.move(x, y), .move(dx, dy)):
            queue[queue.count - 1] = .move(dx: x + dx, dy: y + dy)
            return
        case (.releaseAll, .releaseAll):
            return
        default: break
        }
        queue.append(action)
    }

    private static func isTouch(_ action: InputAction, down: Bool) -> Bool {
        if case .touch(down, _, _) = action { return true }
        return false
    }

    private func run() {
        begin()
        while true {
            condition.lock()
            busy = false
            condition.broadcast()
            while queue.isEmpty && !stopping { condition.wait() }
            if queue.isEmpty {
                condition.unlock()
                break
            }
            let action = queue.removeFirst()
            busy = true
            condition.unlock()
            do {
                try perform(action)
                if action != .releaseAll { onProblem?(nil) }
            } catch {
                onProblem?(error.localizedDescription)
                // Old input is worse than none once the device is back, but nothing may stay pressed
                condition.lock()
                queue = action == .releaseAll ? [] : [.releaseAll]
                condition.unlock()
            }
        }
        end()
        condition.lock()
        stopped = true
        condition.broadcast()
        condition.unlock()
    }

    // For the two kinds of device, all on the link's thread
    func begin() {}
    func perform(_ action: InputAction) throws {}
    func end() {}
}

/// Types through the KERNAL's keyboard buffer: 10 bytes at $0277, their count at $C6. Reaches programs that read keys
/// through the KERNAL, such as BASIC.
struct KernalTyper {
    let read: (_ address: UInt16, _ count: Int) throws -> [UInt8]
    let write: (_ address: UInt16, _ bytes: [UInt8]) throws -> Void

    func type(_ character: UInt8) throws {
        for _ in 0 ..< 40 {
            let count = try read(0xC6, 1)[0]
            if count < 10 {
                try write(0x277 + UInt16(count), [character])
                try write(0xC6, [count + 1])
                return
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw LinkError("The program doesn't read the keyboard this way")
    }
}
