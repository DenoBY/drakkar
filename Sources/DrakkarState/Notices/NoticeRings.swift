import DrakkarModel
import DrakkarProtocol
import Foundation

package nonisolated enum NoticeNews: Hashable, Sendable {
    case host(UUID)
    /// The Inbox tells of its items itself, not by the host's notices.
    case inboxItem(UUID)
}

/// The sounds and banners of news that came while the user was away: silent once a device showed the same.
nonisolated struct NoticeRings {
    private struct Held {
        let effect: NoticeEffect
        let notice: UUID
        let news: NoticeNews
        let until: ContinuousClock.Instant
    }

    /// Longer than a push takes to a device and its word back.
    static let wait = Duration.seconds(15)

    private var held: [Held] = []
    private var shown: [NoticeNews: ContinuousClock.Instant] = [:]

    var next: ContinuousClock.Instant? { held.map(\.until).min() }

    mutating func hold(
        _ effect: NoticeEffect,
        of notice: UUID,
        about news: NoticeNews,
        at now: ContinuousClock.Instant
    ) {
        if let shownAt = shown[news], now - shownAt < Self.wait { return }
        held.append(Held(effect: effect, notice: notice, news: news, until: now + Self.wait))
    }

    mutating func shownOnDevice(_ news: NoticeNews, at now: ContinuousClock.Instant) {
        held.removeAll { $0.news == news }
        shown = shown.filter { now - $0.value < Self.wait }
        shown[news] = now
    }

    mutating func over(_ notice: UUID) {
        held.removeAll { $0.notice == notice }
    }

    mutating func due(at now: ContinuousClock.Instant) -> [NoticeEffect] {
        let due = held.filter { $0.until <= now }
        held.removeAll { $0.until <= now }
        return due.map(\.effect)
    }
}
