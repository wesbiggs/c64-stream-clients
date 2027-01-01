import Foundation

/// A C64 that can be watched and controlled.
public struct Device: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// A C64 with a TeensyROM+, and a stream server that shows its picture
        case teensyROM = "teensyrom"
        /// An Ultimate 64 or C64 Ultimate
        case ultimate

        /// A device that another version of the app saved under a name that this one doesn't know stays usable.
        public init(from decoder: Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .teensyROM
        }
    }

    public var id = UUID()
    public var name: String
    /// A name or an IPv4 address. For an Ultimate, a port may follow.
    public var address: String
    public var kind: Kind
    /// The Ultimate's network password, if it has one.
    public var password = ""

    public init(name: String, address: String, kind: Kind, password: String = "") {
        self.name = name
        self.address = address
        self.kind = kind
        self.password = password
    }

    var host: String { address.split(separator: ":").first.map(String.init) ?? address }

    /// For the touches and keys. `isPAL` says which picture they are on.
    public func input(isPAL: @escaping () -> Bool) -> InputLink {
        switch kind {
        case .teensyROM: return TeensyROMLink(host: host, isPAL: isPAL)
        case .ultimate: return UltimateLink(address: address, password: password, isPAL: isPAL)
        }
    }
}

/// Finds out which kind of device answers at an address, and looks for devices nearby.
public enum Discovery {
    /// Blocks for up to a few seconds.
    public static func kind(of address: String, password: String = "", timeout: TimeInterval = 2, streamPort: UInt16 = 64) throws -> (kind: Device.Kind, name: String) {
        let parts = address.split(separator: ":"), host = parts.first.map(String.init) ?? address
        let httpPort = parts.count > 1 ? UInt16(parts[1]) ?? 80 : 80
        _ = try resolve(host, port: 80) // says so when the name is wrong
        if (try? TCPConnection(host: host, port: httpPort, timeout: timeout)) != nil {
            struct Info: Decodable { let product: String; let hostname: String? }
            do {
                let data = try UltimateAPI(address: address, password: password, timeout: timeout).request("GET", "/v1/info")
                if let info = try? JSONDecoder().decode(Info.self, from: data) {
                    return (.ultimate, info.hostname.map { $0.isEmpty ? info.product : $0 } ?? info.product)
                }
            } catch let e as UltimateAPI.Failure where e.status == 403 {
                return (.ultimate, "Ultimate")
            } catch {} // some other web server, perhaps beside a stream server
        }
        _ = try TCPConnection(host: host, port: streamPort, timeout: timeout)
        return (.teensyROM, "TeensyROM+")
    }

    /// Tries every address of the home network, `aaa.bbb.ccc.1` to `254`, and returns when done, after some seconds.
    public static func scan(onFound: @escaping (Device) -> Void) {
        guard let own = ownAddress() else { return }
        let parts = own.split(separator: ".")
        guard parts.count == 4 else { return }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 48
        for last in 1 ... 254 where String(last) != parts[3] {
            queue.addOperation {
                let address = "\(parts[0]).\(parts[1]).\(parts[2]).\(last)"
                guard let found = try? kind(of: address, timeout: 0.8) else { return }
                onFound(Device(name: found.name, address: address, kind: found.kind))
            }
        }
        queue.waitUntilAllOperationsAreFinished()
    }

    /// This device's address in the home network.
    static func ownAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var found: [String: String] = [:]
        for entry in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let entry, let address = entry.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &ip, &text, socklen_t(text.count))
            found[String(cString: entry.pointee.ifa_name)] = String(cString: text)
        }
        // en0 is WiFi; others can be a cable or a hotspot. Not the mobile network, a VPN or itself.
        return found["en0"] ?? found.filter { $0.key.hasPrefix("e") || $0.key.hasPrefix("bridge") }.min { $0.key < $1.key }?.value
    }
}
