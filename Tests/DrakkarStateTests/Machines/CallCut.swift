import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization

/// Cuts the app's connection to its host right after a call the test names went out, whole, and keeps every later
/// connection down until ``heal()``: a drop at the moment a test chooses, whatever the run's load, as
/// `CuttableTransport` does by the bytes sent.
nonisolated final class CallCut: Sendable {
    private struct State {
        /// The method whose call cuts the connection once it went out.
        var method: String?
        var didCut = false
        /// True while every connection closes at its first send.
        var down = false
    }

    private let state = Mutex(State())

    /// The app's end of a connection, through this cut.
    func wrap(_ transport: any HostTransport) -> any HostTransport {
        Cut(base: transport, cut: self)
    }

    /// Cuts the connection once the next call of the method named `method` went out.
    func arm(after method: String) {
        state.withLock { $0.method = method }
    }

    /// Whether the connection was cut.
    var didCut: Bool { state.withLock { $0.didCut } }

    /// Lets the app connect again.
    func heal() {
        state.withLock { $0.down = false }
    }

    /// Whether a send goes through: no while the connection is down.
    fileprivate var isDown: Bool { state.withLock { $0.down } }

    /// Takes the frames that went out; true when one was the call to cut after, which puts the connection down.
    fileprivate func cuts(after bytes: [UInt8]) -> Bool {
        var decoder = FrameDecoder()
        decoder.append(bytes)
        var methods: [String] = []
        while let frame = try? decoder.next() {
            guard case .rpc(let json) = frame,
                let request = try? JSONDecoder().decode(Request.self, from: Data(json)),
                let method = request.method
            else { continue }
            methods.append(method)
        }
        return state.withLock { state in
            guard let armed = state.method, methods.contains(armed) else { return false }
            state.method = nil
            state.didCut = true
            state.down = true
            return true
        }
    }

    private struct Request: Decodable {
        var method: String?
    }
}

/// A connection whose app side sends through a ``CallCut``.
private struct Cut: HostTransport {
    let base: any HostTransport
    let cut: CallCut

    var incoming: AsyncStream<[UInt8]> { base.incoming }

    func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        guard !cut.isDown else {
            await base.close()
            throw TransportClosed()
        }
        try await base.send(bytes)
        // The call went out whole: the host reads it before the end of the connection.
        if cut.cuts(after: bytes) { await base.close() }
    }

    func close() async { await base.close() }
}
