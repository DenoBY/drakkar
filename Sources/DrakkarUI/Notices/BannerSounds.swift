import AppKit
import DrakkarCore
import Synchronization

/// The sounds of the background program's banners: each starts without holding the notifier, stops at ``limit``, and
/// the program waits for them before it exits.
package nonisolated final class BannerSounds: Sendable {
    private struct Playing {
        /// Kept until they end: a sound no one holds may stop.
        var players: [(player: NSSound, end: ContinuousClock.Instant)] = []
        var end = ContinuousClock.now
    }

    private let playing = Mutex(Playing())
    /// The longest a sound plays: a user's file can be a whole song.
    private static let limit: Duration = .seconds(5)

    package init() {}

    /// Starts `sound`.
    package func play(_ sound: NotificationSound) {
        guard let player = NSSound.player(of: sound), player.play() else { return }
        let end = ContinuousClock.now + min(.seconds(player.duration), Self.limit)
        playing.withLock {
            $0.players.removeAll { !$0.player.isPlaying }
            $0.players.append((player, end))
            $0.end = max($0.end, end)
        }
        Task {
            try? await Task.sleep(until: end, clock: .continuous)
            stopOverdue()
        }
    }

    /// Returns once every sound started ended, or played for ``limit``.
    package func played() async {
        let end = playing.withLock { $0.end }
        try? await Task.sleep(until: end, clock: .continuous)
    }

    private func stopOverdue() {
        let now = ContinuousClock.now
        playing.withLock {
            $0.players.removeAll { playing in
                guard playing.end <= now else { return false }
                playing.player.stop()
                return true
            }
        }
    }
}
