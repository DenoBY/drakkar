import DrakkarProtocol
import Foundation
import Synchronization

/// Holds the app's `workspace.merge` calls back from its host until a call of `workspace.merge.stop` went past them, or
/// `window` passed: the host takes a merge as its asker stops it, whatever the run's load.
nonisolated final class HeldMerge: Sendable {
    private struct State {
        var held: [Frame] = []
        var stopsSent = 0
    }

    private let state = Mutex(State())
    private let window: Duration

    init(window: Duration = .seconds(2)) {
        self.window = window
    }

    /// How many stops of a merge went out.
    var stopsSent: Int { state.withLock { $0.stopsSent } }

    /// How many merges wait.
    var heldMerges: Int { state.withLock { $0.held.count } }

    /// The app's end of a connection, through this hold.
    func wrap(_ transport: any HostTransport) -> any HostTransport {
        HeldMergeTransport(base: transport, hold: self)
    }

    /// What to do with a frame the app sends: false for a merge, held until a stop went out or `window` passed.
    fileprivate func pass(_ frame: Frame, base: any HostTransport) -> Bool {
        guard case .rpc(let json) = frame,
            let object = try? JSONSerialization.jsonObject(with: Data(json)) as? [String: Any],
            let method = object["method"] as? String
        else { return true }
        switch method {
        case "workspace.merge":
            state.withLock { $0.held.append(frame) }
            Task {
                try? await Task.sleep(for: window)
                await release(to: base)
            }
            return false
        case "workspace.merge.stop":
            state.withLock { $0.stopsSent += 1 }
            return true
        default:
            return true
        }
    }

    /// Sends the merges held, after what went out meanwhile.
    func release(to base: any HostTransport) async {
        let frames = state.withLock { state in
            defer { state.held = [] }
            return state.held
        }
        guard !frames.isEmpty else { return }
        var bytes: [UInt8] = []
        for frame in frames { frame.encode(into: &bytes) }
        try? await base.send(bytes)
    }
}

/// A connection whose app side sends through a ``HeldMerge``.
private struct HeldMergeTransport: HostTransport {
    let base: any HostTransport
    let hold: HeldMerge

    var incoming: AsyncStream<[UInt8]> { base.incoming }

    func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        var decoder = FrameDecoder()
        decoder.append(bytes)
        var passed: [UInt8] = []
        var stopped = false
        while let frame = try? decoder.next() {
            if hold.pass(frame, base: base) {
                frame.encode(into: &passed)
                stopped = stopped || HeldMergeTransport.isStop(frame)
            }
        }
        guard !passed.isEmpty else { return }
        try await base.send(passed)
        // The stop went out first: the merges held follow it.
        if stopped { await hold.release(to: base) }
    }

    private static func isStop(_ frame: Frame) -> Bool {
        guard case .rpc(let json) = frame,
            let object = try? JSONSerialization.jsonObject(with: Data(json)) as? [String: Any]
        else { return false }
        return object["method"] as? String == "workspace.merge.stop"
    }

    func close() async { await base.close() }
}
