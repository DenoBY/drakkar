import DrakkarHost
import DrakkarProtocol
import Synchronization

package final class TestPower: PowerSource {
    private let power: Mutex<MachinePower?>
    private let stream = AsyncStream.makeStream(of: Void.self)

    package init(_ power: MachinePower?) {
        self.power = Mutex(power)
    }

    package var current: MachinePower? { power.withLock { $0 } }

    package func changes() -> AsyncStream<Void> { stream.stream }

    package func turn(to power: MachinePower) {
        self.power.withLock { $0 = power }
        stream.continuation.yield()
    }
}
