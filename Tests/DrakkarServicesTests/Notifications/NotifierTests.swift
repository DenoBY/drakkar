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
}
