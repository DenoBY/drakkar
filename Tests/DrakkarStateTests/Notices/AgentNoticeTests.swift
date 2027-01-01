import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

@MainActor
@Suite("Agent notices")
struct AgentNoticeTests {
    /// An agent in a tab the user does not see.
    private struct HiddenAgent {
        let project: ProjectStore
        let tab: TabModel
        let pane: PaneModel
    }

    /// Opens a project with a claude tab whose agent has started, and a shell tab in front of it.
    private func hiddenAgent(_ harness: Harness) async -> HiddenAgent? {
        let project = await harness.open()
        let tab = project.tabState.newTab(.claude)
        guard let pane = tab.agentPane, await eventually({ pane.command != nil }) else { return nil }
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: pane.hookSession, agentID: pane.agentID))
        project.tabState.newTab(.shell)
        return HiddenAgent(project: project, tab: tab, pane: pane)
    }

    private func askPermission(_ harness: Harness, _ pane: PaneModel) {
        harness.store.handle(
            ClaudeHookEvent(
                name: .permissionRequest,
                sessionID: pane.hookSession,
                agentID: pane.agentID,
                toolName: "Bash",
                toolInput: ClaudeHookEvent.ToolInput(command: "npm test")
            )
        )
    }

    @Test("In front, an agent in another tab gets a notice in the key window and no macOS notification")
    func inAppWhileActive() async throws {
        let harness = Harness()
        let agent = try #require(await hiddenAgent(harness))
        let project = agent.project
        let tab = agent.tab
        let pane = agent.pane
        let window = try #require(harness.store.appWindows.window(of: project))
        harness.store.appWindows.keyWindowID = window.id
        askPermission(harness, pane)
        await harness.noticesTold()
        let notice = try #require(harness.store.notices.first)
        #expect(notice.tabID == tab.id)
        #expect(notice.windowID == window.id)
        #expect(notice.kind == .needsYou)
        #expect(notice.body == "Asks to run · npm test")
        #expect(notice.ask == AgentAsk(verb: .run, subject: "npm test"))
        #expect(notice.title == project.noticeTitle(of: tab))
        #expect(harness.store.notices(in: window) == [notice])
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.notifier.posted.withLock { $0.isEmpty })
    }

    @Test("In the background the macOS notification is posted and no notice is drawn")
    func systemWhileInactive() async throws {
        let harness = Harness()
        let agent = try #require(await hiddenAgent(harness))
        let pane = agent.pane
        harness.store.appWindows.isActive = false
        askPermission(harness, pane)
        #expect(harness.store.notices.isEmpty)
        #expect(await eventually { harness.notifier.posted.withLock { $0.count } == 1 })
    }

    @Test("An agent in the tab in front tells nothing until the user is away for two minutes; then it rings")
    func inFrontWhileAway() async throws {
        let harness = Harness()
        let effects = NoticeEffects()
        let agent = try #require(await hiddenAgent(harness))
        harness.store.appWindows.keyWindowID = harness.store.appWindows.window(of: agent.project)?.id
        agent.project.tabState.activate(agent.tab)
        effects.follow(harness.store)
        func finishTurn() async {
            for name in [ClaudeHookEvent.Name.userPromptSubmit, .stop] {
                harness.store.handle(
                    ClaudeHookEvent(name: name, sessionID: agent.pane.hookSession, agentID: agent.pane.agentID)
                )
            }
            await harness.noticesTold()
        }
        harness.userInput.sinceLast = .seconds(119)
        await finishTurn()
        #expect(harness.store.notices.isEmpty)
        #expect(effects.sounds.isEmpty)

        harness.userInput.sinceLast = .seconds(120)
        await finishTurn()
        #expect(harness.store.notices.map(\.kind) == [.finished])
        #expect(effects.sounds.count == 1)
    }

    @Test("With the user away and a device paired, the sound waits for the device; what it showed stays silent")
    func aDeviceTellsInstead() async throws {
        let harness = Harness()
        let effects = NoticeEffects()
        effects.hasDevices = true
        let agent = try #require(await hiddenAgent(harness))
        harness.store.appWindows.keyWindowID = harness.store.appWindows.window(of: agent.project)?.id
        effects.follow(harness.store)
        let hand = HandClock()
        let center = harness.store.noticeCenter
        center.clock = hand.clock
        harness.userInput.sinceLast = UserPresence.awayAfter
        askPermission(harness, agent.pane)
        await harness.noticesTold()
        #expect(harness.store.notices.map(\.kind) == [.needsYou])
        #expect(effects.all.isEmpty && center.rings.next != nil)

        let engine = try #require(harness.hooks.engine.withLock { $0 })
        let notices = await engine.isolated { $0.notices.standing }
        let shown = NoticeShown(id: try #require(notices.last { $0.agentID == agent.pane.agentID }).id)
        await engine.publish(.noticeShown(shown), key: "")
        #expect(await eventually { center.rings.next == nil })
        #expect(harness.store.notices.map(\.kind) == [.needsYou])

        harness.store.handle(
            ClaudeHookEvent(name: .postToolUse, sessionID: agent.pane.hookSession, agentID: agent.pane.agentID)
        )
        await harness.noticesTold()
        askPermission(harness, agent.pane)
        await harness.noticesTold()
        #expect(effects.all.isEmpty)
        hand.advance(by: NoticeRings.wait)
        center.tick()
        #expect(effects.sounds.count == 1)
    }

    @Test("A question in sight tells once the user has been away for two minutes, unless it was answered")
    func questionThenAway() async throws {
        let harness = Harness()
        let agent = try #require(await hiddenAgent(harness))
        harness.store.appWindows.keyWindowID = harness.store.appWindows.window(of: agent.project)?.id
        agent.project.tabState.activate(agent.tab)
        harness.userInput.sinceLast = UserPresence.awayAfter - .milliseconds(20)
        askPermission(harness, agent.pane)
        await harness.noticesTold()
        #expect(harness.store.notices.isEmpty)
        harness.store.handle(
            ClaudeHookEvent(name: .postToolUse, sessionID: agent.pane.hookSession, agentID: agent.pane.agentID)
        )
        await harness.noticesTold()
        harness.userInput.sinceLast = UserPresence.awayAfter
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.store.notices.isEmpty)

        harness.userInput.sinceLast = UserPresence.awayAfter - .milliseconds(20)
        askPermission(harness, agent.pane)
        await harness.noticesTold()
        #expect(harness.store.notices.isEmpty)
        harness.userInput.sinceLast = UserPresence.awayAfter
        #expect(await eventually { harness.store.notices.map(\.kind) == [.needsYou] })
    }

    @Test("Closing the project takes back its tabs' notifications and notices")
    func closedProjectClears() async throws {
        let harness = Harness()
        let agent = try #require(await hiddenAgent(harness))
        harness.store.appWindows.keyWindowID = harness.store.appWindows.window(of: agent.project)?.id
        askPermission(harness, agent.pane)
        await harness.noticesTold()
        #expect(harness.store.notices.count == 1)
        harness.store.appWindows.closeProject(agent.project)
        #expect(harness.store.notices.isEmpty)
        let id = agent.tab.id.uuidString
        #expect(await eventually { harness.notifier.cleared.withLock { $0.contains(id) } })
    }

    @Test("A tab keeps one notice of its agent's state: the next state replaces it")
    func oneStatePerTab() async throws {
        let harness = Harness()
        let agent = try #require(await hiddenAgent(harness))
        harness.store.appWindows.keyWindowID = harness.store.appWindows.window(of: agent.project)?.id
        askPermission(harness, agent.pane)
        await harness.noticesTold()
        harness.store.handle(
            ClaudeHookEvent(name: .postToolUse, sessionID: agent.pane.hookSession, agentID: agent.pane.agentID)
        )
        harness.store.handle(
            ClaudeHookEvent(name: .stop, sessionID: agent.pane.hookSession, agentID: agent.pane.agentID)
        )
        await harness.noticesTold()
        #expect(harness.store.notices.map(\.kind) == [.finished])
        #expect(harness.store.noticeCenter.history.count == 1)
    }

    @Test("Only agents that need the user count in the badge: a question and the usage limit, not a finish")
    func countsInBadge() {
        #expect(AgentStateNotice.Kind.needsYou.countsInBadge)
        #expect(AgentStateNotice.Kind.limit.countsInBadge)
        #expect(!AgentStateNotice.Kind.finished.countsInBadge)
        #expect(!AgentStateNotice.Kind.failed.countsInBadge)
        #expect(!AgentStateNotice.Kind.workspacesCreated.countsInBadge)
    }

    @Test("The usage limit goes by the switches of an agent that needs the user, a failed turn by a finish's")
    func categories() {
        #expect(AgentStateNotice.Kind.needsYou.category == .needsYou)
        #expect(AgentStateNotice.Kind.limit.category == .needsYou)
        #expect(AgentStateNotice.Kind.finished.category == .finished)
        #expect(AgentStateNotice.Kind.failed.category == .finished)
        #expect(AgentStateNotice.Kind.workspacesCreated.category == .projectChanged)
    }

    @Test("Opening the tab removes its notice; Go to tab shows it; × removes only that one")
    func dismissal() async throws {
        let harness = Harness()
        let agent = try #require(await hiddenAgent(harness))
        let project = agent.project
        let tab = agent.tab
        let pane = agent.pane
        let shell = try #require(project.activeTab)
        harness.store.appWindows.keyWindowID = harness.store.appWindows.window(of: project)?.id
        askPermission(harness, pane)
        await harness.noticesTold()
        #expect(harness.store.notices.count == 1)
        project.tabState.activate(tab)
        #expect(harness.store.notices.isEmpty)

        project.tabState.activate(shell)
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: pane.hookSession, agentID: pane.agentID))
        await harness.noticesTold()
        let notice = try #require(harness.store.notices.first)
        #expect(notice.body == "Finished")
        project.viewState.mode = .sessions
        harness.store.openNotice(notice)
        #expect(harness.store.notices.isEmpty)
        #expect(project.viewState.mode == .workspaces)
        #expect(project.activeTabID == tab.id)
        #expect(tab.focusedPaneID == pane.id)

        project.tabState.activate(shell)
        askPermission(harness, pane)
        await harness.noticesTold()
        let other = try #require(harness.store.notices.first)
        harness.store.dismissNotice(id: other.id)
        #expect(harness.store.notices.isEmpty)
    }

    @Test("A notice of a project in another window goes to the key window")
    func keyWindow() async throws {
        let harness = Harness()
        let agent = try #require(await hiddenAgent(harness))
        let project = agent.project
        let pane = agent.pane
        let own = try #require(harness.store.appWindows.window(of: project))
        let other = UUID()
        harness.store.appWindows.keyWindowID = other
        askPermission(harness, pane)
        await harness.noticesTold()
        // The key window is not a project window: the project's own window shows it.
        #expect(harness.store.notices.first?.windowID == own.id)
    }

    @Test("Agents restored at launch do not notify until they report work")
    func quietAfterRestore() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.claude)
        project.tabState.newTab(.shell)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        let kept = try #require(pane.sessionID)
        harness.store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: kept, agentID: pane.agentID))
        let state = harness.store.stateKeeper.snapshot()

        let again = Harness()
        again.appState.saved.withLock { value in
            var moved = state
            moved.windows[0].projects[0].root = again.root
            moved.windows[0].projects[0].workspaces[0].path = again.root
            value = moved
        }
        await again.store.start(launchDirectory: nil)
        let restored = try #require(again.store.appWindows.projects.first)
        let agentTab = try #require(restored.tabs.first { $0.agentPane != nil })
        let agent = try #require(agentTab.agentPane)
        restored.tabState.activate(try #require(restored.tabs.first { $0.agentPane == nil }))
        again.store.appWindows.isActive = false

        again.store.handle(
            ClaudeHookEvent(name: .sessionStart, sessionID: kept, agentID: agent.agentID, source: "resume")
        )
        again.store.handle(ClaudeHookEvent(name: .stop, sessionID: kept, agentID: agent.agentID))
        again.store.handle(
            ClaudeHookEvent(name: .permissionRequest, sessionID: kept, agentID: agent.agentID, toolName: "Bash")
        )
        #expect(agent.status == .needsYou)
        await again.noticesTold()
        try await Task.sleep(for: .milliseconds(50))
        #expect(again.notifier.posted.withLock { $0.isEmpty })

        again.store.handle(ClaudeHookEvent(name: .postToolUse, sessionID: kept, agentID: agent.agentID))
        again.store.handle(ClaudeHookEvent(name: .stop, sessionID: kept, agentID: agent.agentID))
        #expect(await eventually { again.notifier.posted.withLock { $0.map(\.body) } == ["Finished"] })
    }
}
