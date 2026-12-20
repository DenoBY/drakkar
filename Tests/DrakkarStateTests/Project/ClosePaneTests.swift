import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("⌘W on a pane with a running program")
struct ClosePaneTests {
    /// A shell tab split in two; the right shell has focus.
    private struct Split {
        let project: ProjectStore
        let tab: TabModel
        let pane: PaneModel
    }

    private func split(_ harness: Harness) async throws -> Split {
        let project = await harness.open()
        let tab = project.tabState.newTab(.shell)
        let right = try #require(project.tabState.split(.sideBySide, kind: .shell, in: tab))
        return Split(project: project, tab: tab, pane: right)
    }

    @Test("⌘W on a shell with a program asks, naming it without its folder; Close stops it with the pane")
    func asksAndCloses() async throws {
        let harness = Harness()
        harness.commandLines.arguments.withLock { $0[4242] = ["/opt/homebrew/bin/nvim", "src/main.py"] }
        let setup = try await split(harness)
        let project = setup.project, tab = setup.tab, pane = setup.pane
        project.tabState.requestCloseFocusedPane(.program(pid: 4242))
        let request = PaneCloseRequest(tabID: tab.id, paneID: pane.id, program: "nvim src/main.py")
        #expect(project.dialog == .closePane(request))
        #expect(tab.panes[pane.id] != nil)
        project.tabState.answerClosePane(close: true)
        #expect(project.dialog == nil)
        #expect(tab.panes[pane.id] == nil)
        #expect(tab.orderedPanes.count == 1)
        #expect(harness.store.settings.askBeforeClosingRunningPane)
    }

    @Test("A program whose command line cannot be read is asked about without a name")
    func unreadableProgram() async throws {
        let harness = Harness()
        let setup = try await split(harness)
        let project = setup.project, tab = setup.tab, pane = setup.pane
        project.tabState.requestCloseFocusedPane(.program(pid: 77))
        #expect(project.dialog == .closePane(PaneCloseRequest(tabID: tab.id, paneID: pane.id, program: nil)))
        project.tabState.answerClosePane(close: false)
        project.tabState.requestCloseFocusedPane(.program(pid: nil))
        #expect(project.dialog == .closePane(PaneCloseRequest(tabID: tab.id, paneID: pane.id, program: nil)))
    }

    @Test("The shell itself in front (a builtin, a loop, a function) is asked about without a name")
    func shellInFront() async throws {
        let harness = Harness()
        harness.commandLines.arguments.withLock { $0[500] = ["-zsh"] }
        harness.commandLines.shells.withLock { $0 = [500] }
        let setup = try await split(harness)
        setup.project.tabState.requestCloseFocusedPane(.program(pid: 500))
        let request = PaneCloseRequest(tabID: setup.tab.id, paneID: setup.pane.id, program: nil)
        #expect(setup.project.dialog == .closePane(request))
    }

    @Test("A repeated ⌘W while the question is open does nothing; Cancel keeps the pane")
    func repeatedKeyDoesNothing() async throws {
        let harness = Harness()
        let setup = try await split(harness)
        let project = setup.project, tab = setup.tab, pane = setup.pane
        project.tabState.requestCloseFocusedPane(.program(pid: nil))
        let asked = project.dialog
        project.tabState.requestCloseFocusedPane(.program(pid: nil))
        project.tabState.requestCloseFocusedPane(.prompt)
        #expect(project.dialog == asked)
        #expect(tab.orderedPanes.count == 2)
        project.tabState.answerClosePane(close: false)
        #expect(project.dialog == nil)
        #expect(tab.panes[pane.id] != nil)
    }

    @Test("A shell at its prompt closes at once")
    func promptClosesAtOnce() async throws {
        let harness = Harness()
        let setup = try await split(harness)
        let project = setup.project, tab = setup.tab, pane = setup.pane
        project.tabState.requestCloseFocusedPane(.prompt)
        #expect(project.dialog == nil)
        #expect(tab.panes[pane.id] == nil)
    }

