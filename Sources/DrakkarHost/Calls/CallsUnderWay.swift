import DrakkarProtocol
import Synchronization

final class CallsUnderWay<Caller: Hashable & Sendable>: Sendable {
    final class Place: Sendable {
        private let release: @Sendable () -> Void
        private let isOver = Atomic(false)

        fileprivate init(release: @escaping @Sendable () -> Void) { self.release = release }

        // An answer whose client went away before it began.
        deinit { end() }

        func end() {
            if !isOver.exchange(true, ordering: .acquiringAndReleasing) { release() }
        }
    }

    private let counts = Mutex<[Caller: Int]>([:])

    func begin(of key: Caller, atMost limit: Int) throws(HostError) -> Place {
        let isTaken = counts.withLock { counts in
            guard counts[key, default: 0] < limit else { return false }
            counts[key, default: 0] += 1
            return true
        }
        guard isTaken else { throw .refused(.tooMuchAtOnce) }
        return Place { [weak self] in
            self?.counts.withLock { counts in
                let left = counts[key, default: 1] - 1
                counts[key] = left > 0 ? left : nil
            }
        }
    }
}
