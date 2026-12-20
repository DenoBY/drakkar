import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

@MainActor
@Suite("Terminal notices")
struct TerminalNoticeTests {
    private let hand = HandClock()
    private let harness = Harness()
    private let effects = NoticeEffects()

    /// A project with two shell tabs: `hidden` behind `shown`, which is in front in the key window.
    private struct Shells {
        let project: ProjectStore
        let window: NoticeWindow
        let hidden: TabModel
        let shown: TabModel
    }

    /// Opens the project with its shells, the center on the hand clock, the terminal category with a sound, and
    /// records the sounds and banners the center asks for.
    private func shells() async throws -> Shells {
        let project = await harness.open()
        let hidden = project.tabState.newTab(.shell)
        let shown = project.tabState.newTab(.shell)
        project.tabState.activate(shown)
        let window = try #require(harness.store.appWindows.window(of: project))
        harness.store.appWindows.keyWindowID = window.id
        harness.store.appSettings.settings.notifications[.terminal].sound = .system("Glass")
        harness.store.noticeCenter.clock = hand.clock
        effects.follow(harness.store)
        return Shells(project: project, window: .project(window.id), hidden: hidden, shown: shown)
    }

    private func notify(_ tab: TabModel, in project: ProjectStore, title: String = "", body: String = "Build done")
        throws
    {
        let pane = try #require(tab.orderedPanes.first)
        harness.store.appNotices.terminalNotified(pane: pane, in: project, title: title, body: body)
    }

    private var center: NoticeCenter {
        harness.store.noticeCenter
    }

    @Test("A program in the tab the user looks at leaves only a history row, not missed")
    func visibleTabGoesToHistory() async throws {
        let shells = try await shells()
        try notify(shells.shown, in: shells.project)
        #expect(center.stacks.values.joined().isEmpty)
        let row = try #require(center.history.first)
        #expect(center.history.count == 1)
        #expect(row.content == NoticeContent.terminal(title: "Build done", body: ""))
        #expect(row.category == NoticeCategory.terminal)
        #expect(!row.isMissed)
        #expect(center.missedCount == 0)
        #expect(effects.all.isEmpty)
    }

    @Test("A program in a tab the user does not see shows in the key window's stack with its sound")
    func hiddenTabShowsInStack() async throws {
        let shells = try await shells()
        try notify(shells.hidden, in: shells.project, title: "make", body: "Build done")
        let notice = try #require(center.stack(in: shells.window).first)
        #expect(notice.content == NoticeContent.terminal(title: "make", body: "Build done"))
        #expect(notice.category == NoticeCategory.terminal)
        #expect(notice.source.tab == shells.hidden.id)
        #expect(notice.source.project == shells.project.project.root)
        #expect(center.history.isEmpty)
        #expect(effects.all == [.sound(.system("Glass"))])
    }

    @Test("An agent's pane tells nothing: its state is the agent's notice")
    func agentPaneTellsNothing() async throws {
        let shells = try await shells()
        let agent = shells.project.tabState.newTab(AgentKind.claude)
        shells.project.tabState.activate(shells.shown)
        let pane = try #require(agent.agentPane)
        harness.store.appNotices.terminalNotified(
            pane: pane,
            in: shells.project,
            title: "Claude Code",
            body: "Needs you"
        )
        #expect(center.stacks.values.joined().isEmpty)
        #expect(center.history.isEmpty)
        #expect(effects.all.isEmpty)
    }

    @Test("A repeat joins the notice on screen ×N without another sound")
    func repeatJoinsSilently() async throws {
        let shells = try await shells()
        for _ in 0..<3 { try notify(shells.hidden, in: shells.project) }
        let stack = center.stack(in: shells.window)
        #expect(stack.count == 1)
        #expect(stack.first?.count == 3)
        #expect(effects.all == [.sound(.system("Glass"))])
    }

    @Test("In the background a program in a loop gets one banner, its repeats join the history row")
    func backgroundRepeatsJoinOneBanner() async throws {
        let shells = try await shells()
        harness.store.appWindows.isActive = false
        for _ in 0..<3 {
            try notify(shells.hidden, in: shells.project)
            hand.advance(by: .seconds(5))
        }
        #expect(center.history.count == 1)
        #expect(center.history.first?.count == 3)
        #expect(center.history.first?.isMissed == true)
        #expect(center.missedCount == 1)
        #expect(effects.all.count == 1)
        // Quiet longer than a notice stays: the next one is news again.
        hand.advance(by: Duration.seconds(4))
        try notify(shells.hidden, in: shells.project)
        #expect(center.history.count == 2)
        #expect(effects.all.count == 2)
    }

    @Test("Title and text are cut to what a notice holds")
    func longTextIsCut() async throws {
        let shells = try await shells()
        let long = String(repeating: "a", count: 500)
        try notify(shells.hidden, in: shells.project, title: long, body: "  \(long)\n")
        guard case .terminal(let title, let body)? = center.stack(in: shells.window).first?.content else {
            Issue.record("No terminal notice")
            return
        }
        #expect(title.count == AppNotices.terminalNoticeLimit)
        #expect(title.hasSuffix("…"))
        #expect(body == title)
    }
}
