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
    /// The calls the host is made to refuse next, as of a method it does not know: by method, which params.
    private let refusing = Mutex<[String: @Sendable (JSONValue) -> Bool]>([:])

    /// The calls sent so far.
    var sent: [Call] { calls.withLock { $0 } }

    /// The app's end of a connection, through this log.
    func wrap(_ transport: any HostTransport) -> any HostTransport {
        Logged(base: transport, log: self)
    }

    /// Has the host refuse the next call of `method` whose params are `matching`.
    func refuseNext<Params, Result>(
        _ method: RPCMethod<Params, Result>,
        matching: @escaping @Sendable (JSONValue) -> Bool = { _ in true }
    ) {
        refusing.withLock { $0[method.name] = matching }
    }

    /// Keeps the call of `frame` and returns the frame to send: a call to refuse goes out under a method no host knows.
    fileprivate func keep(_ frame: Frame) -> Frame {
        guard case .rpc(let json) = frame,
            let request = try? JSONDecoder().decode(Request.self, from: Data(json)),
            let method = request.method
        else { return frame }
        let params = request.params ?? .null
        calls.withLock { $0.append(Call(method: method, params: params)) }
        let refused = refusing.withLock { refusing in
            guard let matching = refusing[method], matching(params) else { return false }
            refusing[method] = nil
            return true
        }
        guard refused,
            var object = try? JSONSerialization.jsonObject(with: Data(json)) as? [String: Any]
        else { return frame }
        object["method"] = "refused.\(method)"
        guard let renamed = try? JSONSerialization.data(withJSONObject: object) else { return frame }
        return .rpc([UInt8](renamed))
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
        var sent: [UInt8] = []
        var changed = false
        while let frame = try? decoder.next() {
            let kept = log.keep(frame)
            if kept != frame { changed = true }
            kept.encode(into: &sent)
        }
        try await base.send(changed ? sent : bytes)
    }

    func close() async { await base.close() }
}
