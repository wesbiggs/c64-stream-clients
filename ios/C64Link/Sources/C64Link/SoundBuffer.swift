import Foundation

/// Evens out the sound's arrival over WiFi, and follows the C64's clock.
///
/// Packets of the Ultimate's audio stream go in: a packet number, low byte first, and 192 samples, left and right.
/// The sound card takes samples out at its own rate. The step between samples is stretched by up to 1% so that the
/// buffer stays near its target, which grows when it runs dry.
public final class SoundBuffer {
    public static let packetSize = 770
    private static let sourceRate = 47940.0 // the Ultimate's on NTSC; PAL's is 0.1% more, within the stretch
    private static let capacity = 1 << 15   // samples, 0.7 s
    private static let longest = 0.25

    private let lock = NSLock()
    private var ring = [Float](repeating: 0, count: capacity * 2)
    private var written = 0       // samples ever put in
    private var position = 0.0    // the place of the next one to take
    private var expected: UInt16?
    private var playing = false
    private var target: Double    // seconds
    private var level: Double     // smoothed fill, seconds
    private var volume: Float = 0 // fades in and out, so gaps don't click
    private var last: (Float, Float) = (0, 0)

    public init(target: Double = 0.05) {
        self.target = target
        level = target
    }

    /// Returns whether it was an audio packet.
    @discardableResult
    public func add(_ packet: UnsafeRawBufferPointer) -> Bool {
        guard packet.count == Self.packetSize else { return false }
        let number = UInt16(packet[0]) | UInt16(packet[1]) << 8
        lock.withLock {
            if let expected {
                let lost = Int(Int16(bitPattern: number &- expected))
                if (-8 ..< 0).contains(lost) { return } // overtaken: its place is filled already
                if (1 ... 16).contains(lost) {
                    for _ in 0 ..< lost * 192 { put(0, 0) }
                }
            }
            expected = number &+ 1
            for i in stride(from: 2, to: Self.packetSize, by: 4) {
                put(Float(Int16(bitPattern: UInt16(packet[i]) | UInt16(packet[i + 1]) << 8)) / 32768,
                    Float(Int16(bitPattern: UInt16(packet[i + 2]) | UInt16(packet[i + 3]) << 8)) / 32768)
            }
        }
        return true
    }

    private func put(_ left: Float, _ right: Float) {
        let at = written % Self.capacity * 2
        ring[at] = left
        ring[at + 1] = right
        written += 1
    }

    /// Fills the sound card's buffers, `rate` samples a second. For its realtime thread: allocates nothing.
    public func take(into left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, count: Int, rate: Double) {
        lock.lock()
        defer { lock.unlock() }
        var fill = (Double(written) - position) / Self.sourceRate
        if fill > Self.longest + target { // after a pause in the app, or a burst: skip to now
            position = Double(written) - target * Self.sourceRate
            fill = target
            level = target
        }
        if !playing && fill >= target {
            playing = true
            level = fill
        }
        level += (fill - level) * 0.05
        let stretch = min(max((level - target) / target * 0.01, -0.01), 0.01)
        let step = Self.sourceRate / rate * (1 + stretch)
        for i in 0 ..< count {
            let whole = Int(position)
            if playing && whole + 1 >= written {
                playing = false
                target = min(target * 1.5, 0.2)
            }
            if playing {
                let a = whole % Self.capacity * 2, b = (whole + 1) % Self.capacity * 2, part = Float(position - Double(whole))
                last = (ring[a] + (ring[b] - ring[a]) * part, ring[a + 1] + (ring[b + 1] - ring[a + 1]) * part)
                position += step
                volume = min(volume + 0.005, 1)
            } else {
                volume = max(volume - 0.005, 0)
            }
            left[i] = last.0 * volume
            right[i] = last.1 * volume
        }
    }

    /// How much sound waits, in seconds.
    public var waiting: Double { lock.withLock { max(0, (Double(written) - position) / Self.sourceRate) } }
}
