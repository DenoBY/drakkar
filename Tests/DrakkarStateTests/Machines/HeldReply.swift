import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization

/// Holds the host's answer to the next call of a method the test names, once it came, until ``release()``; every other
/// frame goes on: a read the host made before a change, taken by the app after it. ``HeldAnswer`` holds everything
/// after the call went out instead, which the host may not have read yet.
nonisolated final class HeldReply: Sendable {
    private struct State {
        /// The method whose next call's answer is held.
        var method: String?
        /// The id of that call, once it went out.
        var call: RequestID?
        /// The stream its answer's result comes on, once its answer came.
        var stream: UInt32?
        /// The frames held, in their order.
        var held: [Frame] = []
        var isHolding = false
        var continuation: AsyncStream<[UInt8]>.Continuation?
    }

    private let state = Mutex(State())
    /// Opens once the answer came and is held.
    let arrived = Latch()

    /// Holds the answer to the next call of `method`.
    func arm(_ method: String) {
        state.withLock { $0.method = method }
    }

    /// Lets the answer held, and what came of its stream since, go on in their order.
    func release() {
        state.withLock { state in
            state.isHolding = false
            for frame in state.held { state.continuation?.yield(frame.encoded) }
            state.held = []
        }
    }

    /// The app's end of a connection, through this hold.
    func wrap(_ transport: any HostTransport) -> any HostTransport {
        let (incoming, continuation) = AsyncStream.makeStream(of: [UInt8].self)
        state.withLock { $0.continuation = continuation }
        let pump = Task { [self] in
            var decoder = FrameDecoder()
            for await bytes in transport.incoming {
                decoder.append(bytes)
                while let frame = try? decoder.next() { take(frame) }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in pump.cancel() }
        return Held(base: transport, hold: self, incoming: incoming)
    }

    /// Notes the call to hold the answer of among the frames going out.
    fileprivate func noteSent(_ bytes: [UInt8]) {
        var decoder = FrameDecoder()
        decoder.append(bytes)
        while let frame = try? decoder.next() {
            guard case .rpc(let json) = frame, case .request(let id, let method)? = try? RPCEnvelope(json: json)
            else { continue }
            state.withLock { state in
                guard state.method == method else { return }
                state.method = nil
                state.call = id
            }
        }
    }

    private func take(_ frame: Frame) {
        let arrivedNow = state.withLock { state in
            if case .rpc(let json) = frame, let call = state.call,
                case .success(let id)? = try? RPCEnvelope(json: json), id == call
            {
                state.call = nil
                state.stream = (try? JSONDecoder().decode(Answer.self, from: Data(json)))?.result.streamId
                state.isHolding = true
                state.held.append(frame)
                return true
            }
            if state.isHolding, case .data(let chunk) = frame, chunk.stream == state.stream {
                state.held.append(frame)
                return false
            }
            state.continuation?.yield(frame.encoded)
            return false
        }
        if arrivedNow { arrived.open() }
    }

    private struct Answer: Decodable {
        struct Result: Decodable {
            var streamId: UInt32?
        }

        var result: Result
    }
}

/// A connection whose answers come through a ``HeldReply``.
private struct Held: HostTransport {
    let base: any HostTransport
    let hold: HeldReply
    let incoming: AsyncStream<[UInt8]>

    func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        hold.noteSent(bytes)
        try await base.send(bytes)
    }

    func close() async { await base.close() }
}
