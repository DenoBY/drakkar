import Synchronization

/// Without pings a cut network goes unnoticed for a quarter of an hour; the relay answers them without waking up.
package final class RelayPulse: Sendable {
    package struct Timing: Sendable {
        package var interval: Duration
        package var patience: Duration

        package init(interval: Duration = .seconds(30), patience: Duration = .seconds(10)) {
            self.interval = interval
            self.patience = patience
        }
    }

    private let timing: Timing
    private let ping: @Sendable () -> Void
    private let silent: @Sendable () -> Void
    private let heardCount = Atomic(0)
    let beating = Mutex<Task<Void, Never>?>(nil)

    package init(
        _ timing: Timing,
        ping: @escaping @Sendable () -> Void,
        silent: @escaping @Sendable () -> Void
    ) {
        self.timing = timing
        self.ping = ping
        self.silent = silent
    }

    deinit { stop() }

    package func start() {
        let patience = timing.patience
        let pause = timing.interval - patience
        let task = Task { [weak self] in
            repeat {
                guard (try? await Task.sleep(for: pause)) != nil else { return }
            } while await self?.beat(within: patience) == true
        }
        beating.withLock { $0 = task }
    }

    package func stop() {
        beating.withLock { $0 }?.cancel()
    }

    /// Any message counts as an answer: the pong of a slow network waits behind them.
    package func heard() {
        heardCount.add(1, ordering: .relaxed)
    }

    @discardableResult
    package func beatNow(within patience: Duration) -> Task<Void, Never> {
        Task { [weak self] in _ = await self?.beat(within: patience) }
    }

    private func beat(within patience: Duration) async -> Bool {
        let before = heardCount.load(ordering: .relaxed)
        ping()
        // Time the machine sleeps does not count: the answer may be waiting to be read.
        guard (try? await Task.sleep(for: patience, clock: .suspending)) != nil else { return false }
        guard heardCount.load(ordering: .relaxed) != before else {
            silent()
            return false
        }
        return true
    }
}
