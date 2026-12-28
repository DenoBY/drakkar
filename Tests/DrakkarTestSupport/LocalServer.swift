import Crypto
import Foundation
import Synchronization

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

package final class LocalServer: Sendable {
    package let port: Int
    private let listener: Int32
    private let connections = Mutex<[LocalConnection]>([])

    package init(_ serve: @escaping @Sendable (LocalConnection) -> Void) throws {
        let listener = socket(AF_INET, LocalConnection.streamType, 0)
        var address = LocalConnection.loopback(0)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isBound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                bind(listener, address, size) == 0 && listen(listener, 64) == 0
                    && getsockname(listener, address, &size) == 0
            }
        }
        guard isBound else { throw FixtureError(description: "No local server: errno \(errno)") }
        self.listener = listener
        port = Int(UInt16(bigEndian: address.sin_port))
        Thread.detachNewThread { [weak self] in
            while true {
                let descriptor = accept(listener, nil, nil)
                guard descriptor >= 0 else { break }
                let connection = LocalConnection(descriptor)
                guard let self else {
                    connection.close()
                    break
                }
                connections.withLock { $0.append(connection) }
                Thread.detachNewThread {
                    serve(connection)
                    connection.close()
                }
            }
            #if !canImport(Darwin)
                LocalConnection.closeDescriptor(listener)
            #endif
        }
    }

    deinit {
        #if canImport(Darwin)
            // There a shutdown does not end the `accept` of a listener, a close does.
            LocalConnection.closeDescriptor(listener)
        #else
            shutdown(listener, Int32(SHUT_RDWR))
        #endif
        for connection in connections.withLock(\.self) { connection.close() }
    }
}

package final class LocalConnection: Sendable {
    private let descriptor: Int32
    private let unread = Mutex<[UInt8]>([])
    private let ended = Atomic(false)

    package var isEnded: Bool { ended.load(ordering: .acquiring) }

    init(_ descriptor: Int32) {
        self.descriptor = descriptor
        #if canImport(Darwin)
            var on: Int32 = 1
            setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    /// Only here: until nobody holds the connection its number must not become another's.
    deinit { Self.closeDescriptor(descriptor) }

    package convenience init?(to host: String, port: Int) {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = Self.streamType
        var found: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &found) == 0, let info = found?.pointee else { return nil }
        defer { freeaddrinfo(found) }
        let descriptor = socket(AF_INET, Self.streamType, 0)
        guard connect(descriptor, info.ai_addr, info.ai_addrlen) == 0 else {
            Self.closeDescriptor(descriptor)
            return nil
        }
        self.init(descriptor)
    }

    package func read(_ most: Int = 65536) -> [UInt8]? {
        let kept = unread.withLock { unread in
            defer { unread = Array(unread.dropFirst(most)) }
            return Array(unread.prefix(most))
        }
        guard kept.isEmpty else { return kept }
        var bytes = [UInt8](repeating: 0, count: most)
        let count = recv(descriptor, &bytes, most, 0)
        return count > 0 ? Array(bytes.prefix(count)) : nil
    }

    package func read(exactly count: Int) -> [UInt8]? {
        var bytes: [UInt8] = []
        while bytes.count < count {
            guard let part = read(count - bytes.count) else { return nil }
            bytes += part
        }
        return bytes
    }

    package func readHead() -> String? {
        var bytes: [UInt8] = []
        while !bytes.suffix(4).elementsEqual("\r\n\r\n".utf8) {
            guard let byte = read(exactly: 1) else { return nil }
            bytes += byte
        }
        return String(bytes: bytes, encoding: .utf8)
    }

    @discardableResult
    package func write(_ bytes: [UInt8]) -> Bool {
        var sent = 0
        while sent < bytes.count {
            let count = bytes[sent...].withUnsafeBytes { send(descriptor, $0.baseAddress, $0.count, Self.noSignal) }
            guard count > 0 else { return false }
            sent += count
        }
        return true
    }

    @discardableResult
    package func write(_ text: String) -> Bool { write(Array(text.utf8)) }

    package func waitForEnd() {
        while read() != nil {}
    }

    package func close() {
        ended.store(true, ordering: .releasing)
        shutdown(descriptor, Int32(SHUT_RDWR))
    }

    fileprivate static func closeDescriptor(_ descriptor: Int32) {
        #if canImport(Darwin)
            Darwin.close(descriptor)
        #else
            Glibc.close(descriptor)
        #endif
    }

    fileprivate static func loopback(_ port: Int) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return address
    }

    #if canImport(Darwin)
        fileprivate static let streamType = SOCK_STREAM
        private static let noSignal: Int32 = 0
    #else
        fileprivate static let streamType = Int32(SOCK_STREAM.rawValue)
        private static let noSignal = Int32(MSG_NOSIGNAL)
    #endif
}

