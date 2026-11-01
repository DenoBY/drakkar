import Foundation
import Testing

@testable import DrakkarServices

// The notification center needs an app bundle, which `swift test` does not have; only the
// content and the count streams are checked here.
@Suite("User notifier", .timeLimit(.minutes(1)))
struct NotifierTests {
    @Test("The content carries the tab and the kind for the click handler")
    func content() {
        let notification = AgentNotification(
            kind: .needsYou,
            tabID: "tab-4",
            title: "sundial · ws-1",
            body: "Claude needs you"
        )
        let content = UserNotifier.content(for: notification)
        #expect(content.title == "sundial · ws-1")
        #expect(content.body == "Claude needs you")
        #expect(content.threadIdentifier == "tab-4")
        #expect(content.userInfo[AgentNotification.tabKey] as? String == "tab-4")
        #expect(content.userInfo[AgentNotification.kindKey] as? String == "needsYou")
        #expect(content.userInfo[AgentNotification.noticeKey] == nil)
    }

    @Test("A notification of a notice carries the notice for the click handler")
    func noticeContent() {
        let notice = UUID()
        let notification = AgentNotification(
            kind: .backlog,
            tabID: "tab-4",
            title: "sundial · ws-1",
            body: "Task added · Show the Todo count",
            notice: notice
        )
        let content = UserNotifier.content(for: notification)
        #expect(content.userInfo[AgentNotification.kindKey] as? String == "backlog")
        #expect(content.userInfo[AgentNotification.noticeKey] as? String == notice.uuidString)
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

    @Test("Only what the window marks with a ring counts in the badge, not workspaces an agent created")
    func countsInBadge() {
        #expect(AgentNotification.Kind.needsYou.countsInBadge)
        #expect(AgentNotification.Kind.finished.countsInBadge)
        #expect(AgentNotification.Kind.failed.countsInBadge)
        #expect(!AgentNotification.Kind.workspacesCreated.countsInBadge)
    }

    @Test("Refresh keeps a tab only for a delivered notification that counts; a tab with both counts once")
    func badgeTabs() {
        let delivered: [UserNotifier.Delivered] = [
            (UserNotifier.newIdentifier(of: "asks"), .needsYou),
            (UserNotifier.newIdentifier(of: "both"), .finished),
            (UserNotifier.newIdentifier(of: "both"), .workspacesCreated),
            (UserNotifier.newIdentifier(of: "created"), .workspacesCreated),
            (UserNotifier.newIdentifier(of: "unknown"), nil),
            ("not-ours", .failed),
        ]
        #expect(UserNotifier.badgeTabs(of: delivered) == ["asks", "both"])
    }
}
