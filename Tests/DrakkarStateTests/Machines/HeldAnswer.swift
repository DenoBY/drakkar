import DrakkarProtocol
import Foundation
import Synchronization

/// Holds what the host sends the app once the app's next call of a method the test names went out, until
/// ``release()``: the app reads the answer only after the test changed the window, while the host took the call as the
/// window was when it asked.
nonisolated final class HeldAnswer: Sendable {
    private struct State {
        /// The method whose next call holds what comes back.
        var method: String?
        /// True once that call went out.
        var sent = false
        /// True while what comes back waits.
        var holding = false
        var released: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    /// The app's end of a connection, through this hold.
    func wrap(_ transport: any HostTransport) -> any HostTransport {
        Held(base: transport, hold: self)
    }

    /// Holds what comes back once the next call of the method named `method` went out.
    func arm(_ method: String) {
        state.withLock { $0.method = method }
    }

    /// Whether what the host sent waits now.
    var isHolding: Bool { state.withLock { $0.holding } }

    /// Lets what the host sent through, in order, and all it sends from now on.
    func release() {
        let waiting = state.withLock { state in
            state.method = nil
            state.sent = false
            state.holding = false
            defer { state.released = [] }
            return state.released
        }
        for continuation in waiting { continuation.resume() }
    }

    /// Notes the calls among the frames of `bytes` the app sends.
    fileprivate func sending(_ bytes: [UInt8]) {
        let methods = Self.methods(in: bytes)
        state.withLock { state in
            if let method = state.method, methods.contains(method) { state.sent = true }
        }
    }

    /// Returns once what the host sent may reach the app: at once unless the call armed went out.
    fileprivate func waitIfHeld() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let held = state.withLock { state in
                guard state.sent else { return false }
                state.holding = true
                state.released.append(continuation)
                return true
            }
            if !held { continuation.resume() }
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

/// A connection whose host side reaches the app through a ``HeldAnswer``.
private struct Held: HostTransport {
    let base: any HostTransport
    let hold: HeldAnswer

    var incoming: AsyncStream<[UInt8]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [UInt8].self)
        let task = Task { [base, hold] in
            for await bytes in base.incoming {
                await hold.waitIfHeld()
                continuation.yield(bytes)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        hold.sending(bytes)
        try await base.send(bytes)
    }

    func close() async {
        await base.close()
    }
}
