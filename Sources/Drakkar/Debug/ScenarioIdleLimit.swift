#if DEBUG
import DrakkarHost
import Synchronization

nonisolated final class ScenarioIdleLimit: Sendable {
    private let limit = Mutex(AgentTurnTimings().idleLimit())

    var timings: AgentTurnTimings {
        var timings = AgentTurnTimings()
        timings.checkInterval = .milliseconds(500)
        timings.idleLimit = { [self] in limit.withLock { $0 } }
        return timings
    }

    func shorten() {
        limit.withLock { $0 = .zero }
    }

    func restore() {
        limit.withLock { $0 = AgentTurnTimings().idleLimit() }
    }
}
#endif
