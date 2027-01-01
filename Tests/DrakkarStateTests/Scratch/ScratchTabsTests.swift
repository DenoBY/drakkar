import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The tabs of the Scratch window: several agents and shells beside each other, their order, names, closing with its
/// questions, and what each lets the user see.
@MainActor
@Suite("Scratch tabs", .hangGuard)
struct ScratchTabsTests {
    private static let support = URL(filePath: "/support/", directoryHint: .isDirectory)
    private static let defaultFolder = support.appending(path: "scratch", directoryHint: .isDirectory)
    private static let notes = URL(filePath: "/notes/", directoryHint: .isDirectory)

    private struct Fixture {
        let harness: Harness
        var app: AppStore { harness.store }
        var scratch: ScratchStore { harness.store.scratch }

        /// The pane of `tab` once it has a command to run.
        func started(_ tab: ScratchTab?) async throws -> PaneModel {
            let tab = try #require(tab)
            #expect(await eventually { tab.pane?.command != nil })
            return try #require(tab.pane)
        }

        func newTab(_ kind: ScratchTabKind) async throws -> (tab: ScratchTab, pane: PaneModel) {
            let tab = scratch.newTab(kind, on: nil)
            return (tab, try await started(tab))
        }

        func send(_ name: ClaudeHookEvent.Name, from pane: PaneModel, session: String? = nil) {
            let id = session ?? pane.sessionID ?? "typed"
            app.handle(ClaudeHookEvent(name: name, sessionID: id, agentID: pane.agentID))
        }

        /// Has the agent in `pane` work on a prompt.
        func work(_ pane: PaneModel) {
            send(.sessionStart, from: pane)
            send(.userPromptSubmit, from: pane)
        }
    }

    private func fixture(
        settings: ScratchSettings = ScratchSettings(),
        saved: ScratchState? = nil
    ) async throws -> Fixture {
        let harness = Harness(
            writeHookSettings: { _ in
                ClaudeLaunchFiles(
                    settings: URL(filePath: "/hooks.json"),
                    cleanSettings: URL(filePath: "/hooks-clean.json")
                )
            },
            supportFolder: Self.support
        )
        harness.settings.current.withLock { $0.scratch = settings }
        if let saved { harness.appState.saved.withLock { $0 = AppState(scratch: saved) } }
        harness.files.add(Self.notes, .folder)
        _ = await harness.open()
        return Fixture(harness: harness)
    }

    private func record(_ id: String) -> ScratchSessionRecord {
        ScratchSessionRecord(id: id, agent: .claude, folder: Self.notes)
    }

    private func saved(_ sessions: [String], active: Int = 0) -> ScratchState {
        let tabs = sessions.map { ScratchTabRecord(id: UUID(), kind: .agent, session: $0, sessionTitle: "Title \($0)") }
        return ScratchState(tabs: tabs, activeTab: tabs[active].id, sessions: sessions.map(record))
    }

    // MARK: - Beside each other

    @Test("Two agents opened at once both start, and closing one leaves the other at work")
    func agentsBesideEachOther() async throws {
        let fixture = try await fixture()
        let first = fixture.scratch.newTab(.agent, on: nil)
        let second = fixture.scratch.newTab(.agent, on: nil)
        let (firstPane, secondPane) = (try await fixture.started(first), try await fixture.started(second))
        #expect(firstPane !== secondPane)
        #expect(first.session != second.session)
        #expect(fixture.app.livePaneIDs.isSuperset(of: [firstPane.id, secondPane.id]))
        fixture.work(firstPane)
        fixture.work(secondPane)

        fixture.scratch.close(second)

        #expect(fixture.scratch.tabs.map(\.id) == [first.id])
        #expect(first.pane === firstPane)
        #expect(firstPane.status == .working)
        #expect(!fixture.app.livePaneIDs.contains(secondPane.id))
        #expect(fixture.app.busyPlaces.count == 1)
    }

