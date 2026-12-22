import DrakkarTestSupport
import Foundation
import Synchronization

#if canImport(Glibc)
    import Glibc
#endif

final class LoopbackHTTPServer: Sendable {
    struct Request: Sendable {
        var method: String
        var target: String
        var headersByLowercaseName: [String: String]
        var body: Data
    }

    struct Reply: Sendable {
        var status: Int
        var headers: [String: String] = [:]
        var body = ""
        var staysOpenUntilClientLeaves = false
    }

    private struct State {
        var requests: [Request] = []
        var clientsGone = 0
        var isStopped = false
    }

    private final class Shared: Sendable {
        let state = Mutex(State())
        let answer: @Sendable (Request) -> Reply

        init(answer: @escaping @Sendable (Request) -> Reply) {
            self.answer = answer
        }
    }

    /// `HostCurl` looks for `curl` in these folders alone; the Swift image of `check_shared_linux.sh` has none.
    static let curlAvailable = ["/usr/local/bin", "/usr/bin", "/bin"].contains {
        FileManager.default.isExecutableFile(atPath: "\($0)/curl")
    }

    let address: String
    private let shared: Shared

    var requests: [Request] { shared.state.withLock { $0.requests } }
    var clientsGone: Int { shared.state.withLock { $0.clientsGone } }

    init(answer: @escaping @Sendable (Request) -> Reply) throws {
        #if canImport(Glibc)
            signal(SIGPIPE, SIG_IGN)
            let listener = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
            let listener = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard listener >= 0 else { throw Self.lastError }
        var place = sockaddr_in()
        place.sin_family = sa_family_t(AF_INET)
        place.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isListening = withUnsafeMutablePointer(to: &place) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, length) == 0 && listen(listener, 16) == 0 && getsockname(listener, $0, &length) == 0
            }
        }
        guard isListening else {
            let error = Self.lastError
            close(listener)
            throw error
        }
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        address = "http://127.0.0.1:\(UInt16(bigEndian: place.sin_port))/mcp"
        let shared = Shared(answer: answer)
        self.shared = shared
        Thread.detachNewThread { Self.accept(on: listener, shared) }
    }

    deinit {
        stop()
    }

    func stop() {
        shared.state.withLock { $0.isStopped = true }
    }

    private static var lastError: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    private static func accept(on listener: Int32, _ shared: Shared) {
        defer { close(listener) }
        while !shared.state.withLock({ $0.isStopped }) {
            // A closed descriptor does not wake `accept` on Linux: the thread looks at the stop between short waits.
            guard isReadable(listener, within: 50) else { continue }
            #if canImport(Glibc)
                let connection = Glibc.accept(listener, nil, nil)
            #else
                let connection = Darwin.accept(listener, nil, nil)
                var on: Int32 = 1
                setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            #endif
            guard connection >= 0 else { continue }
            _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
            Thread.detachNewThread {
                serve(connection, shared)
                close(connection)
            }
        }
    }

    private static func isReadable(_ descriptor: Int32, within milliseconds: Int32) -> Bool {
        var waited = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        return poll(&waited, 1, milliseconds) > 0
    }

    private static func serve(_ connection: Int32, _ shared: Shared) {
        guard let request = readRequest(from: connection) else { return }
        shared.state.withLock { $0.requests.append(request) }
        let reply = shared.answer(request)
        var headers = reply.headers
        if !reply.staysOpenUntilClientLeaves { headers["Content-Length"] = "\(reply.body.utf8.count)" }
        headers["Connection"] = "close"
        let lines = ["HTTP/1.1 \(reply.status) Status"] + headers.map { "\($0.key): \($0.value)" } + ["", reply.body]
        write(Data(lines.joined(separator: "\r\n").utf8), to: connection)
        guard reply.staysOpenUntilClientLeaves else { return }
        while !shared.state.withLock({ $0.isStopped }) {
            guard isReadable(connection, within: 50) else { continue }
            if readPiece(from: connection).isEmpty {
                shared.state.withLock { $0.clientsGone += 1 }
                return
            }
        }
    }

    private static func readRequest(from connection: Int32) -> Request? {
        var received = Data()
        let headEnd: Range<Data.Index>
        while true {
            if let end = received.range(of: Data("\r\n\r\n".utf8)) {
                headEnd = end
                break
            }
            let piece = readPiece(from: connection)
            guard !piece.isEmpty else { return nil }
            received.append(piece)
        }
        guard let head = String(bytes: received[..<headEnd.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().components(separatedBy: " ")
        guard start.count == 3 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let value = line[line.index(after: colon)...]
            headers[line[..<colon].lowercased()] = value.trimmingCharacters(in: .whitespaces)
        }
        var body = Data(received[headEnd.upperBound...])
        let length = headers["content-length"].flatMap { Int($0) } ?? 0
        while body.count < length {
            let piece = readPiece(from: connection)
            guard !piece.isEmpty else { return nil }
            body.append(piece)
        }
        return Request(method: start[0], target: start[1], headersByLowercaseName: headers, body: body)
    }

    private static func readPiece(from connection: Int32) -> Data {
        var buffer = [UInt8](repeating: 0, count: 65536)
        let count = read(connection, &buffer, buffer.count)
        return Data(buffer.prefix(max(count, 0)))
    }

    private static func write(_ bytes: Data, to connection: Int32) {
        try? FileHandle(fileDescriptor: connection, closeOnDealloc: false).write(contentsOf: bytes)
    }
}
