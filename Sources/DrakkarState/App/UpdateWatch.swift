import Foundation

/// Looks for a newer version while a downloaded one waits for its installation, when Sparkle does not.
///
/// It also times the next try after a newer version failed to replace the downloaded one. Both only with automatic
/// updates on.
package final class UpdateWatch {
    /// The longest wait before another try.
    private static let retryDelay = Duration.seconds(3600)

    private let interval: () -> Duration
    private let isNewerOut: @MainActor (UpdateOffer) async -> Bool
    private let replace: (UpdateOffer) -> Void
    private let tryAgain: () -> Void
    private let wait: @Sendable (Duration) async -> Void

    private var waiting: UpdateOffer?
    private var isAutomatic = false
    private var isPaused = false
    private var look: Task<Void, Never>?
    private var retry: Task<Void, Never>?

    /// Creates the watch; it looks once an update waits and automatic updates are on.
    ///
    /// - Parameters:
    ///   - interval: How often the updater checks by itself.
    ///   - isNewerOut: Whether a version newer than the waiting one is out; false also when that is not known.
    ///   - replace: Replaces the waiting update by the newer one.
    ///   - tryAgain: Checks for the newer version again.
    ///   - wait: Waits, returning early when cancelled.
    package init(
        interval: @escaping () -> Duration,
        isNewerOut: @escaping @MainActor (UpdateOffer) async -> Bool,
        replace: @escaping (UpdateOffer) -> Void,
        tryAgain: @escaping () -> Void,
        wait: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.interval = interval
        self.isNewerOut = isNewerOut
        self.replace = replace
        self.tryAgain = tryAgain
        self.wait = wait
    }

    deinit {
        look?.cancel()
        retry?.cancel()
    }

    package func setAutomatic(_ automatic: Bool) {
        guard automatic != isAutomatic else { return }
        isAutomatic = automatic
        if automatic {
            startLooking()
        } else {
            stop()
        }
    }

    /// `offer` is downloaded and waits for a restart or a quit.
    package func waits(_ offer: UpdateOffer) {
        retry?.cancel()
        guard waiting?.version != offer.version else { return }
        waiting = offer
        isPaused = false
        startLooking()
    }

    /// The user chose to restart into the waiting update: nothing replaces it, however long the quit's questions stay.
    package func pause() {
        isPaused = true
        look?.cancel()
    }

    /// The restart was refused: the update waits on.
    package func resume() {
        guard isPaused else { return }
        isPaused = false
        startLooking()
    }

    /// No downloaded update waits any more.
    package func waitsNoMore() {
        waiting = nil
        isPaused = false
        look?.cancel()
    }

    /// Tries again in about an hour, in place of the try timed before.
    package func tryLater() {
        retry?.cancel()
        guard isAutomatic else { return }
        let delay = min(Self.retryDelay, interval())
        retry = Task { [weak self, wait] in
            await wait(delay)
            guard !Task.isCancelled else { return }
            self?.tryAgain()
        }
    }

    /// Drops the timed try.
    package func triesNoMore() {
        retry?.cancel()
    }

    private func stop() {
        look?.cancel()
        retry?.cancel()
    }

    private func startLooking() {
        look?.cancel()
        guard isAutomatic, !isPaused, let waiting else { return }
        look = Task { [weak self, wait, interval, isNewerOut] in
            while !Task.isCancelled {
                await wait(interval())
                guard !Task.isCancelled else { return }
                guard await isNewerOut(waiting), !Task.isCancelled else { continue }
                self?.waiting = nil
                self?.replace(waiting)
                return
            }
        }
    }
}
