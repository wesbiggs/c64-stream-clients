import Foundation

public struct LinkError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

#if canImport(Darwin)
import Darwin
private let streamType = SOCK_STREAM
private let datagramType = SOCK_DGRAM
private let sendFlags: Int32 = 0
#else
import Glibc
private let streamType = Int32(SOCK_STREAM.rawValue)
private let datagramType = Int32(SOCK_DGRAM.rawValue)
private let sendFlags = Int32(MSG_NOSIGNAL)
#endif

private func setOption(_ fd: Int32, _ level: Int32, _ name: Int32, _ value: Int32) {
    var value = value
    setsockopt(fd, level, name, &value, socklen_t(MemoryLayout<Int32>.size))
}

private func withAddress<T>(_ address: inout sockaddr_in, _ body: (UnsafeMutablePointer<sockaddr>) -> T) -> T {
    withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1, body) }
}

/// The IPv4 address of a name such as `c64.local`. Both devices stream over IPv4 only.
func resolve(_ host: String, port: UInt16) throws -> sockaddr_in {
    var hints = addrinfo()
    hints.ai_family = AF_INET
    hints.ai_socktype = streamType
    var found: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, String(port), &hints, &found) == 0, let first = found else {
        throw LinkError("Can't find \(host) on this network")
    }
    defer { freeaddrinfo(first) }
    return first.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
}

/// A blocking TCP connection with timeouts. One thread at a time, except for `close`.
final class TCPConnection {
    private let fd: Int32
    private var buffer: [UInt8] = []
    /// Our own address on this connection: where the device can send its streams.
    let localAddress: String

    init(host: String, port: UInt16, timeout: TimeInterval = 3) throws {
        var address = try resolve(host, port: port)
        let fd = socket(AF_INET, streamType, 0)
        guard fd >= 0 else { throw LinkError("No socket: \(String(cString: strerror(errno)))") }
        #if canImport(Darwin)
        setOption(fd, SOL_SOCKET, SO_NOSIGPIPE, 1)
        #endif
        setOption(fd, Int32(IPPROTO_TCP), TCP_NODELAY, 1)
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        var failure = withAddress(&address) { connect(fd, $0, size) } == 0 ? 0 : errno
        if failure == EINPROGRESS {
            failure = ETIMEDOUT
            if Self.wait(fd, POLLOUT, timeout) {
                var length = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &length)
            }
        }
        guard failure == 0 else {
            _ = systemClose(fd)
            throw LinkError("\(host) doesn't answer on port \(port): \(String(cString: strerror(failure)))")
        }
        _ = fcntl(fd, F_SETFL, flags)

        var local = sockaddr_in()
        var length = size
        _ = withAddress(&local) { getsockname(fd, $0, &length) }
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &local.sin_addr, &text, socklen_t(text.count))
        localAddress = String(cString: text)
        self.fd = fd
    }

    deinit { _ = systemClose(fd) }

    /// Wakes a thread that waits in `read`. The descriptor itself lives as long as the object.
    func close() { shutdown(fd, Int32(SHUT_RDWR)) }

    private static func wait(_ fd: Int32, _ events: Int32, _ timeout: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while true {
            var p = pollfd(fd: fd, events: Int16(events), revents: 0)
            let n = poll(&p, 1, Int32(max(0, end.timeIntervalSinceNow) * 1000))
            if n >= 0 || errno != EINTR { return n > 0 }
        }
    }

    func write(_ bytes: [UInt8]) throws {
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { send(fd, $0.baseAddress! + sent, bytes.count - sent, sendFlags) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw LinkError("The connection broke") }
            sent += n
        }
    }

    /// Exactly `count` bytes.
    func read(_ count: Int, timeout: TimeInterval) throws -> [UInt8] {
        let end = Date().addingTimeInterval(timeout)
        while buffer.count < count {
            guard Self.wait(fd, POLLIN, end.timeIntervalSinceNow) else { throw LinkError("No answer") }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = recv(fd, &chunk, chunk.count, 0)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw LinkError("The connection was closed") }
            buffer += chunk[..<n]
        }
        defer { buffer.removeFirst(count) }
        return Array(buffer[..<count])
    }
}

private func systemClose(_ fd: Int32) -> Int32 { close(fd) }

/// Receives datagrams on a free port, on a thread of its own.
final class UDPReceiver {
    let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var stopped = false

    init(name: String, onPacket: @escaping (UnsafeRawBufferPointer) -> Void) throws {
        let fd = socket(AF_INET, datagramType, 0)
        guard fd >= 0 else { throw LinkError("No socket: \(String(cString: strerror(errno)))") }
        setOption(fd, SOL_SOCKET, SO_RCVBUF, 1 << 20) // about 0.3 s of video
        var here = sockaddr_in()
        here.sin_family = sa_family_t(AF_INET)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard withAddress(&here, { bind(fd, $0, size) }) == 0, withAddress(&here, { getsockname(fd, $0, &size) }) == 0 else {
            _ = systemClose(fd)
            throw LinkError("No free UDP port")
        }
        port = UInt16(bigEndian: here.sin_port)
        self.fd = fd

        let thread = Thread { [weak self] in
            var packet = [UInt8](repeating: 0, count: 2048)
            while true {
                // Not in recv for good: closing a socket doesn't wake it everywhere
                var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&p, 1, 200)
                guard let self, !self.isStopped else { break }
                guard ready > 0 else { continue }
                let n = recv(fd, &packet, packet.count, 0)
                if n > 0 { packet.withUnsafeBytes { onPacket(UnsafeRawBufferPointer(rebasing: $0[..<n])) } }
            }
            _ = systemClose(fd)
        }
        thread.name = name
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private var isStopped: Bool { lock.withLock { stopped } }
    func stop() { lock.withLock { stopped = true } }
    deinit { stop() }
}
