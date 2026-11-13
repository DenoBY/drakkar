import DrakkarProtocol
import Foundation
import Synchronization

/// Holds back the app's first subscriptions to the host's word on workspaces, its lists' and its groups', and tells
/// whether a project read its list of workspaces while they were held.
///
/// They go on when a list is asked for, or after `window` without one: the window only lets a read that does not
/// wait show, a read that waits is never failed by it.
nonisolated final class HeldListFollowing: Sendable {
    private struct State {
        var held: [Frame] = []
        var released = false
        var listedWhileHeld = false
        var listed = false
    }

    private let state = Mutex(State())
    private let window: Duration

    init(window: Duration = .seconds(1)) {
        self.window = window
    }

    /// Whether a project asked for its list while the subscriptions were held.
    var listedWhileHeld: Bool { state.withLock { $0.listedWhileHeld } }
    /// Whether a project asked for its list at all.
    var listed: Bool { state.withLock { $0.listed } }

    /// The app's end of a connection, through this hold.
    func wrap(_ transport: any HostTransport) -> any HostTransport {
        Held(base: transport, hold: self)
    }

    /// What to do with a frame the app sends.
    fileprivate func pass(_ frame: Frame, base: any HostTransport) -> Bool {
        guard case .rpc(let json) = frame,
            let object = try? JSONSerialization.jsonObject(with: Data(json)) as? [String: Any],
            let method = object["method"] as? String
        else { return true }
        switch method {
        case "events.subscribe":
            let topics = (object["params"] as? [String: Any])?["topics"] as? [String] ?? []
            guard topics.contains(EventTopic.workspaces.rawValue) else { return true }
            let first = state.withLock { state -> Bool? in
                guard !state.released else { return nil }
                state.held.append(frame)
                return state.held.count == 1
            }
            guard let first else { return true }
            if first {
                Task {
                    try? await Task.sleep(for: window)
                    await release(to: base)
                }
            }
            return false
        case "workspace.list":
            let wasHeld = state.withLock { state in
                state.listed = true
                if !state.held.isEmpty { state.listedWhileHeld = true }
                return !state.held.isEmpty
            }
            if wasHeld { Task { await release(to: base) } }
            return true
        default:
            return true
        }
    }

    private func release(to base: any HostTransport) async {
        let frames = state.withLock { state in
            state.released = true
            defer { state.held = [] }
            return state.held
        }
        guard !frames.isEmpty else { return }
        var bytes: [UInt8] = []
        for frame in frames { frame.encode(into: &bytes) }
        try? await base.send(bytes)
    }
}

/// A connection whose app side sends through a ``HeldListFollowing``.
private struct Held: HostTransport {
    let base: any HostTransport
    let hold: HeldListFollowing

    var incoming: AsyncStream<[UInt8]> { base.incoming }

    func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        var decoder = FrameDecoder()
        decoder.append(bytes)
        var passed: [UInt8] = []
        while let frame = try? decoder.next() {
            if hold.pass(frame, base: base) { frame.encode(into: &passed) }
        }
        guard !passed.isEmpty else { return }
        try await base.send(passed)
    }

    func close() async { await base.close() }
}
