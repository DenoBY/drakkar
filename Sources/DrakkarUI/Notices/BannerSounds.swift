import AppKit
import DrakkarCore

/// The sounds of the background program's banners: each starts without holding the notifier, stops at ``limit``, and
/// the program waits for them before it exits.
package final class BannerSounds {
    /// Kept until they end: a sound no one holds may stop.
    private var players: [(player: NSSound, end: ContinuousClock.Instant)] = []
    private var end = ContinuousClock.now
    /// The longest a sound plays: a user's file can be a whole song.
    private static let limit: Duration = .seconds(5)

    package init() {}

    /// Starts `sound`.
    package func play(_ sound: NotificationSound) {
        guard let player = NSSound.player(of: sound), player.play() else { return }
        let end = ContinuousClock.now + min(.seconds(player.duration), Self.limit)
        players.removeAll { !$0.player.isPlaying }
        players.append((player, end))
        self.end = max(self.end, end)
        Task {
            try? await Task.sleep(until: end, clock: .continuous)
            stopOverdue()
        }
    }

    /// Returns once every sound started ended, or played for ``limit``.
    package func played() async {
        try? await Task.sleep(until: end, clock: .continuous)
    }

    private func stopOverdue() {
        let now = ContinuousClock.now
        players.removeAll { playing in
            guard playing.end <= now else { return false }
            playing.player.stop()
            return true
        }
    }
}