    @Test("Ask opens a new session in front with its text for the prompt, given once and only when the agent is up")
    func askTypesOnceTheAgentIsUp() async throws {
        let fixture = try await fixture()
        let earlier = try await fixture.newTab(.agent)
        fixture.scratch.ask("In my flow Default, rules/tone.md: ")
        let tab = try #require(fixture.scratch.activeTab)
        #expect(tab !== earlier.tab && fixture.scratch.isShown && fixture.scratch.wantsKeyboard)
        let pane = try await fixture.started(tab)
        #expect(fixture.scratch.takeUnsentText(of: tab) == nil)
        fixture.send(.sessionStart, from: pane)
        #expect(await eventually { !tab.isStarting })
        #expect(fixture.scratch.takeUnsentText(of: earlier.tab) == nil)
        #expect(fixture.scratch.takeUnsentText(of: tab) == "In my flow Default, rules/tone.md: ")
        #expect(fixture.scratch.takeUnsentText(of: tab) == nil)
    }

    @Test("A session opened again brings its tab forward")
    func sessionOpensOnce() async throws {
        let fixture = try await fixture(saved: saved(["s1", "s2"]))
        fixture.scratch.show()
        let first = try #require(fixture.scratch.activeTab)
        _ = try await fixture.started(first)

        fixture.scratch.open(session: "s2")

        #expect(fixture.scratch.tabs.count == 2)
        #expect(fixture.scratch.activeTab?.session == "s2")
        fixture.scratch.open(session: "s1")
        #expect(fixture.scratch.activeTab === first)
    }

    @Test("Each busy agent is a place of its own Quit asks about, by the tab's name")
    func busyPlaces() async throws {
        let fixture = try await fixture()
        for name in ["One", "Two"] {
            let (tab, pane) = try await fixture.newTab(.agent)
            fixture.scratch.rename(tab, to: name)
            fixture.work(pane)
        }
        #expect(fixture.app.busyPlaces.map(\.name) == ["One", "Two"])
        #expect(fixture.scratch.status == .working)
    }

    // MARK: - The window

    @Test(
        "A window hidden without tabs starts an agent as it shows; the last tab closed in a shown one leaves it empty"
    )
    func emptyWindow() async throws {
        let fixture = try await fixture()
        fixture.scratch.show()
        let tab = try #require(fixture.scratch.activeTab)
        #expect(tab.kind == .agent)
        _ = try await fixture.started(tab)

        fixture.scratch.close(tab)
        #expect(fixture.scratch.tabs.isEmpty)
        #expect(fixture.scratch.isShown)
        fixture.scratch.show()
        #expect(fixture.scratch.tabs.isEmpty)

        fixture.scratch.hide()
        fixture.scratch.show()
        #expect(fixture.scratch.tabs.map(\.kind) == [.agent])
    }

    @Test("After a relaunch only the tab in front starts, as the window shows; another starts as it comes forward")
    func startsOnceShown() async throws {
        let fixture = try await fixture(saved: saved(["s1", "s2", "s3"], active: 1))
        #expect(fixture.scratch.tabs.map(\.session) == ["s1", "s2", "s3"])
        #expect(fixture.scratch.tabs.allSatisfy { $0.pane == nil && $0.status == .idle })
        #expect(fixture.scratch.tabs.map(fixture.scratch.title) == ["Title s1", "Title s2", "Title s3"])

        fixture.scratch.show()
        _ = try await fixture.started(fixture.scratch.tabs[1])
        #expect(fixture.scratch.tabs[0].pane == nil)
        #expect(fixture.scratch.tabs[2].pane == nil)

        fixture.scratch.activate(fixture.scratch.tabs[2])
        let pane = try await fixture.started(fixture.scratch.tabs[2])
        #expect(try #require(pane.command?.command).contains("--resume s3"))
        #expect(fixture.scratch.tabs[0].pane == nil)
        #expect(fixture.app.stateKeeper.snapshot().scratch?.tabs.map(\.session) == ["s1", "s2", "s3"])
    }

