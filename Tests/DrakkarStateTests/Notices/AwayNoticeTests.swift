import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// What the servers did while this Mac was away, told as one notice that goes by the user's switches of needs-you
/// or finished.
@MainActor
@Suite("The notice of what happened while this Mac was away")
struct AwayNoticeTests {
    private let hand = HandClock()
    private let harness = Harness()
    private let effects = NoticeEffects(performs: true)

    private static let waiting = AwaySummary(since: "12:03", events: 3, waiting: 1, machines: ["HardBox"])
    private static let quiet = AwaySummary(since: "12:03", events: 1, waiting: 0, machines: ["HardBox"])

    /// Opens a project in the key window, puts the center on the hand clock and records the sounds and banners it
    /// asks for, which still reach the app.
    private func window() async throws -> NoticeWindow {
        let project = await harness.open()
        let window = try #require(harness.store.appWindows.window(of: project))
        harness.store.appWindows.keyWindowID = window.id
        let center = harness.store.noticeCenter
        center.clock = hand.clock
        effects.follow(harness.store)
        var notifications = NotificationSettings()
        notifications[.needsYou] = NoticeCategorySettings(inWindow: true, macOS: true, sound: .system("Glass"))
        notifications[.finished] = NoticeCategorySettings(inWindow: true, macOS: true, sound: .system("Pop"))
        harness.store.appSettings.settings.notifications = notifications
        return .project(window.id)
    }

    private var center: NoticeCenter {
        harness.store.noticeCenter
    }

    /// The notice and sound of a banner the center asks for; `nil` for a sound of its own.
    private static func banner(_ effect: NoticeEffect) -> (notice: UUID, sound: NotificationSound)? {
        if case .banner(let notice, let sound) = effect { (notice.id, sound) } else { nil }
    }

    private var banners: [BannerNotification] {
        harness.notifier.posted.withLock { $0 }
    }

    @Test("An agent that waits makes it needs-you: a toast with its sound in front, a banner with it only behind")
    func waitingNeedsYou() async throws {
        let window = try await window()
        let shown = harness.store.appNotices.tellAway(Self.waiting)
        #expect(center.stack(in: window).map(\.id) == [shown])
        #expect(center.notice(shown)?.category == .needsYou)
        #expect(effects.all == [.sound(.system("Glass"))])

        harness.store.appWindows.isActive = false
        let behind = harness.store.appNotices.tellAway(Self.waiting)
        #expect(center.stack(in: window).map(\.id) == [shown])
        // The banner plays the sound: the center asks for no sound of its own.
        #expect(effects.all.count == 2)
        let asked = try #require(effects.all.last.flatMap(Self.banner))
        #expect(asked.notice == behind)
        #expect(asked.sound == .system("Glass"))
        #expect(await eventually { banners.count == 1 })
        let banner = try #require(banners.first)
        #expect(banner.category == .needsYou)
        #expect(banner.sound == .system("Glass"))
        #expect(banner.title == "While this Mac was away")
        #expect(banner.body == "3 events on your servers; 1 agent waits for an answer.")
    }

    @Test("With no agent waiting it goes by finished's switches and sound")
    func quietFinished() async throws {
        let window = try await window()
        let shown = harness.store.appNotices.tellAway(Self.quiet)
        #expect(center.stack(in: window).map(\.id) == [shown])
        #expect(center.notice(shown)?.category == .finished)
        #expect(effects.all == [.sound(.system("Pop"))])
    }

    @Test("A category with no sound shows the toast silent, and its banner too")
    func noSound() async throws {
        let window = try await window()
        harness.store.appSettings.settings.notifications[.finished].sound = .none
        let shown = harness.store.appNotices.tellAway(Self.quiet)
        #expect(center.stack(in: window).map(\.id) == [shown])
        #expect(effects.all.isEmpty)

        harness.store.appWindows.isActive = false
        harness.store.appNotices.tellAway(Self.quiet)
        #expect(await eventually { banners.count == 1 })
        #expect(banners.first?.sound == NotificationSound.none)
        #expect(!effects.all.contains { $0 == .sound(.none) })
    }

    @Test("A category kept out of the window shows no toast and plays nothing; the history keeps it, not missed")
    func outOfTheWindow() async throws {
        let window = try await window()
        harness.store.appSettings.settings.notifications[.needsYou].inWindow = false
        let told = harness.store.appNotices.tellAway(Self.waiting)
        #expect(center.stack(in: window).isEmpty)
        #expect(center.history.map(\.id) == [told])
        // The bell's own row of the summary counts it until the history is opened.
        #expect(center.missedCount == 0)
        #expect(effects.all.isEmpty)
    }
}
