import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The REST interface of an Ultimate 64 or C64 Ultimate.
/// https://github.com/GideonZ/1541ultimate/blob/master/doc/api/rest_api_openapi_u64.yaml
final class UltimateAPI {
    struct Failure: LocalizedError {
        let status: Int
        let message: String
        var errorDescription: String? { message }
    }

    private let address: String, password: String
    private var base: String? // with the number of the address: iOS allows plain HTTP to those, but not to every name
    private let session: URLSession

    /// `address` may carry a port.
    init(address: String, password: String, timeout: TimeInterval = 4) {
        self.address = address
        self.password = password
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = timeout
        settings.httpMaximumConnectionsPerHost = 1
        session = URLSession(configuration: settings)
    }

    deinit { session.finishTasksAndInvalidate() }

    /// Blocks: call it on a background thread, and on one at a time.
    @discardableResult
    func request(_ method: String, _ path: String, body: Data? = nil, type: String = "application/octet-stream") throws -> Data {
        if base == nil {
            let parts = address.split(separator: ":", maxSplits: 1).map(String.init)
            var found = try resolve(parts.first ?? "", port: 80)
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &found.sin_addr, &text, socklen_t(text.count))
            base = "http://" + String(cString: text) + (parts.count > 1 ? ":" + parts[1] : "")
        }
        guard let url = URL(string: base! + path) else { throw LinkError("That isn't an address") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if !password.isEmpty { request.setValue(password, forHTTPHeaderField: "X-Password") }
        if let body {
            request.httpBody = body
            request.setValue(type, forHTTPHeaderField: "Content-Type")
        }
        final class Answer: @unchecked Sendable { // written before `done` is signalled, read after
            var result: Result<(Data, Int), Error> = .failure(LinkError("No answer"))
        }
        let answer = Answer()
        let done = DispatchSemaphore(value: 0)
        session.dataTask(with: request) { data, response, error in
            if let error { answer.result = .failure(LinkError("The Ultimate doesn't answer: \(error.localizedDescription)")) }
            if let http = response as? HTTPURLResponse { answer.result = .success((data ?? Data(), http.statusCode)) }
            done.signal()
        }.resume()
        done.wait()
        let (data, status) = try answer.result.get()
        guard (200 ... 299).contains(status) else {
            if status == 403 { throw Failure(status: 403, message: "The Ultimate wants its network password") }
            struct Errors: Decodable { let errors: [String] }
            let said = (try? JSONDecoder().decode(Errors.self, from: data))?.errors.joined(separator: " ") ?? ""
            throw Failure(status: status, message: said.isEmpty ? "The Ultimate answered with error \(status)" : "Ultimate: \(said)")
        }
        return data
    }
}

/// Input for an Ultimate. Real keys and joysticks need Ultimate 64 firmware 3.15 or C64 Ultimate firmware 1.2, and the
/// mouse, which touches use too, 1.2.1.
public final class UltimateLink: InputLink {
    private let api: UltimateAPI
    private var noInput = false                 // this firmware lacks machine:input
    private var joysticks: [Int: Set<JoystickInput>] = [:]
    private var keys: [C64Key: Int] = [:]       // how many presses hold each key
    private var chords: [C64Key: [C64Key]] = [:]
    private var buttons: Set<MouseButton> = []
    private var holding = false
    private var pressedAt = Date.distantPast
    private var rest = (x: 0.0, y: 0.0)

    // Where the C64's pointer should be. The mouse only knows steps, so it starts in the top left corner.
    private var pointer: (x: Int, y: Int)?
    private var pointerUsed = Date.distantPast
    private let pal: () -> Bool
    /// After this long the program may have moved its pointer, or another one runs.
    static let trustPointer = 20.0

    public init(address: String, password: String, isPAL: @escaping () -> Bool) {
        api = UltimateAPI(address: address, password: password)
        pal = isPAL
        super.init()
        start(name: "Ultimate input")
    }

    override func begin() {
        do {
            try api.request("GET", "/v1/machine:input")
            onAbilities?(InputAbilities(joystick: true, realKeys: true))
        } catch let e as UltimateAPI.Failure where e.status == 404 || e.status == 501 {
            withoutInput()
        } catch {
            onAbilities?(InputAbilities(joystick: true, realKeys: true)) // not known yet; show everything
            onProblem?(error.localizedDescription)
        }
    }

    private func withoutInput() {
        noInput = true
        onAbilities?(InputAbilities(joystick: false, realKeys: false))
    }

    override func perform(_ action: InputAction) throws {
        switch action {
        case let .touch(down, x, y):
            try touch(down, PictureGeometry(isPAL: pal(), showsBorders: true).screen(x: x, y: y))
        case let .move(dx, dy):
            pointer = nil
            rest.x += dx
            rest.y += dy
            let x = Int(rest.x.rounded(.towardZero)), y = Int(rest.y.rounded(.towardZero))
            rest.x -= Double(x)
            rest.y -= Double(y)
            if x != 0 || y != 0 { try send(Self.path(x, y).map { [$0] } ?? []) }
        case let .button(button, down):
            if !down { holdLongEnough() }
            try press(button, down)
        case let .joystick(port, held):
            let before = joysticks[port] ?? []
            var events: [[String: Any]] = []
            func change(_ inputs: Set<JoystickInput>, _ transition: String) {
                guard !inputs.isEmpty else { return }
                events.append(["kind": "joystick", "port": port, "inputs": inputs.map(\.rawValue).sorted(), "transition": transition])
            }
            change(before.subtracting(held), "release")
            change(held.subtracting(before), "press")
            joysticks[port] = held
            try send(events)
        case let .key(key, modifiers, down):
            try self.key(key, modifiers, down)
        case .reset:
            forget()
            try api.request("PUT", "/v1/machine:reset")
        case .menu:
            try api.request("PUT", "/v1/machine:menu_button")
        case .releaseAll:
            guard holding else { return }
            forget()
            try send([["kind": "release_all"]])
            holding = false
        }
    }