    @Test("Tabs go around the ends, move, and take their numbered names back without the user's")
    func orderAndNames() async throws {
        let fixture = try await fixture()
        let scratch = fixture.scratch
        let tabs =
            [try await fixture.newTab(.shell).tab, try await fixture.newTab(.shell).tab]
            + [try await fixture.newTab(.agent).tab]
        #expect(scratch.tabs.map(scratch.title) == ["shell", "shell 2", "New session"])

        scratch.selectTab(by: 1)
        #expect(scratch.activeTab === tabs[0])
        scratch.selectTab(by: -1)
        #expect(scratch.activeTab === tabs[2])

        scratch.move(tabs[2], to: 0)
        #expect(scratch.tabs.map(\.id) == [tabs[2].id, tabs[0].id, tabs[1].id])
        #expect(scratch.saved?.tabs.map(\.id) == scratch.tabs.map(\.id))

        scratch.beginRename(tabs[0])
        #expect(scratch.renaming == tabs[0].id)
        scratch.rename(tabs[0], to: "  build ")
        #expect(scratch.renaming == nil)
        #expect(scratch.title(of: tabs[0]) == "build")
        #expect(scratch.title(of: tabs[1]) == "shell")
        scratch.rename(tabs[0], to: "")
        #expect(scratch.title(of: tabs[0]) == "shell")
    }

    // MARK: - Closing

    @Test("A closed tab comes back between its neighbours, on its session")
    func reopens() async throws {
        let fixture = try await fixture(saved: saved(["s1", "s2", "s3"]))
        let scratch = fixture.scratch
        scratch.show()
        let middle = scratch.tabs[1]
        scratch.rename(middle, to: "Mine")
        #expect(!scratch.canReopenClosedTab)
        scratch.close(middle)
        scratch.close(scratch.tabs[1])
        #expect(scratch.tabs.map(\.session) == ["s1"])

        scratch.reopenClosedTab()
        scratch.reopenClosedTab()

        #expect(scratch.tabs.map(\.session) == ["s1", "s2", "s3"])
        let back = try #require(scratch.activeTab)
        #expect(back.session == "s2")
        #expect(back.id != middle.id)
        #expect(scratch.title(of: back) == "Mine")
        #expect(try #require(await fixture.started(back).command?.command).contains("--resume s2"))
        #expect(!scratch.canReopenClosedTab)
    }

    @Test("A closed tab whose session the history opened since brings that tab forward")
    func reopensOnce() async throws {
        let fixture = try await fixture(saved: saved(["s1", "s2"]))
        fixture.scratch.close(fixture.scratch.tabs[1])
        fixture.scratch.open(session: "s2")
        let opened = try #require(fixture.scratch.activeTab)
        fixture.scratch.activate(fixture.scratch.tabs[0])

        fixture.scratch.reopenClosedTab()

        #expect(fixture.scratch.tabs.count == 2)
        #expect(fixture.scratch.activeTab === opened)
    }

    @Test("A busy agent asks before its tab closes, with that question off in the settings too")
    func busyTabAsks() async throws {
        let fixture = try await fixture()
        var settings = fixture.app.settings
        settings.askBeforeClosingWorkingAgent = false
        await fixture.app.appSettings.save(settings)
        let (tab, pane) = try await fixture.newTab(.agent)
        fixture.work(pane)

        fixture.scratch.requestClose([tab], origin: .tab, foregrounds: [:])
        #expect(fixture.scratch.dialog == .close(CloseRequest(tabIDs: [tab.id])))
        fixture.scratch.answerClose(stops: false)
        #expect(fixture.scratch.dialog == nil)
        #expect(fixture.scratch.tabs.count == 1)

        fixture.scratch.requestClose([tab], origin: .tab, foregrounds: [:])
        fixture.scratch.answerClose(stops: true)
        #expect(fixture.scratch.tabs.isEmpty)
    }

