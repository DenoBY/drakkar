import DrakkarTestSupport
import Foundation
import Testing
import UserNotifications

@testable import DrakkarServices

// The notification center needs an app bundle, which `swift test` does not have; only the
// content and the count streams are checked here.
@Suite("User notifier", .hangGuard)
struct NotifierTests {
    @Test("The content carries the tab, the notice and the badge mark for the click handler")
    func content() {
        let notice = UUID()
        let notification = BannerNotification(
            category: .needsYou,
            tabID: "tab-4",
            title: "sundial · ws-1",
            body: "Claude needs you",
            notice: notice,
            countsInBadge: true
        )
        let content = UserNotifier.content(for: notification)
        #expect(content.title == "sundial · ws-1")
        #expect(content.body == "Claude needs you")
        #expect(content.threadIdentifier == "tab-4")
        #expect(content.userInfo[BannerNotification.tabKey] as? String == "tab-4")
        #expect(content.userInfo[BannerNotification.noticeKey] as? String == notice.uuidString)
        #expect(content.userInfo[BannerNotification.badgeKey] != nil)
    }

    @Test("Only a process inside an .app bundle with an identifier uses the notification center")
    func canPostOnlyFromApp() {
        let app = URL(filePath: "/Applications/Drakkar.app", directoryHint: .isDirectory)
        let bare = URL(filePath: "/Users/me/drakkar/.build/debug", directoryHint: .isDirectory)
        #expect(UserNotifier.canPost(bundleURL: app, bundleIdentifier: "dev.drakkar"))
        #expect(!UserNotifier.canPost(bundleURL: bare, bundleIdentifier: nil))
        #expect(!UserNotifier.canPost(bundleURL: bare, bundleIdentifier: "dev.drakkar"))
        #expect(!UserNotifier.canPost(bundleURL: app, bundleIdentifier: nil))
    }

    @Test("A launch posts through the notification center only from an .app that posts notifications")
    func launchNotifier() {
        let app = URL(filePath: "/Applications/Drakkar.app", directoryHint: .isDirectory)
        let bare = URL(filePath: "/Users/me/drakkar/.build/debug", directoryHint: .isDirectory)
        func notifier(posts: Bool, _ bundle: URL, _ identifier: String?) -> any Notifier {
            UserNotifier.forLaunch(posts: posts, bundleURL: bundle, bundleIdentifier: identifier) { _ in }
        }
        #expect(notifier(posts: true, app, "dev.drakkar") is UserNotifier)
        #expect(notifier(posts: true, bare, nil) is SilentNotifier)
        #expect(notifier(posts: false, app, "dev.drakkar") is SilentNotifier)
        #expect(UserNotifier.forLaunch(posts: true) { _ in } is SilentNotifier, "the test process is a bare binary")
    }

    @Test("A notification without a tab is grouped by its category and does not count in the badge")
    func categoryThread() {
        let notification = BannerNotification(category: .app, title: "Drakkar lost touch with claude", body: "")
        let content = UserNotifier.content(for: notification)
        #expect(content.threadIdentifier == "category.app")
        #expect(content.userInfo[BannerNotification.tabKey] == nil)
        #expect(content.userInfo[BannerNotification.badgeKey] == nil)
    }

    @Test("Every post gets a new identifier that still names its tab")
    func identifier() {
        let first = UserNotifier.newIdentifier(of: "tab-4")
        #expect(first != UserNotifier.newIdentifier(of: "tab-4"))
        #expect(UserNotifier.tab(of: first) == "tab-4")
        #expect(UserNotifier.tab(of: UserNotifier.newIdentifier(of: "a.b")) == "a.b")
        #expect(UserNotifier.tab(of: "tab-4") == nil)
        #expect(UserNotifier.tab(of: "tab-4.not-a-uuid") == nil)
    }

    @Test("The count stream starts at zero without touching the notification center")
    func initialCount() async {
        var counts = await UserNotifier().pendingCounts().makeAsyncIterator()
        #expect(await counts.next() == 0)
    }

    @Test("Refresh drops dismissed tabs but keeps one posted again while the list was read")
    func reconciled() {
        let before = ["kept": 1, "dismissed": 2, "reposted": 3]
        let now = ["kept": 1, "dismissed": 2, "reposted": 5, "new": 6]
        let result = UserNotifier.reconciled(now, before: before, delivered: ["kept"])
        #expect(result == ["kept": 1, "reposted": 5, "new": 6])
    }

    @Test("Refresh keeps a tab only for a delivered notification that counts; a tab with both counts once")
    func badgeTabs() {
        let delivered: [UserNotifier.Delivered] = [
            (UserNotifier.newIdentifier(of: "asks"), true),
            (UserNotifier.newIdentifier(of: "both"), true),
            (UserNotifier.newIdentifier(of: "both"), false),
            (UserNotifier.newIdentifier(of: "created"), false),
            ("not-ours", true),
        ]
        #expect(UserNotifier.badgeTabs(of: delivered) == ["asks", "both"])
    }

    @Test("Only notifications turned off read as denied; quiet and provisional ones still show")
    func permission() {
        #expect(UserNotifier.permission(of: .denied) == .denied)
        #expect(UserNotifier.permission(of: .notDetermined) == .notDetermined)
        #expect(UserNotifier.permission(of: .authorized) == .allowed)
        #expect(UserNotifier.permission(of: .provisional) == .allowed)
    }
}