    private func forget() {
        joysticks = [:]
        keys = [:]
        chords = [:]
        buttons = []
        pointer = nil
        rest = (0, 0)
    }

    private func send(_ events: [[String: Any]]) throws {
        guard !events.isEmpty else { return }
        guard !noInput else { throw Self.tooOld }
        holding = true
        do {
            try api.request("POST", "/v1/machine:input", body: JSONSerialization.data(withJSONObject: ["events": events]), type: "application/json")
        } catch let e as UltimateAPI.Failure where e.status == 404 || e.status == 501 {
            withoutInput()
            throw Self.tooOld
        } catch {
            // It is unknown what arrived, so start again from nothing held
            forget()
            throw error
        }
    }

    private static let tooOld = LinkError("This Ultimate's firmware doesn't take touches or a joystick from the network")

    // MARK: - Mouse

    /// The steps for a movement: a report carries at most 127 each way.
    static func path(_ dx: Int, _ dy: Int) -> [String: Any]? {
        let count = (max(abs(dx), abs(dy)) + 126) / 127
        guard count > 0 else { return nil }
        let steps = (1 ... count).map { [dx * $0 / count - dx * ($0 - 1) / count, dy * $0 / count - dy * ($0 - 1) / count] }
        return ["kind": "mouse", "path": steps]
    }

    private func touch(_ down: Bool, _ to: (x: Int, y: Int)) throws {
        var events: [[String: Any]] = []
        if down {
            if !buttons.contains(.left), Date().timeIntervalSince(pointerUsed) > Self.trustPointer { pointer = nil }
            if pointer == nil {
                events += [Self.path(-381, -254)!]
                pointer = (0, 0)
            }
            if let from = pointer, let steps = Self.path(to.x - from.x, to.y - from.y) { events.append(steps) }
            pointer = to
        }
        pointerUsed = Date()
        if down != buttons.contains(.left) {
            if down { pressedAt = Date() } else { holdLongEnough() }
            events.append(["kind": "mouse", "inputs": ["left"], "transition": down ? "press" : "release"])
            if down { buttons.insert(.left) } else { buttons.remove(.left) }
        }
        try send(events)
    }

    private func press(_ button: MouseButton, _ down: Bool) throws {
        guard down != buttons.contains(button) else { return }
        if down { pressedAt = Date(); buttons.insert(button) } else { buttons.remove(button) }
        try send([["kind": "mouse", "inputs": [button.rawValue], "transition": down ? "press" : "release"]])
    }

    private func holdLongEnough() {
        let left = Self.shortestPress - Date().timeIntervalSince(pressedAt)
        if left > 0 { Thread.sleep(forTimeInterval: left) }
    }

    // MARK: - Keyboard

    private func key(_ key: C64Key, _ modifiers: Set<C64Key>, _ down: Bool) throws {
        if noInput {
            guard down, !key.isModifier else { return }
            guard let character = key.petscii(with: modifiers) else { throw LinkError("This Ultimate's firmware can't press this key") }
            return try KernalTyper(read: readMemory, write: writeMemory).type(character)
        }
        if key == .restore { // not in the key matrix: it can only be tapped, and has to be alone in its event
            guard down else { return }
            let others = modifiers.map(\.rawValue).sorted()
            var events: [[String: Any]] = [["kind": "keyboard", "inputs": ["restore"], "transition": "tap"]]
            if !others.isEmpty {
                events.insert(["kind": "keyboard", "inputs": others, "transition": "press"], at: 0)
                events.append(["kind": "keyboard", "inputs": others, "transition": "release"])
            }
            return try send(events)
        }
        var events: [[String: Any]] = []
        if down {
            guard chords[key] == nil else { return }
            let chord = modifiers.sorted { $0.rawValue < $1.rawValue } + [key]
            chords[key] = chord
            let new = chord.filter { keys[$0, default: 0] == 0 }
            chord.forEach { keys[$0, default: 0] += 1 }
            if !new.isEmpty { events.append(["kind": "keyboard", "inputs": new.map(\.rawValue), "transition": "press"]) }
        } else {
            guard let chord = chords.removeValue(forKey: key) else { return }
            chord.forEach { keys[$0, default: 1] -= 1 }
            let gone = chord.reversed().filter { keys[$0, default: 0] == 0 }
            if !gone.isEmpty { events.append(["kind": "keyboard", "inputs": gone.map(\.rawValue), "transition": "release"]) }
        }
        do {
            try send(events)
        } catch let e as LinkError where e == Self.tooOld {
            try self.key(key, modifiers, down) // now through the KERNAL
        }
    }

    private func readMemory(_ address: UInt16, _ count: Int) throws -> [UInt8] {
        let data = try api.request("GET", String(format: "/v1/machine:readmem?address=%04X&length=%d", Int(address), count))
        guard data.count == count else { throw LinkError("The Ultimate sent too little memory") }
        return Array(data)
    }

    private func writeMemory(_ address: UInt16, _ bytes: [UInt8]) throws {
        let hex = bytes.map { String(format: "%02X", Int($0)) }.joined()
        try api.request("PUT", String(format: "/v1/machine:writemem?address=%04X&data=", Int(address)) + hex)
    }
}