    @Test("The only pane of a tab asks too, and Close closes the tab")
    func lastPaneClosesTab() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.shell)
        let pane = try #require(tab.focusedPane)
        project.tabState.requestCloseFocusedPane(.program(pid: nil))
        #expect(project.dialog == .closePane(PaneCloseRequest(tabID: tab.id, paneID: pane.id, program: nil)))
        project.tabState.answerClosePane(close: true)
        #expect(project.tab(id: tab.id) == nil)
    }

    @Test("Don’t ask again turns off only Close pane; the next ⌘W closes without asking")
    func dontAskAgainTurnsOffClosePane() async throws {
        let harness = Harness()
        let setup = try await split(harness)
        let project = setup.project, tab = setup.tab, pane = setup.pane
        project.tabState.requestCloseFocusedPane(.program(pid: nil))
        project.tabState.answerClosePane(close: true, dontAskAgain: true)
        #expect(await eventually { !harness.store.settings.askBeforeClosingRunningPane })
        #expect(harness.store.settings.askBeforeClosingWorkingAgent)
        #expect(await eventually { harness.settings.current.withLock { !$0.askBeforeClosingRunningPane } })
        #expect(tab.panes[pane.id] == nil)
        let other = try #require(project.tabState.split(.sideBySide, kind: .shell, in: tab))
        project.tabState.requestCloseFocusedPane(.program(pid: nil))
        #expect(project.dialog == nil)
        #expect(tab.panes[other.id] == nil)
    }

    @Test("Close pane off in Settings: a pane with a program closes without asking")
    func settingOff() async throws {
        let harness = Harness()
        let setup = try await split(harness)
        let project = setup.project, tab = setup.tab, pane = setup.pane
        var settings = harness.store.settings
        settings.askBeforeClosingRunningPane = false
        await harness.store.appSettings.save(settings)
        project.tabState.requestCloseFocusedPane(.program(pid: nil))
        #expect(project.dialog == nil)
        #expect(tab.panes[pane.id] == nil)
    }

    @Test("A busy agent in a split follows Close tab, not Close pane")
    func busyAgentFollowsCloseTab() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.shell)
        let agent = try #require(project.tabState.split(.sideBySide, kind: .claude, in: tab))
        #expect(await eventually { agent.command != nil })
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: agent.hookSession, agentID: agent.agentID)
        )
        var settings = harness.store.settings
        settings.askBeforeClosingRunningPane = false
        await harness.store.appSettings.save(settings)
        project.tabState.requestCloseFocusedPane(.program(pid: nil))
        #expect(project.dialog == .close(CloseRequest(tabIDs: [tab.id], paneID: agent.id)))
        project.tabState.answerClose(.stop, dontAskAgain: true)
        #expect(await eventually { !harness.store.settings.askBeforeClosingWorkingAgent })
        #expect(tab.panes[agent.id] == nil)
    }

    @Test("A busy agent pane moved to its own tab while asked about drops the question; its old tab stays open")
    func movedAgentKeepsTab() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.shell)
        let agent = try #require(project.tabState.split(.sideBySide, kind: .claude, in: tab))
        #expect(await eventually { agent.command != nil })
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: agent.hookSession, agentID: agent.agentID)
        )
        project.tabState.requestCloseFocusedPane(.prompt)
        #expect(project.dialog == .close(CloseRequest(tabIDs: [tab.id], paneID: agent.id)))
        let moved = try #require(project.tabState.move(agent, to: .newTabAfter(tab.id)))
        #expect(project.dialog == nil)
        #expect(project.tab(id: tab.id)?.orderedPanes.count == 1)
        #expect(moved.panes[agent.id] != nil)
    }

    @Test("A pane asked about that swaps places with a pane of another tab takes the question away")
    func swappedPaneDropsQuestion() async throws {
        let harness = Harness()
        let setup = try await split(harness)
        let project = setup.project, pane = setup.pane
        let other = try #require(project.tabState.newTab(.shell).focusedPane)
        project.tabState.activate(setup.tab)
        project.tabState.requestCloseFocusedPane(.program(pid: nil))
        #expect(project.dialog == .closePane(PaneCloseRequest(tabID: setup.tab.id, paneID: pane.id, program: nil)))
        #expect(project.tabState.swap(pane, with: other) != nil)
        #expect(project.dialog == nil)
    }

    @Test("A busy tab that closes by itself leaves the close question; the last one takes the question away")
    func closedTabsLeaveQuestion() async throws {
        let harness = Harness()
        let project = await harness.open()
        var busy: [TabModel] = []
        for session in ["a", "b"] {
            let tab = project.tabState.newTab(.claude)
            let agent = try #require(tab.agentPane)
            #expect(await eventually { agent.command != nil })
            harness.store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: session, agentID: agent.agentID))
            busy.append(tab)
        }
        let shell = project.tabState.newTab(.shell)
        project.tabState.closeOtherTabs(than: shell)
        #expect(project.dialog == .close(CloseRequest(tabIDs: busy.map(\.id))))
        project.tabState.removeTab(busy[0])
        #expect(project.dialog == .close(CloseRequest(tabIDs: [busy[1].id])))
        project.tabState.removeTab(busy[1])
        #expect(project.dialog == nil)
        project.tabState.requestCloseFocusedPane(.prompt)
        #expect(project.tab(id: shell.id) == nil)
    }

    @Test("An idle agent pane closes without the program question")
    func idleAgentDoesNotAsk() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.shell)
        let agent = try #require(project.tabState.split(.sideBySide, kind: .claude, in: tab))
        #expect(await eventually { agent.command != nil })
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: agent.hookSession, agentID: agent.agentID))
        #expect(await eventually { !agent.displayStatus.isBusy })
        project.tabState.requestCloseFocusedPane(.program(pid: nil))
        #expect(project.dialog == nil)
        #expect(tab.panes[agent.id] == nil)
    }

    @Test("The question goes away when its pane closes by itself")
    func paneGoneDropsQuestion() async throws {
        let harness = Harness()
        let setup = try await split(harness)
        let project = setup.project, tab = setup.tab, pane = setup.pane
        project.tabState.requestCloseFocusedPane(.program(pid: nil))
        project.tabState.paneRequestedClose(pane)
        #expect(project.dialog == nil)
        #expect(tab.panes[pane.id] == nil)
    }
}
