import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization

/// Keeps the calls the app sends its host, in the order it sends them.
nonisolated final class HostCallLog: Sendable {
    /// One call: its method and its params as JSON.
    struct Call: Sendable {
        var method: String
        var params: JSONValue
    }

    private let calls = Mutex<[Call]>([])

    /// The calls sent so far.
    var sent: [Call] { calls.withLock { $0 } }

    /// The app's end of a connection, through this log.
    func wrap(_ transport: any HostTransport) -> any HostTransport {
        Logged(base: transport, log: self)
    }

    fileprivate func keep(_ frame: Frame) {
        guard case .rpc(let json) = frame,
            let request = try? JSONDecoder().decode(Request.self, from: Data(json)),
            let method = request.method
        else { return }
        calls.withLock { $0.append(Call(method: method, params: request.params ?? .null)) }
    }

    private struct Request: Decodable {
        var method: String?
        var params: JSONValue?
    }
}

/// A connection whose app side sends through a ``HostCallLog``.
private struct Logged: HostTransport {
    let base: any HostTransport
    let log: HostCallLog

    var incoming: AsyncStream<[UInt8]> { base.incoming }

    func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        var decoder = FrameDecoder()
        decoder.append(bytes)
        while let frame = try? decoder.next() { log.keep(frame) }
        try await base.send(bytes)
    }

    func close() async { await base.close() }
}
