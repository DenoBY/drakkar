import Synchronization

final class AgentBeats: Sendable {
    private struct Listener {
        let agentID: String
        let beat: AsyncStream<Void>.Continuation
    }

    private let listeners = Mutex<[UInt64: Listener]>([:])
    private let lastID = Mutex<UInt64>(0)

    func told(of agentID: String) {
        let beats = listeners.withLock { $0.values.filter { $0.agentID == agentID }.map(\.beat) }
        for beat in beats { beat.yield() }
    }

    /// The first beat comes at once.
    func beats(of agentID: String) -> AsyncStream<Void> {
        let (beats, beat) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = lastID.withLock { last in
            last += 1
            return last
        }
        listeners.withLock { $0[id] = Listener(agentID: agentID, beat: beat) }
        beat.onTermination = { [weak self] _ in _ = self?.listeners.withLock { $0.removeValue(forKey: id) } }
        beat.yield()
        return beats
    }
}
