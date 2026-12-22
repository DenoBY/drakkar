import DrakkarProtocol
import Synchronization

/// The engine as the services it made reach it back: weakly, so none of them keeps it alive, and only as the
/// protocol of what each uses (``EngineReach``).
final class EngineLink: Sendable {
    private struct Reach {
        let call: @Sendable () -> HostEngine?
    }

    private let reach = Mutex<Reach?>(nil)

    /// Reaches the engine through `reach` from now on.
    func follow(_ reach: @escaping @Sendable () -> HostEngine?) {
        self.reach.withLock { $0 = Reach(call: reach) }
    }

    func narrowed<Engine>(_ narrow: @escaping @Sendable (HostEngine) -> Engine) -> EngineReach<Engine> {
        EngineReach { () throws(HostError) in
            guard let engine = self.reach.withLock({ $0 })?.call() else { throw HostError.offline }
            return narrow(engine)
        }
    }
}

struct EngineReach<Engine>: Sendable {
    fileprivate let reach: @Sendable () throws(HostError) -> Engine

    /// The engine.
    ///
    /// - Throws: `HostError.offline` before the engine follows or once it is gone.
    func callAsFunction() throws(HostError) -> Engine {
        try reach()
    }
}
