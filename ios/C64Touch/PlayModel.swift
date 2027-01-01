import C64Link
import Observation
import SwiftUI

enum ControlMode: String, CaseIterable {
    case touch, trackpad, joystick

    var title: String {
        switch self {
        case .touch: "Touch"
        case .trackpad: "Trackpad"
        case .joystick: "Joystick"
        }
    }
    var symbol: String {
        switch self {
        case .touch: "hand.point.up.left"
        case .trackpad: "cursorarrow.motionlines"
        case .joystick: "gamecontroller"
        }
    }
}

/// The newest picture, handed from the network's thread to the drawing.
final class PictureStore: @unchecked Sendable {
    private let lock = NSLock()
    private var newest: Picture?
    private var pal = false

    func put(_ picture: Picture) {
        lock.withLock {
            newest = picture
            pal = picture.isPAL
        }
    }
    func take() -> Picture? {
        lock.withLock {
            defer { newest = nil }
            return newest
        }
    }
    var isPAL: Bool { lock.withLock { pal } }
}

/// One connection: the stream, the sound and the input.
@MainActor @Observable
final class PlayModel {
    let device: Device
    let pictures = PictureStore()
    private(set) var state = StreamSession.State.connecting
    private(set) var problem: String?
    private(set) var abilities: InputAbilities
    private(set) var isPAL = false
    var mode = ControlMode.touch { didSet { input?.releaseAll() } }

    @ObservationIgnored private var session: StreamSession?
    @ObservationIgnored private(set) var input: InputLink?
    @ObservationIgnored private var output: SoundOutput?
    @ObservationIgnored private var problemAt = Date.distantPast

    init(device: Device) {
        self.device = device
        abilities = InputAbilities(joystick: device.kind == .ultimate, realKeys: device.kind == .ultimate)
    }

    var modes: [ControlMode] { ControlMode.allCases.filter { $0 != .joystick || abilities.joystick } }

    func start(muted: Bool) {
        guard session == nil else { return }
        let pictures = pictures
        let session = StreamSession(device: device) { pictures.put($0) }
        session.onState = { [weak session] state in
            Task { @MainActor [weak self] in
                guard let self, let session, self.session === session else { return }
                self.state = state
                self.isPAL = session.isPAL
            }
        }
        self.session = session
        session.start()
        output = SoundOutput(session.sound, muted: muted)

        let input = device.input(isPAL: { pictures.isPAL })
        input.onProblem = { problem in Task { @MainActor [weak self] in self?.show(problem) } }
        input.onAbilities = { abilities in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.abilities = abilities
                if !self.modes.contains(self.mode) { self.mode = .touch }
            }
        }
        self.input = input
    }

    func stop() {
        session?.stop()
        input?.stop()
        output?.stop()
        session = nil
        input = nil
        output = nil
        state = .connecting
    }

    func setMuted(_ muted: Bool) { output?.setMuted(muted) }

    /// A problem stays readable for some seconds, even when the next touch works.
    private func show(_ new: String?) {
        if let new {
            problem = new
            problemAt = Date()
            Task {
                try? await Task.sleep(for: .seconds(5))
                if Date().timeIntervalSince(problemAt) > 4.9 { problem = nil }
            }
        } else if Date().timeIntervalSince(problemAt) > 3 {
            problem = nil
        }
    }
}