    @Test("Close other tabs closes idle ones at once, then asks about programs, then about busy agents")
    func closeOthers() async throws {
        let fixture = try await fixture()
        let scratch = fixture.scratch
        let kept = try await fixture.newTab(.agent).tab
        let idle = try await fixture.newTab(.shell).tab
        let (shell, shellPane) = try await fixture.newTab(.shell)
        let (busy, busyPane) = try await fixture.newTab(.agent)
        fixture.work(busyPane)

        let running = [shellPane.id: PaneForeground.serverProgram("make")]
        scratch.requestClose([idle, shell, busy], origin: .otherTabs, foregrounds: running)

        #expect(scratch.tabs.map(\.id) == [kept.id, shell.id, busy.id])
        guard case .closeTabs(let request) = scratch.dialog else {
            Issue.record("No question about the program")
            return
        }
        #expect(request.tabs == [TabPrograms(tabID: shell.id, names: ["make"], unnamed: 0)])
        #expect(request.then?.tabIDs == [busy.id])

        scratch.answerCloseTabs(close: true, dontAskAgain: false)
        #expect(scratch.tabs.map(\.id) == [kept.id, busy.id])
        #expect(scratch.dialog == .close(CloseRequest(tabIDs: [busy.id])))
        // The agent's shell is gone while the question waits: nothing is left to ask about.
        scratch.close(busy)
        #expect(scratch.dialog == nil)
    }

    @Test("A program in a shell asks by the setting of project panes")
    func programAsksBySetting() async throws {
        let fixture = try await fixture()
        let (tab, pane) = try await fixture.newTab(.shell)
        let running = [pane.id: PaneForeground.program(pid: nil)]
        fixture.scratch.requestClose([tab], origin: .tab, foregrounds: running)
        #expect(fixture.scratch.dialog != nil)
        fixture.scratch.answerCloseTabs(close: false, dontAskAgain: false)
        #expect(fixture.scratch.tabs.count == 1)

        var settings = fixture.app.settings
        settings.askBeforeClosingRunningPane = false
        await fixture.app.appSettings.save(settings)
        fixture.scratch.requestClose([tab], origin: .tab, foregrounds: running)
        #expect(fixture.scratch.dialog == nil)
        #expect(fixture.scratch.tabs.isEmpty)
    }

    // MARK: - Shells

    @Test("A shell runs in the folder of the settings and closes its tab on exit; an agent's tab stays")
    func shellTab() async throws {
        let fixture = try await fixture(settings: ScratchSettings(folder: "/notes"))
        let (shell, pane) = try await fixture.newTab(.shell)
        #expect(pane.kind == .shell)
        #expect(pane.directory.path(percentEncoded: false).hasPrefix("/notes"))
        #expect(shell.screen == .running)
        #expect(shell.session == nil)
        #expect(fixture.scratch.saved?.sessions.isEmpty == true)

        fixture.scratch.paneRequestedClose(pane)
        #expect(fixture.scratch.tabs.isEmpty)

        let agent = try await fixture.newTab(.agent)
        fixture.scratch.paneRequestedClose(agent.pane)
        #expect(fixture.scratch.tabs.count == 1)
    }

    @Test("A shell makes the default folder, and tells one of the settings that is gone")
    func shellFolder() async throws {
        let fixture = try await fixture()
        _ = try await fixture.newTab(.shell)
        #expect(try await fixture.harness.files.kind(of: Self.defaultFolder) == .folder)

        var settings = fixture.app.settings
        settings.scratch.folder = "/gone"
        await fixture.app.appSettings.save(settings)
        let tab = fixture.scratch.newTab(.shell, on: nil)
        let gone = URL(filePath: "/gone", directoryHint: .isDirectory)
        #expect(await eventually { tab.screen == .didNotStart(.folderNotFound(gone, home: .homeDirectory)) })
        #expect(tab.didNotStartTitle == "shell didn't start")
    }

