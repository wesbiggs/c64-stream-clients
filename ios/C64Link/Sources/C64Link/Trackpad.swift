import Foundation

/// Turns fingers on the picture into a mouse: a finger moves the pointer, a tap clicks, a tap with two fingers is the
/// right button, and a tap followed at once by a drag holds the left button.
public struct Trackpad {
    public enum Output: Equatable {
        case move(dx: Double, dy: Double)
        case button(MouseButton, down: Bool)
    }

    /// Distances are in C64 pixels, times in seconds.
    static let tapTime = 0.3, tapDistance = 6.0, dragWait = 0.25

    private var start: (time: Double, x: Double, y: Double)?
    private var last = (x: 0.0, y: 0.0)
    private var moved = false
    private var fingers = 0
    private var tappedAt = -1.0
    private var dragging = false

    public init() {}

    /// The first finger, or one more, touched.
    public mutating func down(time: Double, x: Double, y: Double) -> [Output] {
        fingers += 1
        guard fingers == 1 else { return [] }
        start = (time, x, y)
        last = (x, y)
        moved = false
        if time - tappedAt < Self.dragWait {
            dragging = true
            return [.button(.left, down: true)]
        }
        return []
    }

    /// The first finger moved.
    public mutating func move(x: Double, y: Double) -> [Output] {
        guard let start else { return [] }
        if !moved {
            // Not until it is clearly no tap, so that a tap doesn't shift the pointer
            guard hypot(x - start.x, y - start.y) > Self.tapDistance / 2 else { return [] }
            moved = true
        }
        defer { last = (x, y) }
        return [.move(dx: x - last.x, dy: y - last.y)]
    }

    /// All fingers are up.
    public mutating func up(time: Double) -> [Output] {
        defer {
            fingers = 0
            start = nil
            dragging = false
        }
        guard let start else { return [] }
        let isTap = !moved && time - start.time < Self.tapTime
        if dragging {
            tappedAt = isTap ? time : -1
            return [.button(.left, down: false)]
        }
        guard isTap else { return [] }
        let button: MouseButton = fingers > 1 ? .right : .left
        tappedAt = button == .left ? time : -1
        return [.button(button, down: true), .button(button, down: false)]
    }

    public mutating func cancel() -> [Output] {
        let held = dragging
        self = Trackpad()
        return held ? [.button(.left, down: false)] : []
    }
}
