import AVFoundation
import C64Link

/// Plays a `SoundBuffer`. Starting sound can take a while, so all of it happens on a queue of its own.
final class SoundOutput: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Sound output")
    private let buffer: SoundBuffer
    // Only on the queue:
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private var observers: [NSObjectProtocol] = []
    private var isStopped = false

    init(_ buffer: SoundBuffer, muted: Bool) {
        self.buffer = buffer
        queue.async { [self] in
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback)
            try? session.setPreferredIOBufferDuration(0.005)
            connect()
            setVolume(muted)
            // Headphones went in or out, or a call ended. The engine has stopped then.
            for name in [Notification.Name.AVAudioEngineConfigurationChange, AVAudioSession.interruptionNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                    self?.queue.async { [weak self] in
                        guard let self, !self.isStopped, !self.engine.isRunning else { return }
                        self.connect()
                    }
                })
            }
        }
    }

    private func connect() {
        engine.stop()
        if let source { engine.detach(source) }
        try? AVAudioSession.sharedInstance().setActive(true)
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        guard rate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { return }
        let source = AVAudioSourceNode(format: format) { [buffer] _, _, count, list in
            let channels = UnsafeMutableAudioBufferListPointer(list)
            guard channels.count == 2, let left = channels[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = channels[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            buffer.take(into: left, right, count: Int(count), rate: rate)
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        self.source = source
        try? engine.start()
    }

    private func setVolume(_ muted: Bool) { engine.mainMixerNode.outputVolume = muted ? 0 : 1 }

    func setMuted(_ muted: Bool) { queue.async { self.setVolume(muted) } }

    func stop() {
        queue.async { [self] in
            isStopped = true
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            engine.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
