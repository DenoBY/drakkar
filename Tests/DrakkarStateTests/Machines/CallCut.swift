import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization

/// Cuts the app's connection to its host right after a call the test names went out, whole, or right before it would,
/// and keeps every later connection down until ``heal()``: a drop at the moment a test chooses, whatever the run's
/// load, as `CuttableTransport` does by the bytes sent.
nonisolated final class CallCut: Sendable {
    private struct State {
        /// The method whose call cuts the connection once it went out.
        var method: String?
        /// The method whose call cuts the connection in its place: the host never reads it.
        var before: String?
        var didCut = false
        /// True while every connection closes at its first send.
        var down = false
        /// True while every send waits for ``heal()``: a connection stays in its handshake.
        var stalled = false
        /// The method whose calls wait for ``heal()`` before they go out; the other calls go.
        var held: String?
        /// The sends that waited so.
        var stalledSends = 0
        var healed: [CheckedContinuation<Void, Never>] = []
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

    /// Cuts the connection when the next call of the method named `method` would go out, in its place.
    func arm(before method: String) {
        state.withLock { $0.before = method }
    }

    /// Whether the connection was cut.
    var didCut: Bool { state.withLock { $0.didCut } }

    /// Holds every send until ``heal()`` from now on, in place of closing the connection: the app stays connecting,
    /// and a call waits for the connection without going out.
    func stall() {
        state.withLock { $0.stalled = true }
    }

    /// Holds each call of the method named `method` until ``heal()`` from now on; the other calls go.
    func hold(_ method: String) {
        state.withLock { $0.held = method }
    }

    /// How many sends waited for ``heal()``.
    var stalledSends: Int { state.withLock { $0.stalledSends } }

    /// Lets the app connect again.
    func heal() {
        let waiting = state.withLock { state in
            state.down = false
            state.stalled = false
            state.held = nil
            defer { state.healed = [] }
            return state.healed
        }
        for continuation in waiting { continuation.resume() }
    }

    /// Returns once the frames of `bytes` may go: at once unless the cut stalls them or holds a call among them.
    fileprivate func waitWhileStalled(_ bytes: [UInt8]) async {
        let held = state.withLock { $0.held }
        let holds = held.map { Self.methods(in: bytes).contains($0) } ?? false
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let stalled = state.withLock { state in
                guard state.stalled || (holds && state.held != nil) else { return false }
                state.stalledSends += 1
                state.healed.append(continuation)
                return true
            }
            if !stalled { continuation.resume() }
        }
    }

    /// Whether a send goes through: no while the connection is down.
    fileprivate var isDown: Bool { state.withLock { $0.down } }

    /// Takes the frames that went out; true when one was the call to cut after, which puts the connection down.
    fileprivate func cuts(after bytes: [UInt8]) -> Bool {
        let methods = Self.methods(in: bytes)
        return state.withLock { state in
            guard let armed = state.method, methods.contains(armed) else { return false }
            state.method = nil
            state.didCut = true
            state.down = true
            return true
        }
    }

    /// Takes the frames about to go out; true when one is the call to cut before, which puts the connection down.
    fileprivate func cuts(before bytes: [UInt8]) -> Bool {
        let methods = Self.methods(in: bytes)
        return state.withLock { state in
            guard let armed = state.before, methods.contains(armed) else { return false }
            state.before = nil
            state.didCut = true
            state.down = true
            return true
        }
    }

    /// The methods of the calls among the frames of `bytes`.
    private static func methods(in bytes: [UInt8]) -> [String] {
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
        return methods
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
        await cut.waitWhileStalled(bytes)
        guard !cut.isDown, !cut.cuts(before: bytes) else {
            await base.close()
            throw TransportClosed()
        }
        try await base.send(bytes)
        // The call went out whole: the host reads it before the end of the connection.
        if cut.cuts(after: bytes) { await base.close() }
    }

    func close() async { await base.close() }
}
