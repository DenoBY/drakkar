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
        let menu = await project.clickRow(workspace)
        #expect(menu == nil)
        #expect(project.activeTab === tab)
    }

    @Test("A row without tabs opens nothing and counts every interactive session of its branch, a running one too")
    func sessionsOfTheBranch() async throws {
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
        let menu = try #require(await project.clickRow(workspace))
        #expect(project.tabs.count == tabs)
        #expect(menu.sessionsFilter == .branch("worktree-ws-1"))
        // Every interactive session on the branch, wherever it ran, as the filtered list shows them.
        #expect(menu.total == 9)
    }

    @Test("The main row without tabs and without sessions offers only new tabs")
    func mainWithoutSessions() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let project = await harness.open()
        for tab in project.mainTabs { project.close(tab, answer: .stop) }
        let menu = try #require(await project.clickRow(project.main))
        #expect(menu.total == 0)
        #expect(menu.sessionsFilter == .branch("main"))
        #expect(project.mainTabs.isEmpty)
    }

    @Test("New claude and New shell open in the row's folder; a tab that appeared meanwhile takes a split")
    func actions() async throws {
        let harness = SessionsHarness(workspaces: ["ws-1"])
        let folder = harness.folder(".worktrees/ws-1")
        harness.files.add(folder, .folder)
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        _ = try #require(await project.clickRow(workspace))
        project.openNewTab(.shell, in: workspace)
        let shellTab = try #require(project.tab(for: workspace))
        #expect(project.activeTab === shellTab)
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
        let menu = try #require(await project.clickRow(workspace))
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
        let menu = try #require(await project.clickRow(workspace))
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
