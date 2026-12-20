import DrakkarProtocol
import Synchronization

/// The engine as the services it made reach it back: weakly, so none of them keeps it alive.
final class EngineLink: Sendable {
    private struct Reach {
        let call: @Sendable () -> HostEngine?
    }

    private let reach = Mutex<Reach?>(nil)

    /// Reaches the engine through `reach` from now on.
    func follow(_ reach: @escaping @Sendable () -> HostEngine?) {
        self.reach.withLock { $0 = Reach(call: reach) }
    }

    /// The engine.
    ///
    /// - Throws: `HostError.offline` before the engine follows or once it is gone.
    func engine() throws(HostError) -> HostEngine {
        guard let engine = reach.withLock({ $0 })?.call() else { throw HostError.offline }
        return engine
    }
}