    @Test("A shell whose folder went since opens in the folder of the settings")
    func shellFolderGone() async throws {
        let gone = URL(filePath: "/gone/", directoryHint: .isDirectory)
        let tab = ScratchTabRecord(id: UUID(), kind: .shell, folder: gone)
        let fixture = try await fixture(
            settings: ScratchSettings(folder: "/notes"),
            saved: ScratchState(tabs: [tab], activeTab: tab.id)
        )
        fixture.scratch.show()
        let pane = try await fixture.started(fixture.scratch.activeTab)
        #expect(pane.directory.path(percentEncoded: false).hasPrefix("/notes"))
    }

    @Test("claude typed in a shell shows its status there, keeps out of the history and leaves a shell again")
    func typedAgent() async throws {
        let fixture = try await fixture()
        fixture.scratch.show()
        let (tab, pane) = try await fixture.newTab(.shell)
        fixture.send(.sessionStart, from: pane, session: "typed")
        fixture.send(.userPromptSubmit, from: pane, session: "typed")
        #expect(tab.agent == .claude)
        #expect(tab.status == .working)
        #expect(tab.isBusy)
        #expect(await fixture.app.agentRuns.shellAgentEnvironment(ofPane: pane.agentID).isEmpty)
        #expect(fixture.app.toolCaller(ofAgent: pane.agentID) != nil)

        fixture.app.handle(
            ClaudeHookEvent(name: .sessionEnd, sessionID: "typed", agentID: pane.agentID, reason: "clear")
        )
        fixture.app.handle(
            ClaudeHookEvent(name: .sessionStart, sessionID: "cleared", agentID: pane.agentID, source: "clear")
        )
        #expect(pane.sessionID == "cleared")
        #expect(tab.session == nil)
        let saved = try #require(fixture.scratch.saved)
        #expect(!saved.sessions.contains { ["typed", "cleared"].contains($0.id) })
        #expect(saved.tabs.last?.kind == .shell)

        fixture.scratch.commandFinished(in: pane)
        #expect(tab.agent == .shell)
        #expect(tab.status == .idle)

        fixture.scratch.close(tab)
        fixture.scratch.reopenClosedTab()
        let back = try await fixture.started(fixture.scratch.activeTab)
        #expect(back.kind == .shell)
        #expect(!back.isInShell)
    }

    @Test("What an agent reports of its model and context is its own tab's, and goes once it ends")
    func usage() async throws {
        let fixture = try await fixture()
        let first = try await fixture.newTab(.agent)
        let second = try await fixture.newTab(.agent)
        var usage = AgentUsage()
        usage.model = "Opus 5.6"
        usage.context = AgentUsage.Context(usedTokens: 220_000, windowSize: 1_000_000, percent: 22)
        fixture.app.agentRuns.noteUsage(usage, by: .claude, ofAgent: first.pane.agentID)
        #expect(first.pane.usage == usage)
        #expect(second.pane.usage == nil)

        fixture.send(.sessionStart, from: first.pane)
        fixture.scratch.paneExited(first.pane, code: 0)
        #expect(first.pane.usage == nil)
    }

    // MARK: - What the user sees

