import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

private let now = Date(timeIntervalSince1970: 1_791_900_000)

private func session(
    _ id: String,
    in cwd: URL,
    branch: String? = "worktree-ws-1",
    hoursAgo: Double,
    isHeadless: Bool = false
) -> SessionSummary {
    SessionSummary(
        id: id,
        agent: .claude,
        cwd: cwd,
        title: "Session \(id)",
        titleSource: .generated,
        branch: branch,
        messageCount: 14,
        startedAt: nil,
        updatedAt: now.addingTimeInterval(-hoursAgo * 3600),
        isHeadless: isHeadless,
        transcript: URL(filePath: "/t/\(id).jsonl")
    )
}

@MainActor
@Suite("Row menu")
struct RowMenuTests {
    @Test("A row with a tab brings it forward and shows no menu")
    func rowWithTab() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        let tab = project.openNewTabForTest(.shell, in: workspace)
        project.newTab(.shell)
        #expect(project.activeTab !== tab)
        let menu = await project.clickRow(workspace, now: now)
        #expect(menu == nil)
        #expect(project.activeTab === tab)
    }

    @Test("A row without tabs opens nothing and lists its own resumable sessions, newest first, at most five")
    func sessionsOfTheFolder() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let folder = harness.folder(".worktrees/ws-1")
        harness.sessions.summaries.withLock {
            $0 =
                (1...7).map { session("s\($0)", in: folder, hoursAgo: Double($0) * 2) } + [
                    session("sdk", in: folder, hoursAgo: 0.1, isHeadless: true),
                    session("live", in: folder, hoursAgo: 0.2),
                    session("main", in: harness.folder(""), branch: "main", hoursAgo: 0.3),
                    session("elsewhere", in: harness.folder(""), hoursAgo: 0.4),
                ]
        }
        harness.sessions.live.withLock {
            $0 = [AgentPresence(pid: 1, sessionID: "live", status: .busy)]
        }
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        let tabs = project.tabs.count
        let menu = try #require(await project.clickRow(workspace, now: now))
        #expect(project.tabs.count == tabs)
        #expect(menu.sessions.map(\.id) == ["s1", "s2", "s3", "s4", "s5"])
        // The time part depends on the time zone; the next test pins it.
        #expect(menu.sessions.first?.note.hasSuffix(" · 14 msg") == true)
        #expect(menu.sessionsFilter == .branch("worktree-ws-1"))
        // Every interactive session on the branch, wherever it ran, as the filtered list shows them.
        #expect(menu.total == 9)
    }

    @Test("The session the workspace's last tab ran stays in the menu however many came after it")
    func lastSessionStays() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let folder = harness.folder(".worktrees/ws-1")
        harness.sessions.summaries.withLock {
            $0 = (1...7).map { session("s\($0)", in: folder, hoursAgo: Double($0)) }
        }
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        workspace.lastSessionID = "s7"
        let menu = try #require(await project.clickRow(workspace, now: now))
        #expect(menu.sessions.map(\.id) == ["s1", "s2", "s3", "s4", "s7"])
    }

    @Test("A session's note writes its time as the Scratch history does: 2h today, Yesterday, then the date")
    func noteTime() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let folder = harness.folder(".worktrees/ws-1")
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let sessions = [2, 30, 24 * 10].map { session("s\($0)", in: folder, hoursAgo: Double($0)) }
        let menu = project.rowMenu(for: workspace, sessions: sessions, live: [], now: now, calendar: utc)
        #expect(menu.sessions.map(\.note) == ["2h · 14 msg", "Yesterday · 14 msg", "3 Oct · 14 msg"])
    }

    @Test("The main row without tabs and without sessions offers only new tabs")
    func mainWithoutSessions() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let project = await harness.open()
        for tab in project.mainTabs { project.close(tab, answer: .stop) }
        let menu = try #require(await project.clickRow(project.main, now: now))
        #expect(menu.sessions.isEmpty)
        #expect(menu.sessionsFilter == .branch("main"))
        #expect(project.mainTabs.isEmpty)
    }

    @Test("Continue resumes the session in a new claude tab; New claude and New shell open in the row's folder")
    func actions() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let folder = harness.folder(".worktrees/ws-1")
        harness.files.add(folder, .folder)
        harness.sessions.summaries.withLock { $0 = [session("a", in: folder, hoursAgo: 1)] }
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        let menu = try #require(await project.clickRow(workspace, now: now))
        let first = try #require(menu.sessions.first)
        await project.continueSession(first)
        let tab = try #require(project.tab(for: workspace))
        #expect(project.activeTab === tab)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        #expect(pane.command?.command?.contains("--resume a") == true)

        project.close(tab, answer: .stop)
        project.openNewTab(.shell, in: workspace)
        let shellTab = try #require(project.tab(for: workspace))
        #expect(shellTab.orderedPanes.map(\.kind) == [.shell])
        #expect(shellTab.orderedPanes.first?.directory == workspace.path)
        // A tab that appeared while the menu was open takes the new claude as a split.
        project.openNewTab(.claude, in: workspace)
        #expect(project.tabs(for: workspace).count == 1)
        #expect(shellTab.orderedPanes.map(\.kind) == [.shell, .claude])

        let mainTabs = project.mainTabs.count
        project.openNewTab(.claude, in: project.main)
        #expect(project.mainTabs.count == mainTabs + 1)
        #expect(project.activeTab?.agentPane?.kind == .claude)
    }

    @Test("All N sessions… shows the Sessions mode filtered to the row's branch, other narrowing cleared")
    func allSessions() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        let store = SessionsStore(project: project)
        store.filter = SessionFilter(text: "login", liveOnly: true)
        let menu = try #require(await project.clickRow(workspace, now: now))
        project.showSessions(of: menu)
        #expect(project.mode == .sessions)
        store.resume()
        #expect(store.filter == SessionFilter(branch: .branch("worktree-ws-1")))
        store.pause()
        // Taken once: coming back to the mode later keeps what the user set.
        store.filter.text = "x"
        store.resume()
        #expect(store.filter.text == "x")
        store.pause()
    }

    @Test("All N sessions… with the sdk toggle on lists the N interactive sessions, not the branch's sdk ones too")
    func allSessionsHidesSDK() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let folder = harness.folder(".worktrees/ws-1")
        harness.sessions.summaries.withLock {
            $0 = [
                session("a", in: folder, hoursAgo: 1),
                session("b", in: folder, hoursAgo: 2),
                session("sdk", in: folder, hoursAgo: 0.5, isHeadless: true),
            ]
        }
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        let store = SessionsStore(project: project)
        store.filter.showsSDK = true
        let menu = try #require(await project.clickRow(workspace, now: now))
        #expect(menu.total == 2)
        project.showSessions(of: menu)
        store.resume()
        defer { store.pause() }
        #expect(!store.filter.showsSDK)
        #expect(await eventually { store.listed?.rows.count == menu.total })
    }
}

extension ProjectStore {
    /// A tab of `workspace` with one pane, as the row menu's New items open it.
    fileprivate func openNewTabForTest(_ kind: AgentKind, in workspace: WorkspaceModel) -> TabModel? {
        openNewTab(kind, in: workspace)
        return tab(for: workspace)
    }
}
