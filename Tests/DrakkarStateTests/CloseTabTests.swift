import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("× and Close tab on a tab with running programs")
struct CloseTabTests {
    private func harness() -> Harness {
        let harness = Harness()
        harness.commandLines.arguments.withLock {
            $0[1] = ["/usr/local/bin/npm", "run", "dev"]
            $0[2] = ["/usr/bin/vim", "notes.md"]
        }
        return harness
    }

    private func makeBusy(_ tab: TabModel, harness: Harness) async throws {
        let agent = try #require(tab.agentPane)
        #expect(await eventually { agent.command != nil })
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: agent.hookSession, agentID: agent.agentID)
        )
        #expect(tab.isBusy)
    }

    @Test("× on a shell running a program asks, naming it; Close closes the tab")
    func asksAndCloses() async throws {
        let harness = harness()
        let project = await harness.open()
        let tab = project.newTab(.shell)
        let pane = try #require(tab.focusedPane)
        project.requestClose(tab, foregrounds: [pane.id: .program(pid: 1)])
        let programs = TabPrograms(tabID: tab.id, names: ["npm run dev"], unnamed: 0)
        #expect(project.dialog == .closeTabs(TabCloseRequest(tabs: [programs], origin: .tab, then: nil)))
        #expect(project.tab(id: tab.id) != nil)
        project.answerCloseTabs(close: true)
        #expect(project.dialog == nil)
        #expect(project.tab(id: tab.id) == nil)
        #expect(harness.store.settings.askBeforeClosingRunningPane)
    }

    @Test("Every shell of the tab counts: named in pane order, unreadable ones counted, the prompt left out")
    func listsEveryPane() async throws {
        let harness = harness()
        let project = await harness.open()
        let tab = project.newTab(.shell)
        let first = try #require(tab.focusedPane)
        let second = try #require(project.split(.sideBySide, kind: .shell, in: tab))
        let third = try #require(project.split(.stacked, kind: .shell, in: tab))
        let idle = try #require(project.split(.stacked, kind: .shell, in: tab))
        let foregrounds: [UUID: PaneForeground] = [
            first.id: .program(pid: 1), second.id: .program(pid: 2), third.id: .program(pid: nil), idle.id: .prompt,
        ]
        let programs = try #require(project.runningPrograms(in: tab, foregrounds: foregrounds))
        let names = tab.orderedPanes.compactMap { pane -> String? in
            switch pane.id {
            case first.id: "npm run dev"
            case second.id: "vim notes.md"
            default: nil
            }
        }
        #expect(programs.names == names)
        #expect(programs.unnamed == 1)
        #expect(programs.count == 3)
        #expect(project.runningPrograms(in: tab, foregrounds: [idle.id: .prompt]) == nil)
    }

    @Test("A server's shell asks only about the program its host names; the pane's helper here is none")
    func aServersShellAsksAboutItsHostsProgram() async throws {
        let harness = harness()
        let project = await harness.open()
        let tab = project.newTab(.shell)
        let pane = try #require(tab.focusedPane)
        project.requestClose(tab, foregrounds: [pane.id: .serverProgram("tail -F app.log")])
        let programs = TabPrograms(tabID: tab.id, names: ["tail -F app.log"], unnamed: 0)
        #expect(project.dialog == .closeTabs(TabCloseRequest(tabs: [programs], origin: .tab, then: nil)))
        project.answerCloseTabs(close: false)
        #expect(project.runningPrograms(in: tab, foregrounds: [pane.id: .serverProgram(nil)])?.unnamed == 1)
        project.requestCloseFocusedPane(.serverProgram("htop"))
        #expect(project.dialog == .closePane(PaneCloseRequest(tabID: tab.id, paneID: pane.id, program: "htop")))
        project.answerClosePane(close: false)
        // At its prompt on the server it closes without asking.
        project.requestClose(tab, foregrounds: [pane.id: .prompt])
        #expect(project.dialog == nil)
        #expect(project.tab(id: tab.id) == nil)
    }

    @Test("A tab at the shell prompt closes without asking")
    func promptClosesAtOnce() async throws {
        let harness = harness()
        let project = await harness.open()
        let tab = project.newTab(.shell)
        let pane = try #require(tab.focusedPane)
        project.requestClose(tab, foregrounds: [pane.id: .prompt])
        #expect(project.dialog == nil)
        #expect(project.tab(id: tab.id) == nil)
    }

    @Test("Cancel keeps the tab and its programs")
    func cancelKeeps() async throws {
        let harness = harness()
        let project = await harness.open()
        let tab = project.newTab(.shell)
        let pane = try #require(tab.focusedPane)
        project.requestClose(tab, foregrounds: [pane.id: .program(pid: 1)])
        project.answerCloseTabs(close: false)
        #expect(project.dialog == nil)
        #expect(project.tab(id: tab.id) != nil)
    }

    @Test("A busy agent in the tab asks the agent question instead")
    func busyAgentAsksAboutTheAgent() async throws {
        let harness = harness()
        let project = await harness.open()
        let tab = project.newTab(.claude)
        try await makeBusy(tab, harness: harness)
        let shell = try #require(project.split(.sideBySide, kind: .shell, in: tab))
        project.requestClose(tab, foregrounds: [shell.id: .program(pid: 1)])
        #expect(project.dialog == .close(CloseRequest(tabIDs: [tab.id])))
    }

    @Test("Don’t ask again turns off the switch of ⌘W too: the next tab and pane close without asking")
    func dontAskAgainIsOneSwitch() async throws {
        let harness = harness()
        let project = await harness.open()
        let tab = project.newTab(.shell)
        let pane = try #require(tab.focusedPane)
        project.requestClose(tab, foregrounds: [pane.id: .program(pid: 1)])
        project.answerCloseTabs(close: true, dontAskAgain: true)
        #expect(await eventually { !harness.store.settings.askBeforeClosingRunningPane })
        #expect(harness.store.settings.askBeforeClosingWorkingAgent)
        let next = project.newTab(.shell)
        let nextPane = try #require(next.focusedPane)
        project.requestClose(next, foregrounds: [nextPane.id: .program(pid: 1)])
        #expect(project.dialog == nil)
        #expect(project.tab(id: next.id) == nil)
        let split = project.newTab(.shell)
        let right = try #require(project.split(.sideBySide, kind: .shell, in: split))
        project.requestCloseFocusedPane(.program(pid: 1))
        #expect(project.dialog == nil)
        #expect(split.panes[right.id] == nil)
    }

    @Test("Close pane off in Settings: a tab with a program closes without asking")
    func settingOff() async throws {
        let harness = harness()
        let project = await harness.open()
        var settings = harness.store.settings
        settings.askBeforeClosingRunningPane = false
        await harness.store.saveSettings(settings)
        let tab = project.newTab(.shell)
        let pane = try #require(tab.focusedPane)
        project.requestClose(tab, foregrounds: [pane.id: .program(pid: 1)])
        #expect(project.dialog == nil)
        #expect(project.tab(id: tab.id) == nil)
    }

    @Test("Close other tabs: idle tabs close at once, those with programs after one question, busy ones after that")
    func closeOthers() async throws {
        let harness = harness()
        let project = await harness.open()
        let keep = project.newTab(.shell)
        let idle = project.newTab(.shell)
        let npm = project.newTab(.shell)
        let vim = project.newTab(.shell)
        let busy = project.newTab(.claude)
        try await makeBusy(busy, harness: harness)
        let foregrounds: [UUID: PaneForeground] = [
            try #require(npm.focusedPane).id: .program(pid: 1),
            try #require(vim.focusedPane).id: .program(pid: 2),
            try #require(idle.focusedPane).id: .prompt,
        ]
        project.closeOtherTabs(than: keep, foregrounds: foregrounds)
        #expect(project.tab(id: idle.id) == nil)
        #expect(project.activeTabID == keep.id)
        let request = TabCloseRequest(
            tabs: [
                TabPrograms(tabID: npm.id, names: ["npm run dev"], unnamed: 0),
                TabPrograms(tabID: vim.id, names: ["vim notes.md"], unnamed: 0),
            ],
            origin: .otherTabs,
            then: CloseRequest(tabIDs: [busy.id])
        )
        #expect(project.dialog == .closeTabs(request))
        project.answerCloseTabs(close: true)
        #expect(project.tab(id: npm.id) == nil)
        #expect(project.tab(id: vim.id) == nil)
        #expect(project.dialog == .close(CloseRequest(tabIDs: [busy.id])))
    }

    @Test("Cancel in Close other tabs keeps the tabs with programs and still asks about the busy ones")
    func closeOthersCancel() async throws {
        let harness = harness()
        let project = await harness.open()
        let keep = project.newTab(.shell)
        let npm = project.newTab(.shell)
        let busy = project.newTab(.claude)
        try await makeBusy(busy, harness: harness)
        project.closeOtherTabs(than: keep, foregrounds: [try #require(npm.focusedPane).id: .program(pid: 1)])
        project.answerCloseTabs(close: false)
        #expect(project.tab(id: npm.id) != nil)
        #expect(project.dialog == .close(CloseRequest(tabIDs: [busy.id])))
    }

    @Test("A tab that closes by itself leaves the question; when none is left the busy ones are asked about")
    func closedTabsLeaveQuestion() async throws {
        let harness = harness()
        let project = await harness.open()
        let keep = project.newTab(.shell)
        let npm = project.newTab(.shell)
        let vim = project.newTab(.shell)
        let busy = project.newTab(.claude)
        try await makeBusy(busy, harness: harness)
        let foregrounds: [UUID: PaneForeground] = [
            try #require(npm.focusedPane).id: .program(pid: 1),
            try #require(vim.focusedPane).id: .program(pid: 2),
        ]
        project.closeOtherTabs(than: keep, foregrounds: foregrounds)
        project.removeTab(npm)
        let left = TabCloseRequest(
            tabs: [TabPrograms(tabID: vim.id, names: ["vim notes.md"], unnamed: 0)],
            origin: .otherTabs,
            then: CloseRequest(tabIDs: [busy.id])
        )
        #expect(project.dialog == .closeTabs(left))
        project.removeTab(vim)
        #expect(project.dialog == .close(CloseRequest(tabIDs: [busy.id])))
    }

    @Test("Close other tabs with Close pane off: tabs with programs close at once, busy ones are still asked about")
    func closeOthersSettingOff() async throws {
        let harness = harness()
        let project = await harness.open()
        var settings = harness.store.settings
        settings.askBeforeClosingRunningPane = false
        await harness.store.saveSettings(settings)
        let keep = project.newTab(.shell)
        let npm = project.newTab(.shell)
        let busy = project.newTab(.claude)
        try await makeBusy(busy, harness: harness)
        project.closeOtherTabs(than: keep, foregrounds: [try #require(npm.focusedPane).id: .program(pid: 1)])
        #expect(project.tab(id: npm.id) == nil)
        #expect(project.dialog == .close(CloseRequest(tabIDs: [busy.id])))
    }

    @Test("A busy tab that closes while the programs are asked about leaves the question that follows")
    func busyTabClosesDuringQuestion() async throws {
        let harness = harness()
        let project = await harness.open()
        let keep = project.newTab(.shell)
        let npm = project.newTab(.shell)
        let first = project.newTab(.claude)
        let second = project.newTab(.claude)
        try await makeBusy(first, harness: harness)
        try await makeBusy(second, harness: harness)
        let programs = TabPrograms(tabID: npm.id, names: ["npm run dev"], unnamed: 0)
        project.closeOtherTabs(than: keep, foregrounds: [try #require(npm.focusedPane).id: .program(pid: 1)])
        project.removeTab(first)
        let left = TabCloseRequest(tabs: [programs], origin: .otherTabs, then: CloseRequest(tabIDs: [second.id]))
        #expect(project.dialog == .closeTabs(left))
        project.removeTab(second)
        #expect(project.dialog == .closeTabs(TabCloseRequest(tabs: [programs], origin: .otherTabs, then: nil)))
        project.answerCloseTabs(close: true)
        #expect(project.dialog == nil)
        #expect(project.tab(id: npm.id) == nil)
    }

    @Test("An agent that starts working while the question is open gets the agent question; the rest close")
    func agentBusyAtAnswer() async throws {
        let harness = harness()
        let project = await harness.open()
        let keep = project.newTab(.shell)
        let npm = project.newTab(.shell)
        let agent = project.newTab(.claude)
        let shell = try #require(project.split(.sideBySide, kind: .shell, in: agent))
        let claude = try #require(agent.agentPane)
        #expect(await eventually { claude.command != nil })
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: claude.hookSession, agentID: claude.agentID))
        #expect(!agent.isBusy)
        let foregrounds: [UUID: PaneForeground] = [
            try #require(npm.focusedPane).id: .program(pid: 1), shell.id: .program(pid: 2),
        ]
        project.closeOtherTabs(than: keep, foregrounds: foregrounds)
        guard case .closeTabs(let request) = project.dialog else {
            Issue.record("Close other tabs did not ask about the programs")
            return
        }
        #expect(request.tabs.map(\.tabID) == [npm.id, agent.id])
        try await makeBusy(agent, harness: harness)
        project.answerCloseTabs(close: true)
        #expect(project.tab(id: npm.id) == nil)
        #expect(project.tab(id: agent.id) != nil)
        #expect(project.dialog == .close(CloseRequest(tabIDs: [agent.id])))
    }
}