    @Test(
        "An agent done in a tab behind rings its dot and leaves a notice though the window shows; its tab takes them off"
    )
    func tabBehind() async throws {
        let fixture = try await fixture()
        let window = try #require(fixture.app.appWindows.windows.first)
        fixture.app.appWindows.keyWindowID = window.id
        fixture.scratch.show()
        let behind = try #require(fixture.scratch.activeTab)
        let pane = try await fixture.started(behind)
        fixture.work(pane)
        let front = try await fixture.newTab(.agent)
        fixture.work(front.pane)

        fixture.send(.stop, from: front.pane)
        fixture.send(.stop, from: pane)
        await fixture.harness.noticesTold()

        #expect(front.tab.unseenEvent == nil)
        #expect(behind.unseenEvent == .done)
        #expect(fixture.scratch.unseenEvent == .done)
        let notices = fixture.app.noticeCenter.stack(in: .project(window.id)).filter(\.source.isScratch)
        #expect(notices.map(\.source.tab) == [behind.id])

        fixture.scratch.hide()
        fixture.app.goToTab(of: try #require(notices.first))
        #expect(fixture.scratch.isShown)
        #expect(fixture.scratch.activeTab === behind)
        #expect(behind.unseenEvent == nil)
        #expect(!fixture.app.noticeCenter.stack(in: .project(window.id)).contains { $0.source.isScratch })
    }

    @Test("A hidden window with a busy tab behind shows its status on the rail")
    func hiddenWindowStatus() async throws {
        let fixture = try await fixture()
        fixture.scratch.show()
        let pane = try await fixture.started(fixture.scratch.activeTab)
        fixture.work(pane)
        _ = try await fixture.newTab(.shell)
        fixture.scratch.hide()
        #expect(fixture.scratch.status == .working)
        fixture.send(.stop, from: pane)
        #expect(fixture.scratch.unseenEvent == .done)
    }

    @Test("An answer not seen keeps its ring while another agent's message wakes the agent; the user's prompt takes it")
    func unseenAnswerStays() async throws {
        let fixture = try await fixture()
        fixture.scratch.show()
        let pane = try await fixture.started(fixture.scratch.activeTab)
        fixture.work(pane)
        fixture.scratch.hide()
        fixture.send(.stop, from: pane)
        #expect(fixture.scratch.unseenEvent == .done)
        fixture.app.handle(
            ClaudeHookEvent(
                name: .userPromptSubmit,
                sessionID: pane.sessionID ?? "typed",
                agentID: pane.agentID,
                source: "system"
            )
        )
        #expect(fixture.scratch.status == .working)
        #expect(fixture.scratch.unseenEvent == .done)
        fixture.send(.userPromptSubmit, from: pane)
        #expect(fixture.scratch.unseenEvent == nil)
    }

    @Test("A chat of Scratch read on another client loses its ring here")
    func readElsewhere() async throws {
        let fixture = try await fixture()
        fixture.scratch.show()
        let pane = try await fixture.started(fixture.scratch.activeTab)
        fixture.work(pane)
        fixture.scratch.hide()
        fixture.send(.stop, from: pane)
        #expect(fixture.scratch.unseenEvent == .done)
        fixture.app.appNotices.hostNotices.take(
            NoticeFeed.Delivery(seenElsewhere: [pane.agentID]),
            of: fixture.app.services.thisMacId
        )
        #expect(fixture.scratch.unseenEvent == nil)
    }

    @Test("Closing a tab takes its notice back; a link to a closed tab opens only the window")
    func closedTabNotices() async throws {
        let fixture = try await fixture()
        let window = try #require(fixture.app.appWindows.windows.first)
        fixture.app.appWindows.keyWindowID = window.id
        let (tab, pane) = try await fixture.newTab(.agent)
        let other = try await fixture.newTab(.shell).tab
        fixture.work(pane)
        fixture.send(.stop, from: pane)
        await fixture.harness.noticesTold()
        let notice = try #require(
            fixture.app.noticeCenter.stack(in: .project(window.id)).first { $0.source.isScratch }
        )

        fixture.scratch.close(tab)
        #expect(!fixture.app.noticeCenter.stack(in: .project(window.id)).contains { $0.source.isScratch })
        fixture.app.goToTab(of: notice)
        #expect(fixture.scratch.isShown)
        #expect(fixture.scratch.activeTab === other)
    }

    @Test("A banner of an earlier run opens its tab, clicked before the saved tabs are read too")
    func bannerOfEarlierRun() async throws {
        let state = saved(["s1", "s2"])
        let fixture = try await fixture(saved: state)
        #expect(fixture.scratch.showTab(id: state.tabs[1].id.uuidString))
        #expect(fixture.scratch.activeTab?.session == "s2")

        let harness = Harness(supportFolder: Self.support)
        harness.appState.saved.withLock { $0 = AppState(scratch: state) }
        harness.store.showTab(id: state.tabs[1].id.uuidString)
        #expect(!harness.store.scratch.isShown)
        await harness.store.start(launchDirectory: nil)
        #expect(harness.store.scratch.isShown)
        #expect(harness.store.scratch.activeTab?.session == "s2")
    }
}
