#if DEBUG
import DrakkarHost
import DrakkarLink
import DrakkarRelayStandIns
import Synchronization

/// The relay of a scenario, its rooms in memory: no scenario reaches the real one.
nonisolated final class ScenarioRelay: Sendable {
    private final class Gate: Sendable {
        let isHeld = Mutex(false)

        func wait() async {
            while isHeld.withLock({ $0 }), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
        }
    }

    let network: FakeRelayNetwork
    private let gate = Gate()

    init() {
        network = FakeRelayNetwork(waitBeforeOpening: { [gate] in await gate.wait() })
    }

    func holdConnections() {
        gate.isHeld.withLock { $0 = true }
    }

    func letConnect() {
        gate.isHeld.withLock { $0 = false }
    }

    func expireCode() {
        openCodes.forEach { $0.expire() }
    }

    var openCodes: [FakeRelay] {
        network.rooms.compactMap { room in
            if case .code = room { network.relay(in: room) } else { nil }
        }.filter { $0.isMade && !$0.isBurned }
    }
}
#endif