package struct LocalWebSocket: Sendable {
    package enum Kind: UInt8, Sendable {
        case rest = 0
        case text = 1
        case bytes = 2
        case close = 8
        case ping = 9
        case pong = 10
    }

    package let connection: LocalConnection

    package init?(over connection: LocalConnection, head: String? = nil) {
        guard let head = head ?? connection.readHead(), let key = Self.header("sec-websocket-key", of: head)
        else { return nil }
        self.connection = connection
        let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
        connection.write(
            "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                + "Sec-WebSocket-Accept: \(Data(digest).base64EncodedString())\r\n\r\n"
        )
    }

    package static func header(_ name: String, of head: String) -> String? {
        head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("\(name): ") }
            .map { String($0.dropFirst(name.count + 2)) }
    }

    @discardableResult
    package func send(_ kind: Kind, _ bytes: [UInt8] = [], isLast: Bool = true) -> Bool {
        let length: [UInt8] =
            switch bytes.count {
            case ..<126: [UInt8(bytes.count)]
            case ..<65536: [126] + Self.bigEndian(bytes.count, 2)
            default: [127] + Self.bigEndian(bytes.count, 8)
            }
        return connection.write([kind.rawValue | (isLast ? 0x80 : 0)] + length + bytes)
    }

    package func close(_ code: UInt16) {
        send(.close, Self.bigEndian(Int(code), 2))
    }

    package func next() -> (kind: Kind, bytes: [UInt8])? {
        guard let start = connection.read(exactly: 2), let kind = Kind(rawValue: start[0] & 0x0f),
            start[1] & 0x80 != 0
        else { return nil }
        var length = Int(start[1] & 0x7f)
        if length >= 126 {
            guard let long = connection.read(exactly: length == 126 ? 2 : 8) else { return nil }
            length = long.reduce(0) { $0 << 8 | Int($1) }
        }
        guard let mask = connection.read(exactly: 4), let masked = connection.read(exactly: length) else { return nil }
        return (kind, masked.enumerated().map { $1 ^ mask[$0 % 4] })
    }

    private static func bigEndian(_ value: Int, _ count: Int) -> [UInt8] {
        (0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }
}

package final class LocalProxy: Sendable {
    private struct State {
        var isCut = false
        var heads: [String] = []
    }

    private let state: Mutex<State>
    private let server: LocalServer
    package var port: Int { server.port }

    package init(authorization: String? = nil, refusal: String? = nil, to target: Int? = nil) throws {
        let box = Box()
        server = try LocalServer { connection in
            guard let proxy = box.proxy.withLock({ $0?.value }), var head = proxy.nextHead(on: connection)
            else { return }
            if let refusal {
                connection.write("HTTP/1.1 \(refusal)\r\nContent-Length: 0\r\n\r\n")
                return connection.waitForEnd()
            }
            while let authorization, LocalWebSocket.header("proxy-authorization", of: head) != authorization {
                connection.write(
                    "HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"p\"\r\n"
                        + "Content-Length: 0\r\n\r\n"
                )
                guard let next = proxy.nextHead(on: connection) else { return }
                head = next
            }
            let asked = head.split(separator: " ")[1].split(separator: ":").map(String.init)
            guard
                let far = target.map({ LocalConnection(to: "127.0.0.1", port: $0) })
                    ?? LocalConnection(to: asked[0], port: Int(asked[1]) ?? 443)
            else { return }
            connection.write("HTTP/1.1 200 Connection established\r\n\r\n")
            Thread.detachNewThread { proxy.pass(far, to: connection) }
            proxy.pass(connection, to: far)
        }
        state = Mutex(State())
        box.proxy.withLock { $0 = Weak(self) }
    }

    package var heads: [String] { state.withLock { $0.heads } }

    package func cut() { state.withLock { $0.isCut = true } }
    package func mend() { state.withLock { $0.isCut = false } }

    private func nextHead(on connection: LocalConnection) -> String? {
        let head = connection.readHead()
        if let head { state.withLock { $0.heads.append(head) } }
        return head
    }

    private func pass(_ from: LocalConnection, to other: LocalConnection) {
        var isLost = false
        while let bytes = from.read() {
            // A stream that lost bytes stays lost once the network is back.
            isLost = isLost || state.withLock { $0.isCut }
            if !isLost, !other.write(bytes) { break }
        }
        if !isLost { other.close() }
    }

    private struct Weak: Sendable {
        weak let value: LocalProxy?
        init(_ value: LocalProxy) { self.value = value }
    }

    private final class Box: Sendable {
        let proxy = Mutex<Weak?>(nil)
    }
}
