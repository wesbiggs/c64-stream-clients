import Foundation

/// Receives a device's picture and sound: asks for them, asks again when they stop, and says goodbye at the end.
public final class StreamSession {
    public enum State: Equatable, Sendable {
        case connecting
        case playing
        /// It answers, but no picture comes. The C64 may be off.
        case waiting
        /// The picture stopped again and again right after it was asked for: another program probably takes it.
        case taken
        case failed(String)
    }

    public let sound = SoundBuffer()
    /// Called on the session's threads.
    public var onState: ((State) -> Void)?

    private let device: Device
    private let streamPort: UInt16
    private let onPicture: (Picture) -> Void
    private var video: UDPReceiver?
    private var audio: UDPReceiver?
    private let lock = NSLock()
    private var lastPicture = Date.distantPast
    private var pal = false
    private var stopping = false
    private let wake = DispatchSemaphore(value: 0)
    private var state: State?

    /// `onPicture` is called on a thread of its own, about 60 (NTSC) or 50 (PAL) times a second.
    public init(device: Device, streamPort: UInt16 = 64, onPicture: @escaping (Picture) -> Void) {
        self.device = device
        self.streamPort = streamPort
        self.onPicture = onPicture
    }

    public var isPAL: Bool { lock.withLock { pal } }

    public func start() {
        let thread = Thread { self.run() } // keeps the session alive until stop()
        thread.name = "Stream control"
        thread.start()
    }

    public func stop() {
        lock.withLock { stopping = true }
        wake.signal()
    }

    private var isStopping: Bool { lock.withLock { stopping } }

    private func say(_ new: State) {
        guard new != state else { return }
        state = new
        onState?(new)
    }

    private func run() {
        say(.connecting)
        let pictures = PictureAssembler { [weak self] picture in
            guard let self else { return }
            self.lock.withLock {
                self.lastPicture = Date()
                self.pal = picture.isPAL
            }
            self.onPicture(picture)
        }
        do {
            video = try UDPReceiver(name: "Video") { pictures.add($0) }
            audio = try UDPReceiver(name: "Audio") { [sound] in sound.add($0) }
        } catch {
            return say(.failed(error.localizedDescription))
        }

        var asked = Date.distantPast, playingSince: Date?, shortLived = 0
        while !isStopping {
            let now = Date(), last = lock.withLock { lastPicture }
            if now.timeIntervalSince(last) < 1.5 {
                if playingSince == nil { playingSince = now }
                if now.timeIntervalSince(playingSince!) > 20 { shortLived = 0 }
                say(.playing)
            } else {
                if playingSince != nil {
                    playingSince = nil
                    shortLived += 1
                    asked = .distantPast
                }
                // An Ultimate sends to one receiver, so two that keep asking would take it from each other for ever
                if device.kind == .ultimate && shortLived >= 3 {
                    say(.taken)
                } else if now.timeIntervalSince(asked) > 4 {
                    asked = now
                    do {
                        try ask(start: true)
                        if state != .connecting { say(.waiting) }
                    } catch {
                        say(.failed(error.localizedDescription))
                    }
                } else if state == .connecting && now.timeIntervalSince(asked) > 2 {
                    say(.waiting)
                }
            }
            _ = wake.wait(timeout: .now() + 0.25)
        }
        // Not if someone else has the stream now: this would end theirs
        if state != .taken, state != nil { try? ask(start: false) }
        video?.stop()
        audio?.stop()
    }

    private func ask(start: Bool) throws {
        guard let video, let audio else { return }
        switch device.kind {
        case .teensyROM:
            // Stream servers answer the older interface of the Ultimate: commands on TCP port 64, low bytes first
            let link = try TCPConnection(host: device.host, port: streamPort)
            for (stream, port) in [(UInt8(0), video.port), (1, audio.port)] {
                if start {
                    let to = Array("\(link.localAddress):\(port)".utf8)
                    try link.write([0x20 | stream, 0xFF, UInt8(to.count + 2), 0, 0, 0] + to)
                } else {
                    try link.write([0x30 | stream, 0xFF, 0, 0])
                }
            }
        case .ultimate:
            let parts = device.address.split(separator: ":")
            let link = try TCPConnection(host: device.host, port: parts.count > 1 ? UInt16(parts[1]) ?? 80 : 80)
            let api = UltimateAPI(address: device.address, password: device.password)
            for (stream, port) in [("video", video.port), ("audio", audio.port)] {
                try api.request("PUT", start ? "/v1/streams/\(stream):start?ip=\(link.localAddress):\(port)" : "/v1/streams/\(stream):stop")
            }
        }
    }
}
